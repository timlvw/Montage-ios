import Foundation

/// A made-up living room with known temperatures. Drives the demo, and checks the mapping against the truth.
struct DemoRoom {
    struct Wall { var origin: V3, u: V3, v: V3; var temp: (Float, Float) -> Float; var shade: Float; var look: ((Float, Float) -> V3)? = nil }   // point = origin + u*a + v*b, a and b 0...1
    let walls: [Wall]

    static func bump(_ a: Float, _ b: Float, _ ca: Float, _ cb: Float, _ sa: Float, _ sb: Float) -> Float {
        let x = (a - ca) / sa, y = (b - cb) / sb; return expf(-(x * x + y * y))
    }
    static func inside(_ a: Float, _ b: Float, _ a0: Float, _ a1: Float, _ b0: Float, _ b1: Float) -> Bool { a >= a0 && a <= a1 && b >= b0 && b <= b1 }

    init(furnished: Bool = false) {
        let w: Float = 4.2, h: Float = 2.4, d: Float = 3.6           // metres; the person stands near the open side
        var all = [
            Wall(origin: V3(-w / 2, 0, -d), u: V3(w, 0, 0), v: V3(0, h, 0), temp: { a, b in          // back wall: window above a radiator
                if Self.inside(a, b, 0.32, 0.68, 0.42, 0.86) { return 9 + 3 * abs(a - 0.5) }
                return 20 + 26 * Self.bump(a, b, 0.5, 0.16, 0.17, 0.12) + 1.4 * b }, shade: 0.62),
            Wall(origin: V3(-w / 2, 0, 0), u: V3(0, 0, -d), v: V3(0, h, 0), temp: { a, b in          // left: cold draught in the corner by the floor
                20.5 + 1.2 * b - 7 * Self.bump(a, b, 1, 0, 0.22, 0.4) }, shade: 0.5),
            Wall(origin: V3(w / 2, 0, -d), u: V3(0, 0, d), v: V3(0, h, 0), temp: { a, b in           // right: hot pipe behind the plaster, warm TV
                20.5 + 1.2 * b + 13 * expf(-powf((a - 0.34) / 0.045, 2)) + 11 * Self.bump(a, b, 0.72, 0.5, 0.13, 0.16) }, shade: 0.54),
            Wall(origin: V3(-w / 2, 0, 0), u: V3(w, 0, 0), v: V3(0, 0, -d), temp: { a, b in          // floor: heating loop
                20 + 6 * (0.5 + 0.5 * cosf(a * 22)) * Self.bump(a, b, 0.5, 0.45, 0.42, 0.42) }, shade: 0.42),
        ]
        if furnished {
            all[0].look = Self.backWall; all[1].look = Self.leftWall; all[2].look = Self.rightWall; all[3].look = Self.floor
            func box(_ lo: V3, _ hi: V3, _ colour: V3, _ temp: @escaping (V3) -> Float) {
                let s = hi - lo
                func face(_ o: V3, _ u: V3, _ v: V3, _ light: Float) { all.append(Wall(origin: o, u: u, v: v, temp: { a, b in temp(o + u * a + v * b) }, shade: 0.5, look: { a, b in colour * light * (0.93 + 0.07 * sinf((a + b) * 40)) })) }
                face(V3(lo.x, hi.y, lo.z), V3(s.x, 0, 0), V3(0, 0, s.z), 1.08); face(V3(lo.x, lo.y, hi.z), V3(s.x, 0, 0), V3(0, s.y, 0), 0.92)
                face(V3(hi.x, lo.y, lo.z), V3(0, 0, s.z), V3(0, s.y, 0), 0.78); face(V3(lo.x, lo.y, lo.z), V3(0, 0, s.z), V3(0, s.y, 0), 0.7)
            }
            let sofa = V3(66, 92, 128), wood = V3(150, 104, 62)
            let sat: (V3) -> Float = { p in 21 + 9 * expf(-(powf((p.x + 1.5) / 0.3, 2) + powf((p.z + 1.75) / 0.3, 2))) }              // someone just got up
            box(V3(-1.85, 0, -2.7), V3(-1.1, 0.42, -1.2), sofa, sat); box(V3(-2.08, 0, -2.7), V3(-1.85, 0.82, -1.2), sofa * 0.92, { _ in 21 })
            box(V3(-1.85, 0.42, -2.7), V3(-1.1, 0.6, -2.5), sofa * 0.96, { _ in 21 }); box(V3(-1.85, 0.42, -1.4), V3(-1.1, 0.6, -1.2), sofa * 0.96, { _ in 21 })
            box(V3(-0.45, 0, -2.3), V3(0.45, 0.42, -1.75), wood, { _ in 20.5 }); box(V3(0.1, 0.42, -2.1), V3(0.22, 0.56, -1.98), V3(232, 232, 226), { _ in 52 })   // table and a hot mug
            box(V3(1.62, 0, -3.5), V3(2.08, 1.55, -2.95), V3(206, 210, 214), { p in 21 + 5 * max(0, 1 - p.y / 0.4) })                    // fridge, warm at the bottom
        }
        walls = all
    }

