import XCTest
@testable import MotionHeat

final class CoreTests: XCTestCase {
    /// Bytes printed by the firmware's own HeatPacket struct.
    static let packet = "01010102040302018801ecffeefff0fff2fff4fff6fff8fffafffcfffeff000002000400060008000a000c000e00100012001400160018001a001c001e00200022002400260028002a002c002e00300032003400360038003a003c003e00400042004400460048004a004c004e00500052005400560058005a005c005e00600062006400660068006a00"
    static func bytes(_ h: String) -> Data { var d = Data(), i = h.startIndex; while i < h.endIndex { let j = h.index(i, offsetBy: 2); d.append(UInt8(h[i..<j], radix: 16)!); i = j }; return d }

    func testDecodesTheFirmwaresPacket() throws {
        let f = try XCTUnwrap(HeatFrame.decode(Self.bytes(Self.packet)))
        XCTAssertEqual(f.sequence, 513); XCTAssertEqual(f.deviceMs, 0x01020304); XCTAssertTrue(f.sensorOK)
        XCTAssertEqual(f.bodyC, 24.5); XCTAssertEqual(f.raw.first, -5); XCTAssertEqual(f.raw.last, 26.5)
        XCTAssertNil(HeatFrame.decode(Data([1, 0, 0]))); XCTAssertNil(HeatFrame.decode(Data(count: 138)))
    }

    func testPictureLayoutAndTurns() {
        let f = HeatFrame(sequence: 0, deviceMs: 0, sensorOK: true, bodyC: 20, raw: (1...64).map(Float.init))
        let a = HeatImage(frame: f, turn: 0)
        XCTAssertEqual([a[0, 0], a[0, 7], a[7, 0], a[7, 7]], [64, 57, 8, 1])            // the datasheet's drawing
        let b = HeatImage(frame: f, turn: 1)
        XCTAssertEqual([b[0, 0], b[0, 7], b[7, 7], b[7, 0]], [8, 64, 57, 1])            // a quarter turn clockwise
        XCTAssertEqual(HeatImage(frame: f, turn: 4), a); XCTAssertEqual(HeatImage(frame: f, turn: -3), b)
    }

    func testOpticsRoundTrip() throws {
        let m = Mounting(right: -0.1, up: -0.08, yaw: 7, pitch: -4, turn: 0)
        let s = m.sensorPose(camera: Pose.looking(from: V3(1, 1.4, 0), at: V3(0.2, 1, -3)))
        XCTAssertEqual(dot(s.right, s.up), 0, accuracy: 1e-4); XCTAssertEqual(dot(cross(s.right, s.up), s.back), 1, accuracy: 1e-4)
        for (c, r) in [(0, 0), (7, 0), (3.5, 3.5), (1.25, 6.5), (6, 2)] as [(Float, Float)] {
            let hit = try XCTUnwrap(SensorOptics.project(s.origin + SensorOptics.ray(col: c, row: r, s) * 2, s))
            XCTAssertEqual(hit.col, c, accuracy: 0.02); XCTAssertEqual(hit.row, r, accuracy: 0.02)
        }
        let cam = Pose.identity, right = Mounting(right: 0, up: 0, yaw: 10, pitch: 0, turn: 0).sensorPose(camera: cam)
        XCTAssertGreaterThan(right.forward.x, 0.17); XCTAssertGreaterThan(Mounting(right: 0, up: 0, yaw: 0, pitch: 10, turn: 0).sensorPose(camera: cam).forward.y, 0.17)
    }

    func testPoseHistoryFindsTheRightMoment() throws {
        var h = PoseHistory()
        for i in 0...60 { let t = Double(i) / 60; h.add(Pose.looking(from: V3(Float(t), 0, 0), at: V3(Float(t), 0, -1)), at: t) }
        XCTAssertEqual(try XCTUnwrap(h.pose(at: 0.505)).origin.x, 0.505, accuracy: 0.002)
        XCTAssertNil(h.pose(at: 3)); XCTAssertEqual(h.turnRate(at: 0.5), 0, accuracy: 0.5)
    }

