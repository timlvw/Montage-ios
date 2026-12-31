import ARKit
import SceneKit
import UIKit

/// Where surfaces and the phone's position come from: the real camera, or the demo room.
protocol WorldSource: AnyObject {
    var view: SCNView { get }
    /// Upright camera pose right now, for drawing overlays.
    var camera: Pose? { get }
    var hasDepthScanner: Bool { get }
    /// Surfaces seen, the picture that goes on them, and where the sensor was.
    var onPaint: (([SurfaceSample], HeatImage, Pose) -> Void)? { get set }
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
    var matrix: simd_float4x4 { simd_float4x4(simd_float4(right, 0), simd_float4(up, 0), simd_float4(back, 0), simd_float4(origin, 1)) }
}

final class ARWorldSource: NSObject, WorldSource, ARSessionDelegate {
    private let ar = ARSCNView(frame: .zero)
    var view: SCNView { ar }
    var onPaint: (([SurfaceSample], HeatImage, Pose) -> Void)?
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
    private var lastCoarse = 0.0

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
        let points: [V3?], columns: Int
        if let d = frame.smoothedSceneDepth ?? frame.sceneDepth { (points, columns) = Self.scan(d, frame.camera) }
        else {
            guard frame.timestamp - lastCoarse > 0.18 else { return }                       // ray casting is slow; five times a second is plenty
            lastCoarse = frame.timestamp; (points, columns) = coarse(frame, session)
        }
        let samples = Surface.samples(points: points, columns: columns, eye: pose.origin)
        say(samples.count < 40 ? (hasDepthScanner ? "Nothing in range. Move closer" : "Looking for surfaces. Move slowly") : nil)
        if !samples.isEmpty { onPaint?(samples, image, mounting.sensorPose(camera: then)) }
    }

    /// The depth scanner's picture as points in the room.
    private static func scan(_ d: ARDepthData, _ cam: ARCamera) -> ([V3?], Int) {
        let map = d.depthMap; CVPixelBufferLockBaseAddress(map, .readOnly); defer { CVPixelBufferUnlockBaseAddress(map, .readOnly) }
        let w = CVPixelBufferGetWidth(map), h = CVPixelBufferGetHeight(map), step = 4, C = w / step, R = h / step
        guard let base = CVPixelBufferGetBaseAddress(map) else { return ([], 0) }
        let stride = CVPixelBufferGetBytesPerRow(map)
        var conf: UnsafeMutableRawPointer?, confStride = 0
        if let c = d.confidenceMap { CVPixelBufferLockBaseAddress(c, .readOnly); conf = CVPixelBufferGetBaseAddress(c); confStride = CVPixelBufferGetBytesPerRow(c) }
        defer { if let c = d.confidenceMap { CVPixelBufferUnlockBaseAddress(c, .readOnly) } }
        let k = cam.intrinsics, sx = Float(w) / Float(cam.imageResolution.width), sy = Float(h) / Float(cam.imageResolution.height)
        let fx = k.columns.0.x * sx, fy = k.columns.1.y * sy, cx = k.columns.2.x * sx, cy = k.columns.2.y * sy
        let m = cam.transform; var out = [V3?](repeating: nil, count: C * R)
        for r in 0..<R { for c in 0..<C {
            let u = c * step + step / 2, v = r * step + step / 2
            let z = base.load(fromByteOffset: v * stride + u * 4, as: Float32.self)
            if let conf, conf.load(fromByteOffset: v * confStride + u, as: UInt8.self) < 1 { continue }
            guard z.isFinite, z > 0.15, z < 6 else { continue }
            let p = m * simd_float4((Float(u) + 0.5 - cx) * z / fx, -(Float(v) + 0.5 - cy) * z / fy, -z, 1)
            out[r * C + c] = V3(p.x, p.y, p.z)
        } }
        return (out, C)
    }

    /// Without a depth scanner: ask ARKit what is behind a grid of points, then fill in between.
    private func coarse(_ f: ARFrame, _ s: ARSession) -> ([V3?], Int) {
        let C = 13, R = 10; var out: [V3?] = []
        for r in 0..<R { for c in 0..<C {
            let q = f.raycastQuery(from: CGPoint(x: (Double(c) + 0.5) / Double(C), y: (Double(r) + 0.5) / Double(R)), allowing: .estimatedPlane, alignment: .any)
            out.append(s.raycast(q).first.map { let t = $0.worldTransform.columns.3; return V3(t.x, t.y, t.z) })
        } }
        return Surface.refine(points: out, columns: C, by: 5)
    }

    func session(_ session: ARSession, didFailWithError error: Error) {
        say((error as? ARError)?.code == .cameraUnauthorized ? "Allow the camera in Settings to map" : "The camera stopped. Close and reopen the app")
    }
}

