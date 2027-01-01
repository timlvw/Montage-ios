import XCTest
@testable import MotionHeat

/// Phones without a depth scanner: distances judged from the picture, put to scale with a few tracked points.
final class GuessTests: XCTestCase {
    /// What the depth model hands over: near and far without a scale, leaning and rippling a little, different every time.
    static func judged(_ v: DepthView, _ g: inout Dice) -> [Float] {
        let a = Float.random(in: 2...9, using: &g), b = Float.random(in: -0.4...1.5, using: &g), lx = Float.random(in: -0.06...0.06, using: &g), ly = Float.random(in: -0.06...0.06, using: &g), ph = Float.random(in: 0...6, using: &g)
        return v.z.indices.map { i in
            let x = Float(i % v.cols) / Float(v.cols) - 0.5, y = Float(i / v.cols) / Float(v.rows) - 0.5, z = v.z[i]; guard z > 0 else { return b }
            return a / z * (1 + lx * x * 2 + ly * y * 2 + 0.03 * sinf(x * 7 + ph) * cosf(y * 5 - ph)) + b
        }
    }
    /// Points the phone tracks: a little off, and one in twelve plainly wrong.
    static func tracked(_ v: DepthView, _ n: Int, _ g: inout Dice) -> [Anchor] {
        (0..<n).compactMap { k in
            let c = Int.random(in: 0..<v.cols, using: &g), r = Int.random(in: 0..<v.rows, using: &g), z = v.z[r * v.cols + c]; guard z > 0 else { return nil }
            return Anchor(x: (Float(c) + 0.5) / Float(v.cols), y: (Float(r) + 0.5) / Float(v.rows), z: z * (k % 12 == 5 ? Float.random(in: 0.5...1.6, using: &g) : Float.random(in: 0.975...1.025, using: &g)), weight: 1)
        }
    }
    /// Half of the upright picture, with the demo room's real distances.
    static func half(_ room: DemoRoom, _ cam: Pose, top: Float, share: Float, cols: Int, rows: Int) -> DepthView {
        let focal = SIMD2<Float>(0.5 / DemoRoom.view.x, 0.5 / DemoRoom.view.y / share), middle = SIMD2<Float>(0.5, (0.5 - top) / share)
        var v = DepthView(cols: cols, rows: rows, z: [Float](repeating: 0, count: cols * rows), focal: focal, middle: middle, pose: cam)
        for r in 0..<rows { for c in 0..<cols {
            let q = v.ray(c, r), side: V3 = cam.right * q.x, high: V3 = cam.up * q.y; var way: V3 = cam.forward + side; way += high; let d: V3 = normalize(way)
            if let h = room.hit(from: cam.origin, along: d) { v.z[r * cols + c] = h.distance * dot(d, cam.forward) }
        } }
        return v
    }
    static func middleError(_ z: [Float], _ truth: [Float]) -> Float { let e = zip(z, truth).filter { $0 > 0 && $1 > 0 }.map { abs($0 / $1 - 1) }.sorted(); return e.isEmpty ? 1 : e[e.count / 2] }

    func testScaleIsFoundAgain() throws {
        let room = DemoRoom(furnished: true); var g = Dice(seed: 11), worst: Float = 0, lost = 0
        for i in 0..<60 {
            let v = room.depthView(camera: DemoRoom.sweep(Float(i) * 0.7), cols: 64, rows: 48)
            guard let f = DepthGuess.metres(near: Self.judged(v, &g), cols: v.cols, rows: v.rows, anchors: Self.tracked(v, 45, &g)) else { lost += 1; continue }
            worst = max(worst, Self.middleError(f.z, v.z))
        }
        print(String(format: "scale: worst look %.1f %% off, %d of 60 not used", worst * 100, lost)); XCTAssertLessThan(worst, 0.07); XCTAssertLessThan(lost, 5)
    }

    func testNothingIsInventedWithoutPoints() {
        let room = DemoRoom(furnished: true); var g = Dice(seed: 2); let v = room.depthView(camera: DemoRoom.sweep(3), cols: 64, rows: 48), near = Self.judged(v, &g)
        XCTAssertNil(DepthGuess.metres(near: near, cols: 64, rows: 48, anchors: Self.tracked(v, 6, &g)))
        let wild = (0..<60).map { _ in Anchor(x: .random(in: 0.01...0.99, using: &g), y: .random(in: 0.01...0.99, using: &g), z: .random(in: 0.3...8, using: &g), weight: 1) }
        if let f = DepthGuess.metres(near: near, cols: 64, rows: 48, anchors: wild) { XCTAssertLessThan(f.trust, 0.6) }
    }