    /// Sweep the made-up room and compare the finished map with the real temperatures.
    static func scan(seconds: Float, cell: Float = 0.04, coarse: Bool = false, lagError: Float = 0) -> HeatField {
        let room = DemoRoom(), field = HeatField(size: cell), m = Mounting(); var last: HeatImage?
        for i in 0..<Int(seconds * 10) {
            let t = Float(i) / 10, cam = DemoRoom.sweep(t)
            let img = room.heat(sensor: m.sensorPose(camera: DemoRoom.sweep(t - lagError)), noise: 0.6).smoothed(after: last); last = img
            var pts = room.depthGrid(camera: cam, columns: coarse ? 14 : 48, rows: coarse ? 18 : 64, noise: 0.012), cols = coarse ? 14 : 48
            if coarse { (pts, cols) = Surface.refine(points: pts, columns: cols, by: 4) }
            field.integrate(Surface.samples(points: pts, columns: cols, eye: cam.origin), image: img, sensor: m.sensorPose(camera: cam))
        }
        return field
    }
    /// The room's real area that the camera and sensor both looked at, counted on a 4 cm grid.
    static func seenArea(seconds: Float) -> Float {
        let room = DemoRoom(), m = Mounting(); var seen = Set<SIMD3<Int32>>()
        for i in 0..<Int(seconds * 10) {
            let cam = DemoRoom.sweep(Float(i) / 10), s = m.sensorPose(camera: cam)
            for p in room.depthGrid(camera: cam, columns: 96, rows: 128) { if let p, SensorOptics.project(p, s) != nil { seen.insert(SIMD3<Int32>(Int32((p.x / 0.08 + 0.01).rounded()), Int32((p.y / 0.08 + 0.01).rounded()), Int32((p.z / 0.08 + 0.01).rounded()))) } }
        }
        return Float(seen.count) * 0.0064
    }
    static func errors(_ f: HeatField) -> (mean: Float, off: Float) {
        let room = DemoRoom(); var sum: Float = 0, n: Float = 0, stray: Float = 0
        for c in f.cells {
            guard let h = room.hit(from: c.position + c.normal * 0.3, along: -c.normal) else { stray += 1; continue }
            if abs(h.distance - 0.3) > 0.05 { stray += 1; continue }
            sum += abs(h.temp - c.temp); n += 1
        }
        return (sum / max(n, 1), stray / Float(max(f.cells.count, 1)))
    }

    func testMapMatchesTheRoom() {
        let f = Self.scan(seconds: 40), e = Self.errors(f)
        print("real area seen \(Self.seenArea(seconds: 40)) m2"); print("map: \(f.cells.count) patches, \(f.areaM2) m2, mean error \(e.mean) C, stray \(e.off * 100) %")
        XCTAssertGreaterThan(f.areaM2, 14); XCTAssertLessThan(e.mean, 1.6); XCTAssertLessThan(e.off, 0.03)
        XCTAssertEqual(f.areaM2, Self.seenArea(seconds: 40), accuracy: 5)                 // a second skin on the walls would blow past the real area
        let hot = f.hottest!, cold = f.coldest!
        XCTAssertLessThan(length(hot.position - V3(0, 0.38, -3.6)), 0.5)                  // the radiator
        XCTAssertLessThan(cold.temp, 14); XCTAssertLessThan(abs(cold.position.x), 1.0)     // the window
    }

    func testCoarsePhonesStillMap() {
        let f = Self.scan(seconds: 40, coarse: true), e = Self.errors(f)
        print("coarse: \(f.cells.count) patches, \(f.areaM2) m2, mean error \(e.mean) C, stray \(e.off * 100) %")
        XCTAssertGreaterThan(f.areaM2, 12); XCTAssertLessThan(e.mean, 1.8); XCTAssertLessThan(e.off, 0.07)   // a little rounding in the corners
    }

