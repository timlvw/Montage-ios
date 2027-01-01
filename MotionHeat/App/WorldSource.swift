import ARKit
import SceneKit
import UIKit

/// One look at the room, ready to be built in.
/// Made on one queue and handed to the next, never shared.
struct Look: @unchecked Sendable {
    enum Shape {
        case measured(DepthView)
        /// Near and far without a scale, the points whose distance is known, and the flat surfaces the phone has found.
        case guessed(near: [Float], view: DepthView, anchors: [Anchor], parts: [FlatPart])
    }
    var shape: Shape, photo: Photo?, steady: Float, heat: HeatImage, sensor: Pose
}

/// Where the room's shape and the phone's position come from: the real camera, or the demo room.
protocol WorldSource: AnyObject {
    var view: SCNView { get }
    /// Upright camera pose right now, for drawing overlays.
    var camera: Pose? { get }
    var hasDepthScanner: Bool { get }
    var onLook: ((Look) -> Void)? { get set }
    var onHint: ((String?) -> Void)? { get set }
    func start()
    func stop()
    func submit(_ image: HeatImage, receivedAt: Double, mounting: Mounting)
}

extension Pose {
    /// ARKit's camera axes follow the phone held sideways. Turn them upright.
    init(arkit m: simd_float4x4) {
        func v(_ c: simd_float4) -> V3 { V3(c.x, c.y, c.z) }
        self.init(origin: v(m.columns.3), right: v(m.columns.1), up: -v(m.columns.0), back: v(m.columns.2))
    }
    /// ARKit's own axes, which match the camera's stored picture.
    init(sideways m: simd_float4x4) {
        func v(_ c: simd_float4) -> V3 { V3(c.x, c.y, c.z) }
        self.init(origin: v(m.columns.3), right: v(m.columns.0), up: v(m.columns.1), back: v(m.columns.2))
    }
    var matrix: simd_float4x4 { simd_float4x4(simd_float4(right, 0), simd_float4(up, 0), simd_float4(back, 0), simd_float4(origin, 1)) }
}

final class ARWorldSource: NSObject, WorldSource, ARSessionDelegate {
    private let ar = ARSCNView(frame: .zero)
    var view: SCNView { ar }
    var onLook: ((Look) -> Void)?
    var onHint: ((String?) -> Void)?
    let hasDepthScanner = ARWorldTrackingConfiguration.supportsFrameSemantics(.smoothedSceneDepth)

    /// Sensor averaging, the board's reading loop and Bluetooth together: the picture is about this old when it arrives.
    private let delay = 0.13
    private let queue = DispatchQueue(label: "motionheat.ar", qos: .userInteractive)
    private let lock = NSLock()
    private var history = PoseHistory()
    private var waiting: (HeatImage, Double, Mounting)?
    private var latest: Pose?
    private var hint: String?
    private let thinking = DispatchQueue(label: "motionheat.depth", qos: .userInitiated)
    private var estimator: DepthEstimator?, loaded = false      // only used on `thinking`
    private var busy = false, lower = false, points: [UInt64: (at: V3, seen: Double)] = [:]      // only used on `queue`

    var camera: Pose? { lock.lock(); defer { lock.unlock() }; return latest }

    override init() {
        super.init()
        ar.session.delegate = self; ar.session.delegateQueue = queue
        ar.automaticallyUpdatesLighting = false; ar.rendersContinuously = true
    }
    func start() {
        let c = ARWorldTrackingConfiguration()
        c.planeDetection = [.horizontal, .vertical]; c.worldAlignment = .gravity
        if hasDepthScanner { c.frameSemantics.insert(.smoothedSceneDepth) }
        ar.session.run(c)
    }
    func stop() { ar.session.pause() }
    func submit(_ image: HeatImage, receivedAt: Double, mounting: Mounting) { lock.lock(); waiting = (image, receivedAt, mounting); lock.unlock() }