    func testFlatSurfacesComeOutFlat() throws {
        // A bare wall two and a half metres ahead with a box on it, read two and a half percent short and rippled
        let pose = Pose.looking(from: V3(0, 1.4, 0), at: V3(0.3, 1.3, -2.5)); var v = DepthView(cols: 64, rows: 48, z: [Float](repeating: 0, count: 64 * 48), focal: SIMD2(0.8, 1.05), middle: SIMD2(0.5, 0.5), pose: pose); var truth = v.z, box = [Bool](repeating: false, count: v.z.count)
        for r in 0..<48 { for c in 0..<64 {
            let q = v.ray(c, r); let a: V3 = pose.right * q.x, b: V3 = pose.up * q.y; let d: V3 = pose.forward + a + b; var t = -2.5 / d.z; let p = d * t; if abs(p.x - 0.3) < 0.3, abs(p.y + 0.2) < 0.25 { box[r * 64 + c] = true; t = -2.1 / d.z }
            truth[r * 64 + c] = t; v.z[r * 64 + c] = t * (0.975 + 0.008 * sinf(Float(c) * 0.3))
        } }
        let wall = FlatPart(centre: V3(0, 1.4, -2.5), along: V3(1, 0, 0), across: V3(0, 1, 0), half: SIMD2(4, 2)), out = DepthGuess.flatten(v, onto: [wall])
        var kept: Float = 0, wallOff: [Float] = []; for i in truth.indices { if box[i] { kept = max(kept, abs(out.z[i] / truth[i] - 1)) } else { wallOff.append(abs(out.z[i] - truth[i])) } }
        // Spots right beside the box face nowhere in particular, so they are left as they were
        let flat = Float(wallOff.filter { $0 < 0.01 }.count) / Float(wallOff.count)
        print(String(format: "flat wall: %.0f %% of it true to a centimetre; the box on it stays within %.1f %%", flat * 100, kept * 100)); XCTAssertGreaterThan(flat, 0.88); XCTAssertLessThan(kept, 0.06, "the box was pressed into the wall")
        // A surface that ends before the wall does must not bend what's beyond it
        let small = FlatPart(centre: V3(0, 1.4, -2.5), along: V3(1, 0, 0), across: V3(0, 1, 0), half: SIMD2(0.2, 0.2)), part = DepthGuess.flatten(v, onto: [small]); XCTAssertEqual(part.z[0], v.z[0]); XCTAssertEqual(part.z.last, v.z.last)
    }

    /// The whole thing without a scanner: half a picture at a time, scaled by points and by what has been built so far.
    func testRoomFromGuessesAlone() throws {
        let room = DemoRoom(furnished: true), m = Mounting(), share: Float = 0.5676
        func build(flat: Bool) -> (RoomModel, Int) {
            let model = RoomModel(size: 0.04, reach: 0.11); var g = Dice(seed: 21), lost = 0
            let parts = [FlatPart(centre: V3(0.01, 0.012, -2), along: V3(1, 0, 0), across: V3(0, 0, -1), half: SIMD2(2, 1.6)), FlatPart(centre: V3(0, 1.2, -3.59), along: V3(1, 0, 0), across: V3(0, 1, 0), half: SIMD2(2.1, 1.2))]
            for i in 0..<400 {
                let cam = DemoRoom.sweep(Float(i) / 10), s = m.sensorPose(camera: cam), top: Float = i % 2 == 0 ? 0 : 1 - share, C = 65, R = 49
                var v = Self.half(room, cam, top: top, share: share, cols: C, rows: R)
                let near = Self.judged(v, &g), points = Self.tracked(v, 35, &g) + DepthGuess.anchors(from: model, view: v)
                guard let f = DepthGuess.metres(near: near, cols: C, rows: R, anchors: points) else { lost += 1; continue }
                v.z = f.z; if flat { v = DepthGuess.flatten(v, onto: parts) }; model.look(v, photo: NoPhoto(), steady: 1, heat: room.heat(sensor: s, noise: 0.5), sensor: s)
            }
            return (model, lost)
        }
        var median: [Float] = []
        for flat in [false, true] {
            let (model, lost) = build(flat: flat), r = model.finished(), away = r.positions.map { room.away($0) }.sorted(), mid = away[away.count / 2], j = RoomTests.judge(r, room); median.append(mid)
            print(String(format: "guessed room, %@: typically %.1f cm off, 90 %% within %.1f cm, %.1f m2, heat off by %.1f C, %d looks not used", flat ? "with flat surfaces" : "points only", mid * 100, away[away.count * 9 / 10] * 100, j.area, j.heat, lost))
            XCTAssertLessThan(mid, 0.05); XCTAssertLessThan(Float(away.filter { $0 > 0.15 }.count) / Float(away.count), 0.04, "surfaces where there are none"); XCTAssertGreaterThan(j.area, 24); XCTAssertLessThan(lost, 20); XCTAssertLessThan(j.heat, 2.2)
        }
        XCTAssertLessThanOrEqual(median[1], median[0] + 0.002, "the flat surfaces made it worse")
    }
}