    // What the furnished room looks like, red green blue 0...255
    private static func backWall(_ a: Float, _ b: Float) -> V3 {
        if inside(a, b, 0.31, 0.69, 0.40, 0.88) {
            if !inside(a, b, 0.325, 0.675, 0.42, 0.86) || abs(a - 0.5) < 0.006 || abs(b - 0.64) < 0.008 { return V3(244, 244, 240) }
            return b > 0.55 ? V3(150, 190, 232) - V3(30, 20, 0) * (b - 0.55) * 2 : V3(96, 132, 84)                                           // sky over a hedge
        }
        if inside(a, b, 0.36, 0.64, 0.05, 0.28) { return sinf(a * 420) > 0.55 ? V3(178, 180, 180) : V3(236, 236, 232) }                       // radiator
        if inside(a, b, 0.77, 0.9, 0.5, 0.78) { return inside(a, b, 0.78, 0.89, 0.515, 0.765) ? V3(190, 96 + 90 * b, 60) : V3(40, 36, 32) }   // picture
        return b < 0.04 ? V3(240, 238, 232) : V3(216, 206, 188) * (0.94 + 0.06 * b)
    }
    private static func leftWall(_ a: Float, _ b: Float) -> V3 {
        if inside(a, b, 0.42, 0.7, 0.55, 0.8) { return inside(a, b, 0.43, 0.69, 0.565, 0.785) ? V3(70 + 120 * a, 120, 150 - 60 * b) : V3(50, 40, 34) }
        return b < 0.04 ? V3(240, 238, 232) : V3(176, 190, 180) * (0.94 + 0.06 * b)
    }
    private static func rightWall(_ a: Float, _ b: Float) -> V3 {
        if inside(a, b, 0.6, 0.84, 0.38, 0.62) { return inside(a, b, 0.61, 0.83, 0.39, 0.61) ? V3(24, 28, 40) : V3(12, 12, 14) }              // television
        return b < 0.04 ? V3(240, 238, 232) : V3(204, 196, 184) * (0.94 + 0.06 * b)
    }
    private static func floor(_ a: Float, _ b: Float) -> V3 {
        if inside(a, b, 0.33, 0.68, 0.36, 0.78) { return inside(a, b, 0.345, 0.665, 0.375, 0.765) ? V3(150, 52, 48) : V3(224, 206, 170) }     // rug
        let plank = (a * 26).rounded(.down), tone = 0.86 + 0.14 * abs(sinf(plank * 12.9)), gap = a * 26 - plank < 0.05
        return V3(168, 124, 82) * (gap ? 0.6 : tone)
    }

    /// The camera's view in the demo: sideways and upward reach at one metre.
    static let view = SIMD2<Float>(0.47, 0.63)
    /// What a depth camera would see.
    func depthView(camera c: Pose, cols: Int = 96, rows: Int = 128, noise: Float = 0) -> DepthView {
        var g = SystemRandomNumberGenerator()
        var d = DepthView(cols: cols, rows: rows, z: [Float](repeating: 0, count: cols * rows), focal: SIMD2(0.5 / Self.view.x, 0.5 / Self.view.y), middle: SIMD2(0.5, 0.5), pose: c)
        for r in 0..<rows { for i in 0..<cols {
            let q = d.ray(i, r), dir = normalize(c.forward + c.right * q.x + c.up * q.y); guard let h = hit(from: c.origin, along: dir) else { continue }
            d.z[r * cols + i] = (h.distance + (noise > 0 ? Float.random(in: -noise...noise, using: &g) : 0)) * dot(dir, c.forward)
        } }
        return d
    }
    struct Picture: Photo {
        let room: DemoRoom, camera: Pose; var gain: Float = 1
        func colour(_ x: Float, _ y: Float) -> V3 {
            let d = normalize(camera.forward + camera.right * ((x - 0.5) * 2 * DemoRoom.view.x) + camera.up * ((0.5 - y) * 2 * DemoRoom.view.y))
            guard let h = room.hit(from: camera.origin, along: d) else { return V3(30, 30, 34) }; return (h.colour * gain).clamped(lowerBound: .zero, upperBound: V3(repeating: 255))
        }
    }
    /// Distance from a point to the nearest real surface.
    func away(_ p: V3) -> Float {
        walls.reduce(.greatestFiniteMagnitude) { let q = p - $1.origin, a = clamp(dot(q, $1.u) / dot($1.u, $1.u), 0, 1), b = clamp(dot(q, $1.v) / dot($1.v, $1.v), 0, 1); return min($0, length(q - $1.u * a - $1.v * b)) }
    }

