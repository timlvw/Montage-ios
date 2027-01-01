#if canImport(UIKit)
import XCTest
import CoreImage
import SceneKit
@testable import MotionHeat

/// What only runs on Apple's systems: the depth model itself, pictures, and the files other programs open.
final class PhoneTests: XCTestCase {
    func testDepthModelJudgesTheRoom() throws {
        let room = DemoRoom(furnished: true), model = try XCTUnwrap(DepthEstimator(units: .cpuOnly), "the model is missing from the app"), W = 540, H = 720, share = Float(DepthEstimator.share)
        for (n, cam) in [Pose.looking(from: V3(0.9, 1.5, -0.2), at: V3(-0.5, 0.7, -3)), DemoRoom.sweep(8)].enumerated() {
            let p = DemoRoom.Picture(room: room, camera: cam); var px = [UInt8](repeating: 255, count: W * H * 4)
            for y in 0..<H { for x in 0..<W { let c = p.colour((Float(x) + 0.5) / Float(W), (Float(y) + 0.5) / Float(H)), o = (y * W + x) * 4; px[o] = UInt8(c.x); px[o + 1] = UInt8(c.y); px[o + 2] = UInt8(c.z) } }
            let picture = CIImage(cgImage: try XCTUnwrap(HeatRenderer.image(px, width: W, height: H)))
            for top in [0, 1 - share] {
                let t = Date(), near = try XCTUnwrap(model.near(upright: picture, top: Double(top), share: Double(share))), took = Date().timeIntervalSince(t), C = DepthEstimator.cols, R = DepthEstimator.rows
                let base = DepthView(cols: C, rows: R, z: [], focal: SIMD2(0.5 / DemoRoom.view.x, 0.5 / DemoRoom.view.y / share), middle: SIMD2(0.5, (0.5 - top) / share), pose: cam)
                var truth = [Float](repeating: 0, count: C * R); for r in 0..<R { for c in 0..<C { let q = base.ray(c, r), side: V3 = cam.right * q.x, high: V3 = cam.up * q.y, way: V3 = cam.forward + side + high, d: V3 = way / (way * way).sum().squareRoot(); if let h = room.hit(from: cam.origin, along: d) { truth[r * C + c] = h.distance * (d * cam.forward).sum() } } }
                var g = Dice(seed: 3); let anchors = (0..<80).compactMap { _ -> Anchor? in let c = Int.random(in: 0..<C, using: &g), r = Int.random(in: 0..<R, using: &g), z = truth[r * C + c]; return z > 0 ? Anchor(x: (Float(c) + 0.5) / Float(C), y: (Float(r) + 0.5) / Float(R), z: z * Float.random(in: 0.98...1.02, using: &g), weight: 1) : nil }
                let fit = try XCTUnwrap(DepthGuess.metres(near: near, cols: C, rows: R, anchors: anchors)), e = zip(fit.z, truth).filter { $0 > 0 && $1 > 0 }.map { abs($0 / $1 - 1) }.sorted(), mid = e[e.count / 2]
                print(String(format: "depth model, view %d from %.2f: typical error %.1f %%, trust %.2f, %.0f ms on this Mac", n, top, mid * 100, fit.trust, took * 1000)); XCTAssertLessThan(mid, 0.09)
            }
        }
    }

    func testFinishedRoomSavesAndExports() throws {
        let model = RoomTests.build(seconds: 6), s = try XCTUnwrap(model.summary()), info = HeatMapFile.Info(name: "Test", date: Date(timeIntervalSince1970: 1_800_000_000), cellSize: 0.04, range: .fitting(low: s.stats.low, high: s.stats.high), labels: [], average: s.stats.average, area: s.stats.area)
        let f = try XCTUnwrap(FinishedRoom(mesh: model.finished(), info: info)), d = try f.encoded(name: "Shop"), back = try FinishedRoom(d)
        XCTAssertEqual(back.info.name, "Shop"); XCTAssertEqual(back.mesh.faces, f.mesh.faces)
        let worst = zip(back.mesh.picture, f.mesh.picture).reduce(0) { max($0, abs(Int($1.0) - Int($1.1))) }; XCTAssertLessThanOrEqual(worst, 2, "the picture changed on its way through the file")
        let dir = FileManager.default.temporaryDirectory, usdz = dir.appendingPathComponent("room.usdz"), glb = try f.glb(heat: 0.6, palette: .iron)
        try f.writeUSDZ(to: usdz, heat: 0.6, palette: .iron); let scene = try SCNScene(url: usdz); var parts = 0; scene.rootNode.enumerateHierarchy { n, _ in if let g = n.geometry { parts += g.elements.reduce(0) { $0 + $1.primitiveCount } } }
        print("saved room \(d.count / 1024) KB, GLB \(glb.count / 1024) KB, USDZ \((try? Data(contentsOf: usdz).count / 1024) ?? 0) KB with \(parts) triangles"); XCTAssertEqual(parts, f.mesh.faces.count * 2)
        if let out = ProcessInfo.processInfo.environment["KEEP"] { try glb.write(to: URL(fileURLWithPath: out + "/room.glb")); try FileManager.default.copyItem(at: usdz, to: URL(fileURLWithPath: out + "/room.usdz")) }
    }
}
#endif