    private func say(_ s: String?) { if s != hint { hint = s; DispatchQueue.main.async { self.onHint?(s) } } }

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        let pose = Pose(arkit: frame.camera.transform)
        lock.lock(); latest = pose; let job = waiting; waiting = nil; lock.unlock()
        switch frame.camera.trackingState {
        case .normal: break
        case .notAvailable: history.clear(); say("Starting the camera..."); return
        case .limited(let why):
            history.clear()
            switch why {
            case .initializing: say("Move the phone slowly from side to side")
            case .excessiveMotion: say("Slow down")
            case .insufficientFeatures: say(hasDepthScanner ? "Too dark or too plain to track" : "Point at something with more detail or light")
            default: say("Finding its place again...")
            }
            return
        }
        history.add(pose, at: frame.timestamp)
        guard let (image, at, mounting) = job, let then = history.pose(at: at - delay) else { if job != nil { say(nil) }; return }
        if history.turnRate(at: at - delay) > 75 { say("Slow down"); return }
        let sensor = mounting.sensorPose(camera: then), steady = clamp(1 - history.turnRate(at: frame.timestamp - 0.05) / 55, 0, 1)
        if let d = frame.smoothedSceneDepth ?? frame.sceneDepth {
            let v = Self.scan(d, frame.camera), seen = v.z.reduce(0) { $0 + ($1 > 0 ? 1 : 0) }; say(seen < 300 ? "Nothing in range. Move closer" : nil); guard seen >= 300 else { return }
            let held = HeldPicture(frame.capturedImage); onLook?(Look(shape: .measured(v), photo: CameraPhoto(held, upright: nil), steady: steady, heat: image, sensor: sensor)); return
        }
        say(nil); if !busy { guess(frame, session, pose, image, sensor, steady) }
    }

    /// Without a depth scanner: the model judges half of the picture at a time, and the points and flat surfaces ARKit is tracking give it its scale.
    private func guess(_ f: ARFrame, _ s: ARSession, _ pose: Pose, _ image: HeatImage, _ sensor: Pose, _ steady: Float) {
        busy = true; lower.toggle()
        let share = Float(DepthEstimator.share), top: Float = lower ? 1 - share : 0
        let k = f.camera.intrinsics, w = Float(f.camera.imageResolution.width), h = Float(f.camera.imageResolution.height)
        // The stored picture lies on its side: its x runs down the phone, and its y runs from right to left
        let focal = SIMD2(k.columns.1.y / h, k.columns.0.x / w / share), middle = SIMD2(1 - k.columns.2.y / h, (k.columns.2.x / w - top) / share)
        let C = DepthEstimator.cols, R = DepthEstimator.rows, view = DepthView(cols: C, rows: R, z: [Float](repeating: 0, count: C * R), focal: focal, middle: middle, pose: pose)
        if let p = f.rawFeaturePoints { for (i, id) in p.identifiers.enumerated() { points[id] = (p.points[i], f.timestamp) } }
        points = points.filter { f.timestamp - $0.value.seen < 0.6 }
        var anchors: [Anchor] = []
        func add(_ p: V3, _ weight: Float) {
            let d = p - pose.origin, z = dot(d, pose.forward); guard z > 0.15, z < 9 else { return }
            let x = focal.x * dot(d, pose.right) / z + middle.x, y = middle.y - focal.y * dot(d, pose.up) / z; if x > 0, x < 1, y > 0, y < 1 { anchors.append(Anchor(x: x, y: y, z: z, weight: weight)) }
        }
        for p in points.values { add(p.at, 1) }
        let parts = f.anchors.compactMap { ($0 as? ARPlaneAnchor).flatMap(Self.flat) }
        if anchors.count < 30 {                                          // a bare wall has few points to track, so ask what flat surface lies behind a few spots
            for r in 0..<5 { for c in 0..<6 {
                let u = (Float(c) + 0.5) / 6, v = top + (Float(r) + 0.5) / 5 * share
                if let hit = s.raycast(f.raycastQuery(from: CGPoint(x: Double(v), y: Double(1 - u)), allowing: .estimatedPlane, alignment: .any)).first { let t = hit.worldTransform.columns.3; add(V3(t.x, t.y, t.z), 0.4) }
            } }
        }
        let held = HeldPicture(f.capturedImage)
        thinking.async { [self] in
            if !loaded { loaded = true; estimator = DepthEstimator(); if estimator == nil { say2("The depth model didn't load. Reinstall the app") } }
            let near = estimator?.near(camera: held.buffer, top: Double(top)); queue.async { self.busy = false }
            guard let near else { return }
            onLook?(Look(shape: .guessed(near: near, view: view, anchors: anchors, parts: parts), photo: CameraPhoto(held, upright: (top, share)), steady: steady, heat: image, sensor: sensor))
        }
    }
    private func say2(_ s: String) { queue.async { self.say(s) } }

    private static func flat(_ a: ARPlaneAnchor) -> FlatPart? {
        let e = a.planeExtent, half = SIMD2(e.width, e.height) / 2; guard half.x > 0.12, half.y > 0.12 else { return nil }
        let m = a.transform, turn = simd_float4x4(simd_quatf(angle: e.rotationOnYAxis, axis: simd_float3(0, 1, 0))), q = m * turn
        let c = m * simd_float4(a.center, 1); func v(_ c: simd_float4) -> V3 { V3(c.x, c.y, c.z) }
        return FlatPart(centre: v(c), along: v(q.columns.0), across: v(q.columns.2), half: half)
    }

    /// The depth scanner's picture, at half its size, without the readings it doubts.
    private static func scan(_ d: ARDepthData, _ cam: ARCamera) -> DepthView {
        let map = d.depthMap; CVPixelBufferLockBaseAddress(map, .readOnly); defer { CVPixelBufferUnlockBaseAddress(map, .readOnly) }
        let w = CVPixelBufferGetWidth(map), h = CVPixelBufferGetHeight(map), step = 2, C = w / step, R = h / step, k = cam.intrinsics, iw = Float(cam.imageResolution.width), ih = Float(cam.imageResolution.height)
        var out = DepthView(cols: C, rows: R, z: [Float](repeating: 0, count: C * R), focal: SIMD2(k.columns.0.x / iw, k.columns.1.y / ih), middle: SIMD2(k.columns.2.x / iw, k.columns.2.y / ih), pose: Pose(sideways: cam.transform), shift: .zero)
        guard let base = CVPixelBufferGetBaseAddress(map) else { return out }
        let stride = CVPixelBufferGetBytesPerRow(map); var conf: UnsafeMutableRawPointer?, confStride = 0
        if let c = d.confidenceMap { CVPixelBufferLockBaseAddress(c, .readOnly); conf = CVPixelBufferGetBaseAddress(c); confStride = CVPixelBufferGetBytesPerRow(c) }
        defer { if let c = d.confidenceMap { CVPixelBufferUnlockBaseAddress(c, .readOnly) } }
        for r in 0..<R { for c in 0..<C {
            let u = c * step + 1, v = r * step + 1, z = base.load(fromByteOffset: v * stride + u * 4, as: Float32.self)
            if let conf, conf.load(fromByteOffset: v * confStride + u, as: UInt8.self) < 1 { continue }
            if z.isFinite, z > 0.15, z < 6 { out.z[r * C + c] = z }
        } }
        return out
    }

    func session(_ session: ARSession, didFailWithError error: Error) {
        say((error as? ARError)?.code == .cameraUnauthorized ? "Allow the camera in Settings to map" : "The camera stopped. Close and reopen the app")
    }
}

