// Runs the app's own camera-only path on a Mac: camera picture, depth model, metres. Compares with the demo room's real distances.
// judge <model.mlmodelc>
import CoreML
import CoreVideo
import Foundation

struct Dice: RandomNumberGenerator { var seed: UInt64; mutating func next() -> UInt64 { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return seed ^ (seed >> 31) } }

/// The demo room the way the iPhone's camera stores it: on its side, brightness and colour apart.
func camera(_ p: DemoRoom.Picture, _ w: Int = 1920, _ h: Int = 1440) -> CVPixelBuffer {
    var made: CVPixelBuffer?; CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &made); let b = made!
    CVPixelBufferLockBaseAddress(b, []); defer { CVPixelBufferUnlockBaseAddress(b, []) }
    let y = CVPixelBufferGetBaseAddressOfPlane(b, 0)!.assumingMemoryBound(to: UInt8.self), c = CVPixelBufferGetBaseAddressOfPlane(b, 1)!.assumingMemoryBound(to: UInt8.self), ys = CVPixelBufferGetBytesPerRowOfPlane(b, 0), cs = CVPixelBufferGetBytesPerRowOfPlane(b, 1)
    for j in 0..<h { for i in 0..<w {
        let u: Float = (Float(j) + 0.5) / Float(h), v: Float = (Float(i) + 0.5) / Float(w), k: V3 = p.colour(1 - u, v), weigh = V3(0.299, 0.587, 0.114), l: Float = (k * weigh).sum(); y[j * ys + i] = UInt8(min(max(l, 0), 255))
        if i % 2 == 0, j % 2 == 0 { let cb: Float = 128 + (k.z - l) / 1.772, cr: Float = 128 + (k.x - l) / 1.402; c[j / 2 * cs + i] = UInt8(min(max(cb, 0), 255)); c[j / 2 * cs + i + 1] = UInt8(min(max(cr, 0), 255)) }
    } }
    return b
}

let room = DemoRoom(furnished: true), share = Float(DepthEstimator.share), C = DepthEstimator.cols, R = DepthEstimator.rows; var worst: Float = 0
guard CommandLine.arguments.count > 1, let model = DepthEstimator(from: URL(fileURLWithPath: CommandLine.arguments[1])) else { print("FAILED: the model didn't load"); exit(1) }
var views = [Pose.looking(from: V3(0.9, 1.5, -0.2), at: V3(-0.5, 0.7, -3))]; for t in [Float(8), 14, 20, 26, 33] { views.append(DemoRoom.sweep(t)) }
for (n, cam) in views.enumerated() {
    let stored = camera(DemoRoom.Picture(room: room, camera: cam))
    for k in 0..<2 {
        let top: Float = k == 0 ? 0 : 1 - share, focal = SIMD2<Float>(0.5 / DemoRoom.view.x, 0.5 / DemoRoom.view.y / share), middle = SIMD2<Float>(0.5, (0.5 - top) / share)
        var v = DepthView(cols: C, rows: R, z: [Float](repeating: 0, count: C * R), focal: focal, middle: middle, pose: cam), g = Dice(seed: 3), points: [Anchor] = []
        for r in 0..<R { for c in 0..<C {
            let q = v.ray(c, r), side: V3 = cam.right * q.x, high: V3 = cam.up * q.y; var way: V3 = cam.forward + side; way += high; let size: Float = (way * way).sum(); let d: V3 = way / size.squareRoot()
            if let h = room.hit(from: cam.origin, along: d) { v.z[r * C + c] = h.distance * (d * cam.forward).sum() }
        } }
        for i in 0..<60 {
            let c = Int.random(in: 0..<C, using: &g), r = Int.random(in: 0..<R, using: &g), z = v.z[r * C + c]; guard z > 0 else { continue }
            points.append(Anchor(x: (Float(c) + 0.5) / Float(C), y: (Float(r) + 0.5) / Float(R), z: z * (i % 12 == 5 ? Float.random(in: 0.5...1.6, using: &g) : Float.random(in: 0.975...1.025, using: &g)), weight: 1))
        }
        let t = Date(); guard let near = model.near(camera: stored, top: Double(top)), let fit = DepthGuess.metres(near: near, cols: C, rows: R, anchors: points) else { print("FAILED: no answer for view", n, k); worst = 1; continue }
        var e: [Float] = []; for i in near.indices where fit.z[i] > 0 && v.z[i] > 0 { e.append(abs(fit.z[i] / v.z[i] - 1)) }; e.sort(); let mid = e[e.count / 2]; worst = max(worst, mid)
        print(String(format: "view %d part %d: typically %.1f %% off, nine tenths within %.1f %%, trust %.2f, %.0f ms", n, k, mid * 100, e[e.count * 9 / 10] * 100, fit.trust, Date().timeIntervalSince(t) * 1000))
    }
}
print(String(format: worst < 0.06 ? "DEPTH OK, worst look %.1f %% off" : "DEPTH FAILED, worst look %.1f %% off", worst * 100)); exit(worst < 0.06 ? 0 : 1)
