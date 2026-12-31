import Foundation

// Plain Swift maths, so everything in Core also builds and is tested off the Mac.
typealias V3 = SIMD3<Float>

@inline(__always) func dot(_ a: V3, _ b: V3) -> Float { a.x * b.x + a.y * b.y + a.z * b.z }
@inline(__always) func cross(_ a: V3, _ b: V3) -> V3 { V3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x) }
@inline(__always) func length(_ a: V3) -> Float { dot(a, a).squareRoot() }
@inline(__always) func normalize(_ a: V3) -> V3 { let l = length(a); return l > 1e-9 ? a / l : V3(0, 1, 0) }
@inline(__always) func clamp(_ v: Float, _ a: Float, _ b: Float) -> Float { min(max(v, a), b) }
let radPerDeg: Float = .pi / 180

/// Where something is and how it is turned. `back` points out of the screen toward the person, so it looks along `-back`.
struct Pose: Equatable {
    var origin: V3
    var right: V3
    var up: V3
    var back: V3
    var forward: V3 { -back }

    static let identity = Pose(origin: .zero, right: V3(1, 0, 0), up: V3(0, 1, 0), back: V3(0, 0, 1))

    static func looking(from o: V3, at t: V3, up worldUp: V3 = V3(0, 1, 0)) -> Pose {
        let b = normalize(o - t), r = normalize(cross(worldUp, b))
        return Pose(origin: o, right: r, up: cross(b, r), back: b)
    }

    /// Blend of two nearby poses.
    func mixed(with p: Pose, _ t: Float) -> Pose {
        let b = normalize(back + (p.back - back) * t)
        let u0 = up + (p.up - up) * t
        let r = normalize(cross(u0, b))
        return Pose(origin: origin + (p.origin - origin) * t, right: r, up: cross(b, r), back: b)
    }

    /// Degrees between two viewing directions.
    func angle(to p: Pose) -> Float { acosf(clamp(dot(back, p.back), -1, 1)) / radPerDeg }
}

/// The last second of phone positions, so a heat frame can be matched to where the phone was when the sensor took it.
struct PoseHistory {
    private var items: [(time: Double, pose: Pose)] = []
    mutating func add(_ pose: Pose, at time: Double) {
        items.append((time, pose))
        if items.count > 90 { items.removeFirst(items.count - 90) }
    }
    mutating func clear() { items.removeAll() }
    func pose(at time: Double) -> Pose? {
        guard let first = items.first, let last = items.last else { return nil }
        if time <= first.time { return first.time - time < 0.05 ? first.pose : nil }
        if time >= last.time { return time - last.time < 0.1 ? last.pose : nil }
        var hi = items.count - 1
        while hi > 0 && items[hi - 1].time > time { hi -= 1 }
        let a = items[hi - 1], b = items[hi], span = b.time - a.time
        return a.pose.mixed(with: b.pose, span > 0 ? Float((time - a.time) / span) : 0)
    }
    /// How fast the phone was turning around that time, in degrees a second.
    func turnRate(at time: Double) -> Float {
        guard let a = pose(at: time - 0.06), let b = pose(at: time + 0.04) else { return 0 }
        return a.angle(to: b) / 0.1
    }
}