    /// Looks straight at a slanted, noisy wall and counts spots where no drawn patch covers it.
    func testDrawnSurfaceHasNoGaps() {
        for angle: Float in [0, 0.3, 0.7] {
            let f = HeatField(size: 0.04), n = normalize(V3(sinf(angle), 0, cosf(angle))), side = normalize(cross(V3(0, 1, 0), n)), eye = n * 1.5
            let pose = Pose.looking(from: eye, at: .zero, up: V3(0, 1, 0)), hot = HeatImage([Float](repeating: 25, count: 64)); var g = Dice(seed: 7)
            for _ in 0..<40 { f.integrate((0..<1500).map { _ in
                let p = side * Float.random(in: -0.6...0.6, using: &g) + V3(0, 1, 0) * Float.random(in: -0.6...0.6, using: &g)
                return SurfaceSample(point: p + n * Float.random(in: -0.008...0.008, using: &g), normal: normalize(n + V3(Float.random(in: -0.1...0.1, using: &g), Float.random(in: -0.1...0.1, using: &g), 0)))
            }, image: hot, sensor: pose) }
            var tris: [(V3, V3, V3)] = []; for k in f.allChunks { let m = f.mesh(k); for t in stride(from: 0, to: m.indices.count, by: 3) { tris.append((m.positions[Int(m.indices[t])], m.positions[Int(m.indices[t + 1])], m.positions[Int(m.indices[t + 2])])) } }
            var missed = 0, total = 0
            for a in stride(from: Float(-0.5), through: 0.5, by: 0.013) { for b in stride(from: Float(-0.5), through: 0.5, by: 0.013) {
                total += 1; let p = side * a + V3(0, 1, 0) * b
                func flat(_ q: V3) -> SIMD2<Float> { SIMD2(dot(q - p, side), q.y - p.y) }
                func turn(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float { a.x * b.y - a.y * b.x }
                if !tris.contains(where: { t in let x = flat(t.0), y = flat(t.1), z = flat(t.2), d = [turn(x, y), turn(y, z), turn(z, x)]; return d.allSatisfy { $0 >= -1e-6 } || d.allSatisfy { $0 <= 1e-6 } }) { missed += 1 }
            } }
            print("gaps at \(angle) rad: \(missed) of \(total)"); XCTAssertLessThan(Float(missed) / Float(total), 0.02)   // hairline seams where a slanted wall's tiles step
        }
    }

    func testCloserLookTakesOver() {
        let f = HeatField(size: 0.04), s = [SurfaceSample(point: V3(0, 0, -3), normal: V3(0, 0, 1))]
        for _ in 0..<50 { f.integrate(s, image: HeatImage([Float](repeating: 20, count: 64)), sensor: .identity) }
        let near = Pose(origin: V3(0, 0, -2.6), right: V3(1, 0, 0), up: V3(0, 1, 0), back: V3(0, 0, 1))
        for _ in 0..<4 { f.integrate(s, image: HeatImage([Float](repeating: 30, count: 64)), sensor: near) }
        XCTAssertEqual(f.cells.count, 1); XCTAssertGreaterThan(f.cells[0].temp, 27)
    }

    func testSaveLoadAndExports() throws {
        let f = Self.scan(seconds: 6), st = try XCTUnwrap(f.stats)
        let info = HeatMapFile.Info(name: "Living room", date: Date(timeIntervalSince1970: 1_800_000_000), cellSize: f.size, range: .fitting(low: st.low, high: st.high),
                                    labels: [TempLabel(x: 1, y: 2, z: 3, temp: 21)], average: st.average, area: st.area)
        let back = try HeatMapFile(try HeatMapFile(info: info, cells: f.cells).encoded())
        XCTAssertEqual(back.info, info); XCTAssertEqual(back.cells.count, f.cells.count); XCTAssertEqual(back.cells[5].position, f.cells[5].position)
        XCTAssertThrowsError(try HeatMapFile(Data("nope".utf8))); XCTAssertThrowsError(try HeatMapFile(Data("MHT1\u{1}\u{0}\u{0}\u{0}x".utf8)))
        XCTAssertEqual(back.csv(unit: .celsius).split(separator: "\n").count, f.cells.count + 1)
        let ply = back.ply(palette: .iron); XCTAssertTrue(String(decoding: ply.prefix(200), as: UTF8.self).contains("element vertex \(f.cells.count * 4)\n"))
        let head = String(decoding: ply.prefix(400), as: UTF8.self), start = head.range(of: "end_header\n")!.upperBound
        XCTAssertEqual(ply.count, head.distance(from: head.startIndex, to: start) + f.cells.count * 4 * 15 + f.cells.count * 2 * 13)
    }

    func testPaletteAndUnits() {
        XCTAssertEqual(Palette.iron.rgb(-1), SIMD3(4, 2, 22)); XCTAssertEqual(Palette.white.rgb(2), SIMD3(255, 255, 255)); XCTAssertEqual(Palette.aurora.strip().count, 1024)
        XCTAssertEqual(TempUnit.fahrenheit.text(100), "212.0°"); XCTAssertEqual(TempUnit.celsius.text(21.26), "21.3°")
        let r = TempRange.fitting(low: 20, high: 20.5); XCTAssertEqual(r.high - r.low, 4, accuracy: 1e-4)
    }
}

/// The same "random" numbers every run.
struct Dice: RandomNumberGenerator {
    var seed: UInt64
    mutating func next() -> UInt64 { seed &+= 0x9E3779B97F4A7C15; var z = seed; z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9; z = (z ^ (z >> 27)) &* 0x94D049BB133111EB; return z ^ (z >> 31) }
}
