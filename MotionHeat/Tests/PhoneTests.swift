#if canImport(UIKit)
import XCTest
import CoreVideo
import SceneKit
@testable import MotionHeat

/// What only runs on Apple's systems: the depth model itself, pictures, and the files other programs open.
final class PhoneTests: XCTestCase {
    /// Files to look at elsewhere; the simulator shares the Mac's disk.
    static let kept: URL = { let u = URL(fileURLWithPath: "/tmp/motionheat-kept"); try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true); return u }()
    static let views = [Pose.looking(from: V3(0.9, 1.5, -0.2), at: V3(-0.5, 0.7, -3)), DemoRoom.sweep(8)]

    /// The demo room the way the iPhone's camera stores it: on its side, brightness and colour apart.
    static func camera(_ p: DemoRoom.Picture, _ w: Int = 1440, _ h: Int = 1080) throws -> CVPixelBuffer {
        var made: CVPixelBuffer?; CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &made); let b = try XCTUnwrap(made)
        CVPixelBufferLockBaseAddress(b, []); defer { CVPixelBufferUnlockBaseAddress(b, []) }
        let y = try XCTUnwrap(CVPixelBufferGetBaseAddressOfPlane(b, 0)).assumingMemoryBound(to: UInt8.self), c = try XCTUnwrap(CVPixelBufferGetBaseAddressOfPlane(b, 1)).assumingMemoryBound(to: UInt8.self), ys = CVPixelBufferGetBytesPerRowOfPlane(b, 0), cs = CVPixelBufferGetBytesPerRowOfPlane(b, 1)
        for j in 0..<h { for i in 0..<w {
            let u: Float = (Float(j) + 0.5) / Float(h), v: Float = (Float(i) + 0.5) / Float(w), k: V3 = p.colour(1 - u, v), weigh = V3(0.299, 0.587, 0.114), l: Float = (k * weigh).sum(); y[j * ys + i] = UInt8(min(max(l, 0), 255))
            if i % 2 == 0, j % 2 == 0 { let cb: Float = 128 + (k.z - l) / 1.772, cr: Float = 128 + (k.x - l) / 1.402; c[j / 2 * cs + i] = UInt8(min(max(cb, 0), 255)); c[j / 2 * cs + i + 1] = UInt8(min(max(cr, 0), 255)) }
        } }
        return b
    }

    func testModelSeesTheRightPiece() throws {
        let room = DemoRoom(furnished: true), share = DepthEstimator.share, w = DepthEstimator.width, h = DepthEstimator.height
        for (n, cam) in Self.views.enumerated() {
            let p = DemoRoom.Picture(room: room, camera: cam), stored = try Self.camera(p)
            for (k, top) in [0, 1 - share].enumerated() {
                let t = Date(), b = try XCTUnwrap(DepthEstimator.piece(of: stored, top: top)), took = Date().timeIntervalSince(t)
                CVPixelBufferLockBaseAddress(b, .readOnly); defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
                let s = CVPixelBufferGetBytesPerRow(b), d = try XCTUnwrap(CVPixelBufferGetBaseAddress(b)).assumingMemoryBound(to: UInt8.self); var off: Float = 0, count: Float = 0, file = Data()
                for y in 0..<h { file.append(d + y * s, count: w * 4) }; try file.write(to: Self.kept.appendingPathComponent("fed\(n)\(k).bgra"))
                for y in stride(from: 4, to: h, by: 9) { for x in stride(from: 4, to: w, by: 9) { let u: Float = (Float(x) + 0.5) / Float(w), v: Float = (Float(y) + 0.5) / Float(h), c: V3 = p.colour(u, Float(top) + v * Float(share)), q = d + y * s + x * 4; let got = V3(Float(q[2]), Float(q[1]), Float(q[0])), miss: V3 = got - c; off += abs(miss.x); off += abs(miss.y); off += abs(miss.z); count += 3 } }
                print(String(format: "cut, turned and shrunk: view %d part %d, colours %.1f of 255 off, %.1f ms", n, k, off / count, took * 1000)); XCTAssertLessThan(off / count, 7)
            }
        }
    }

    func testDepthModelJudgesTheRoom() throws {
        let room = DemoRoom(furnished: true), model = try XCTUnwrap(DepthEstimator(units: .cpuOnly), "the model is missing from the app"), share = Float(DepthEstimator.share), C = DepthEstimator.cols, R = DepthEstimator.rows
        for (n, cam) in Self.views.enumerated() {
            let stored = try Self.camera(DemoRoom.Picture(room: room, camera: cam))
            for (k, top) in [0, 1 - share].enumerated() {
                let near = try XCTUnwrap(model.near(camera: stored, top: Double(top))); try near.withUnsafeBytes { Data($0) }.write(to: Self.kept.appendingPathComponent("near\(n)\(k).f32"))
                let base = DepthView(cols: C, rows: R, z: [], focal: SIMD2(0.5 / DemoRoom.view.x, 0.5 / DemoRoom.view.y / share), middle: SIMD2(0.5, (0.5 - top) / share), pose: cam)
                var truth = [Float](repeating: 0, count: C * R); for r in 0..<R { for c in 0..<C { let q = base.ray(c, r), side: V3 = cam.right * q.x, high: V3 = cam.up * q.y, way: V3 = cam.forward + side + high, d: V3 = way / (way * way).sum().squareRoot(); if let h = room.hit(from: cam.origin, along: d) { truth[r * C + c] = h.distance * (d * cam.forward).sum() } } }
                var g = Dice(seed: 3); let anchors = (0..<80).compactMap { _ -> Anchor? in let c = Int.random(in: 0..<C, using: &g), r = Int.random(in: 0..<R, using: &g), z = truth[r * C + c]; return z > 0 ? Anchor(x: (Float(c) + 0.5) / Float(C), y: (Float(r) + 0.5) / Float(R), z: z * Float.random(in: 0.98...1.02, using: &g), weight: 1) : nil }
                let fit = DepthGuess.metres(near: near, cols: C, rows: R, anchors: anchors), e = zip(fit?.z ?? [], truth).filter { $0 > 0 && $1 > 0 }.map { abs($0 / $1 - 1) }.sorted(), mid = e.isEmpty ? 1 : e[e.count / 2]
                print(String(format: "depth model: view %d part %d, answers %.3f to %.3f, typical error %.1f %%, trust %.2f", n, k, near.min() ?? 0, near.max() ?? 0, mid * 100, fit?.trust ?? 0)); XCTAssertLessThan(mid, 0.05)
            }
        }
    }

    func testFinishedRoomSavesAndExports() throws {
        let model = RoomTests.build(seconds: 6), s = try XCTUnwrap(model.summary()), info = HeatMapFile.Info(name: "Test", date: Date(timeIntervalSince1970: 1_800_000_000), cellSize: 0.04, range: .fitting(low: s.stats.low, high: s.stats.high), labels: [], average: s.stats.average, area: s.stats.area)
        let f = try XCTUnwrap(FinishedRoom(mesh: model.finished(), info: info)), d = try f.encoded(name: "Shop"), back = try FinishedRoom(d)
        XCTAssertEqual(back.info.name, "Shop"); XCTAssertEqual(back.mesh.faces, f.mesh.faces)
        let worst = zip(back.mesh.picture, f.mesh.picture).reduce(0) { max($0, abs(Int($1.0) - Int($1.1))) }; XCTAssertLessThanOrEqual(worst, 2, "the picture changed on its way through the file")
        let usdz = Self.kept.appendingPathComponent("room.usdz"), glb = try f.glb(heat: 0.6, palette: .iron); try glb.write(to: Self.kept.appendingPathComponent("room.glb"))
        try f.writeUSDZ(to: usdz, heat: 0.6, palette: .iron); let scene = try SCNScene(url: usdz); var parts = 0; scene.rootNode.enumerateHierarchy { n, _ in if let g = n.geometry { parts += g.elements.reduce(0) { $0 + $1.primitiveCount } } }
        print("saved room \(d.count / 1024) KB, GLB \(glb.count / 1024) KB, USDZ \((try? Data(contentsOf: usdz).count / 1024) ?? 0) KB with \(parts) triangles"); XCTAssertEqual(parts, f.mesh.faces.count * 2)
    }
}
#endif