/// The simulated room, for trying the app without a board (and for the simulator, which has no camera).
final class DemoWorldSource: NSObject, WorldSource {
    let view = SCNView(frame: .zero)
    let hasDepthScanner = true
    var onLook: ((Look) -> Void)?
    var onHint: ((String?) -> Void)?
    /// The demo also plays the part of the board.
    var onFrame: ((HeatImage) -> Void)?
    var mounting: () -> Mounting = { Mounting() }
    private let room = DemoRoom(furnished: true), eye = SCNNode()
    private var link: CADisplayLink?, time: Float = 6, lastHeat: Float = -1
    private(set) var camera: Pose?

    override init() {
        super.init()
        let scene = SCNScene(); view.scene = scene; view.antialiasingMode = .multisampling4X
        scene.background.contents = UIColor(white: 0.08, alpha: 1)
        for w in room.walls {
            let v = [w.origin, w.origin + w.u, w.origin + w.u + w.v, w.origin + w.v]
            let g = SCNGeometry(sources: [SCNGeometrySource(vertices: v.map { SCNVector3($0.x, $0.y, $0.z) }), SCNGeometrySource(textureCoordinates: [CGPoint(x: 0, y: 1), CGPoint(x: 1, y: 1), CGPoint(x: 1, y: 0), CGPoint(x: 0, y: 0)])],
                                elements: [SCNGeometryElement(indices: [UInt16(0), 1, 2, 0, 2, 3], primitiveType: .triangles)])
            let m = SCNMaterial(); m.lightingModel = .constant; m.isDoubleSided = true; m.diffuse.contents = Self.picture(w); g.firstMaterial = m; scene.rootNode.addChildNode(SCNNode(geometry: g))
        }
        let cam = SCNCamera(); cam.fieldOfView = 64; cam.projectionDirection = .vertical; cam.zNear = 0.02; eye.camera = cam
        scene.rootNode.addChildNode(eye); view.pointOfView = eye
    }
    private static func picture(_ w: DemoRoom.Wall) -> CGImage? {
        let W = min(max(Int(length(w.u) * 110), 8), 480), H = min(max(Int(length(w.v) * 110), 8), 480); var px = [UInt8](repeating: 255, count: W * H * 4)
        for y in 0..<H { for x in 0..<W { let c = (w.look?((Float(x) + 0.5) / Float(W), 1 - (Float(y) + 0.5) / Float(H)) ?? V3(repeating: w.shade * 255)).clamped(lowerBound: .zero, upperBound: V3(repeating: 255)), o = (y * W + x) * 4; px[o] = UInt8(c.x); px[o + 1] = UInt8(c.y); px[o + 2] = UInt8(c.z) } }
        return HeatRenderer.image(px, width: W, height: H)
    }

    func start() { guard link == nil else { return }; link = CADisplayLink(target: self, selector: #selector(tick)); link?.preferredFramesPerSecond = 30; link?.add(to: .main, forMode: .common) }
    func stop() { link?.invalidate(); link = nil }
    @objc private func tick() { step(1 / 30) }
    private func step(_ dt: Float) {
        time += dt; let p = DemoRoom.sweep(time); camera = p; eye.simdTransform = p.matrix
        if time - lastHeat >= 0.1 { lastHeat = time; onFrame?(room.heat(sensor: mounting().sensorPose(camera: p), noise: 0.4)) }
    }
    /// Jump ahead, painting as if the time had passed.
    func fastForward(_ seconds: Float) { for _ in 0..<Int(seconds * 10) { step(0.1) } }
    func submit(_ image: HeatImage, receivedAt: Double, mounting: Mounting) {
        guard let p = camera else { return }
        onLook?(Look(shape: .measured(room.depthView(camera: p, noise: 0.008)), photo: DemoRoom.Picture(room: room, camera: p), steady: 1, heat: image, sensor: mounting.sensorPose(camera: p)))
    }
}