/// The simulated room, for trying the app without a board (and for the simulator, which has no camera).
final class DemoWorldSource: NSObject, WorldSource {
    let view = SCNView(frame: .zero)
    let hasDepthScanner = true
    var onPaint: (([SurfaceSample], HeatImage, Pose) -> Void)?
    var onHint: ((String?) -> Void)?
    /// The demo also plays the part of the board.
    var onFrame: ((HeatImage) -> Void)?
    var mounting: () -> Mounting = { Mounting() }
    private let room = DemoRoom(), eye = SCNNode()
    private var link: CADisplayLink?, time: Float = 6, lastHeat: Float = -1
    private(set) var camera: Pose?

    override init() {
        super.init()
        let scene = SCNScene(); view.scene = scene; view.antialiasingMode = .multisampling4X
        scene.background.contents = UIColor(white: 0.08, alpha: 1)
        for w in room.walls {
            let v = [w.origin, w.origin + w.u, w.origin + w.u + w.v, w.origin + w.v]
            let g = SCNGeometry(sources: [SCNGeometrySource(vertices: v.map { SCNVector3($0.x, $0.y, $0.z) })],
                                elements: [SCNGeometryElement(indices: [UInt16(0), 1, 2, 0, 2, 3], primitiveType: .triangles)])
            g.firstMaterial = Self.paint(UIColor(white: CGFloat(w.shade), alpha: 1)); scene.rootNode.addChildNode(SCNNode(geometry: g))
        }
        func box(_ s: SCNVector3, _ at: SCNVector3, _ c: UIColor) { let n = SCNNode(geometry: SCNBox(width: CGFloat(s.x), height: CGFloat(s.y), length: CGFloat(s.z), chamferRadius: 0.01)); n.geometry?.firstMaterial = Self.paint(c); n.position = at; scene.rootNode.addChildNode(n) }
        box(SCNVector3(1.55, 1.1, 0.01), SCNVector3(0, 1.54, -3.597), UIColor(red: 0.62, green: 0.74, blue: 0.86, alpha: 1))
        box(SCNVector3(0.05, 1.1, 0.02), SCNVector3(0, 1.54, -3.594), UIColor(white: 0.9, alpha: 1))
        for i in 0..<9 { box(SCNVector3(0.1, 0.5, 0.01), SCNVector3(Float(i - 4) * 0.13, 0.4, -3.596), UIColor(white: 0.85, alpha: 1)) }
        let cam = SCNCamera(); cam.fieldOfView = 64; cam.projectionDirection = .vertical; cam.zNear = 0.02; eye.camera = cam
        scene.rootNode.addChildNode(eye); view.pointOfView = eye
    }
    private static func paint(_ c: UIColor) -> SCNMaterial { let m = SCNMaterial(); m.lightingModel = .constant; m.diffuse.contents = c; m.isDoubleSided = true; return m }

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
        onPaint?(Surface.samples(points: room.depthGrid(camera: p, noise: 0.008), columns: 48, eye: p.origin), image, mounting.sensorPose(camera: p))
    }
}
