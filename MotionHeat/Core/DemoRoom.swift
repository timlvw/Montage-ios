import Foundation

/// A made-up living room with known temperatures. Drives the demo, and checks the mapping against the truth.
struct DemoRoom {
    struct Wall { var origin: V3, u: V3, v: V3; var temp: (Float, Float) -> Float; var shade: Float }   // point = origin + u*a + v*b, a and b 0...1
    let walls: [Wall]

    static func bump(_ a: Float, _ b: Float, _ ca: Float, _ cb: Float, _ sa: Float, _ sb: Float) -> Float {
        let x = (a - ca) / sa, y = (b - cb) / sb; return expf(-(x * x + y * y))
    }
    static func inside(_ a: Float, _ b: Float, _ a0: Float, _ a1: Float, _ b0: Float, _ b1: Float) -> Bool { a >= a0 && a <= a1 && b >= b0 && b <= b1 }

    init() {
        let w: Float = 4.2, h: Float = 2.4, d: Float = 3.6           // metres; the person stands near the open side
        walls = [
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
    }

    func hit(from o: V3, along d: V3) -> (point: V3, normal: V3, temp: Float, distance: Float, shade: Float)? {
        var best: (point: V3, normal: V3, temp: Float, distance: Float, shade: Float)?
        for w in walls {
            var n = normalize(cross(w.u, w.v)); let k = dot(d, n); guard abs(k) > 1e-5 else { continue }
            let t = dot(w.origin - o, n) / k; guard t > 0.02, t < (best?.distance ?? .greatestFiniteMagnitude) else { continue }
            let p = o + d * t, q = p - w.origin, a = dot(q, w.u) / dot(w.u, w.u), b = dot(q, w.v) / dot(w.v, w.v)
            guard a >= 0, a <= 1, b >= 0, b <= 1 else { continue }
            if k > 0 { n = -n }
            best = (p, n, w.temp(a, b), t, w.shade)
        }
        return best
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