    func hit(from o: V3, along d: V3) -> (point: V3, normal: V3, temp: Float, distance: Float, colour: V3)? {
        var best: (point: V3, normal: V3, temp: Float, distance: Float, wall: Int, a: Float, b: Float)?
        for (i, w) in walls.enumerated() {
            var n = normalize(cross(w.u, w.v)); let k = dot(d, n); guard abs(k) > 1e-5 else { continue }
            let t = dot(w.origin - o, n) / k; guard t > 0.02, t < (best?.distance ?? .greatestFiniteMagnitude) else { continue }
            let p = o + d * t, q = p - w.origin, a = dot(q, w.u) / dot(w.u, w.u), b = dot(q, w.v) / dot(w.v, w.v)
            guard a >= 0, a <= 1, b >= 0, b <= 1 else { continue }
            if k > 0 { n = -n }
            best = (p, n, 0, t, i, a, b)
        }
        guard let k = best else { return nil }; let w = walls[k.wall]
        return (k.point, k.normal, w.temp(k.a, k.b), k.distance, w.look?(k.a, k.b) ?? V3(repeating: w.shade * 255))
    }

    /// What the phone's depth scanner would see: a grid of points across the camera's view.
    func depthGrid(camera c: Pose, columns: Int = 48, rows: Int = 64, noise: Float = 0) -> [V3?] {
        var g = SystemRandomNumberGenerator(), out: [V3?] = []; out.reserveCapacity(columns * rows)
        for r in 0..<rows { for i in 0..<columns {
            let x = (Float(i) + 0.5) / Float(columns) * 2 - 1, y = 1 - (Float(r) + 0.5) / Float(rows) * 2
            let d = normalize(c.forward + c.right * (x * 0.47) + c.up * (y * 0.63))
            guard let h = hit(from: c.origin, along: d) else { out.append(nil); continue }
            out.append(h.point + d * (noise > 0 ? Float.random(in: -noise...noise, using: &g) : 0))
        } }
        return out
    }

    /// What the heat sensor would read: every pixel averages a patch about 8 degrees across.
    func heat(sensor s: Pose, noise: Float = 0) -> HeatImage {
        var g = SystemRandomNumberGenerator()
        return HeatImage((0..<64).map { i in
            var sum: Float = 0, n: Float = 0
            for a in -1...1 { for b in -1...1 {
                let d = SensorOptics.ray(col: Float(i % 8) + Float(a) * 0.36, row: Float(i / 8) + Float(b) * 0.36, s)
                if let h = hit(from: s.origin, along: d) { sum += h.temp; n += 1 }
            } }
            let t = n > 0 ? sum / n : 20
            return ((t + (noise > 0 ? Float.random(in: -noise...noise, using: &g) : 0)) * 4).rounded() / 4
        })
    }

    /// A person slowly sweeping the phone around the room.
    static func sweep(_ t: Float) -> Pose {
        let eye = V3(0.35 * sinf(t * 0.21), 1.45 + 0.05 * sinf(t * 0.9), -0.35 + 0.2 * sinf(t * 0.13))
        let yaw = 1.05 * sinf(t * 0.33), pitch = -0.22 + 0.42 * sinf(t * 0.83)
        return Pose.looking(from: eye, at: eye + V3(sinf(yaw) * cosf(pitch), sinf(pitch), -cosf(yaw) * cosf(pitch)))
    }
}
