import Foundation

/// A point whose distance is known, by where it shows in the picture (0...1).
struct Anchor { var x: Float, y: Float, z: Float, weight: Float }

/// A flat surface the phone has found: a rectangle around `centre`, reaching `half` along each of its two directions.
struct FlatPart {
    var centre: V3, along: V3, across: V3, half: SIMD2<Float>
    var normal: V3 { normalize(cross(along, across)) }
}

/// Phones without a depth scanner: an AI model says which things are nearer and which are farther, but not by how much.
/// This turns that into metres, using the points and flat surfaces the phone is tracking.
enum DepthGuess {
    /// `near` is bigger for nearer things, in no particular unit. Returns metres along the view, and how well it fits (0...1).
    static func metres(near: [Float], cols: Int, rows: Int, anchors: [Anchor]) -> (z: [Float], trust: Float)? {
        guard near.count == cols * rows, let top = near.max(), let low = near.min(), top - low > 1e-6 else { return nil }
        let span = top - low
        func read(_ x: Float, _ y: Float) -> Float {
            let c = clamp(x * Float(cols) - 0.5, 0, Float(cols) - 1.001), r = clamp(y * Float(rows) - 0.5, 0, Float(rows) - 1.001), i = Int(c), j = Int(r), a = c - Float(i), b = r - Float(j), k = j * cols + i
            let t: Float = near[k] * (1 - a) + near[k + 1] * a, u: Float = near[k + cols] * (1 - a) + near[k + cols + 1] * a; return ((t * (1 - b) + u * b) - low) / span
        }
        let p = anchors.compactMap { a -> (n: Float, q: Float, w: Float, x: Float, y: Float)? in a.z > 0.15 && a.z < 12 && a.x > 0 && a.x < 1 && a.y > 0 && a.y < 1 ? (read(a.x, a.y), 1 / a.z, a.weight, a.x, a.y) : nil }
        guard p.count >= 12 else { return nil }
        // 1/z = a * near + b. Start from the pair of points that the most others agree with, then settle with doubtful points counting less
        var best: (a: Float, b: Float, votes: Float) = (0, 0, 0), seed: UInt32 = 7
        func dice(_ n: Int) -> Int { seed = seed &* 1664525 &+ 1013904223; return Int(seed >> 8) % n }
        func close(_ a: Float, _ b: Float, _ k: (n: Float, q: Float, w: Float, x: Float, y: Float)) -> Float { let g = a * k.n + b; return g > 0.05 ? abs(g / k.q - 1) : 9 }
        for _ in 0..<160 {
            let i = p[dice(p.count)], j = p[dice(p.count)]; guard abs(i.n - j.n) > 0.04 else { continue }
            let a = (i.q - j.q) / (i.n - j.n), b = i.q - a * i.n; guard a > 0 else { continue }
            var v: Float = 0; for k in p where close(a, b, k) < 0.12 { v += k.w }; if v > best.votes { best = (a, b, v) }
        }
        let all = p.reduce(0) { $0 + $1.w }
        if best.votes == 0 {                                                 // everything at much the same distance, as with a bare wall
            let q = p.map(\.q).sorted()[p.count / 2], n = p.map(\.n).sorted()[p.count / 2]; best = (q * 0.35, q - q * 0.35 * n, 0); for k in p where close(best.a, best.b, k) < 0.12 { best.votes += k.w }
        }
        var (a, b) = (best.a, best.b)
        for _ in 0..<6 {
            var s: Float = 0, sn: Float = 0, sq: Float = 0, nn: Float = 0, nq: Float = 0
            for k in p { let e = close(a, b, k) / 0.05, w = k.w / (1 + e * e) / (k.q * k.q); s += w; sn += w * k.n; sq += w * k.q; nn += w * k.n * k.n; nq += w * k.n * k.q }
            let pull = s * 0.0004, det = (nn + pull) * s - sn * sn; guard det > 1e-9 else { break }      // the pull keeps a flat scene from tipping over
            let na = ((nq + pull * a) * s - sn * sq) / det; guard na > 0 else { break }; a = na; b = (sq - na * sn) / s
        }
        let good = p.filter { close(a, b, $0) < 0.15 }; let trust = good.reduce(0) { $0 + $1.w } / max(all, 1e-6); guard good.count >= 8, trust > 0.35 else { return nil }
        // Nothing vouches for what lies far beyond the farthest known points, such as the view through a window
        let known = good.map(\.n).sorted(), few = known[known.count / 20], many = known[known.count * 19 / 20], floor = few - max(0.1, (many - few) * 0.3), reach = good.map { 1 / $0.q }.sorted()[good.count * 19 / 20] * 1.3
        // What's left over changes slowly across the picture and between near and far things, so bend toward the points nearby
        var z = [Float](repeating: 0, count: near.count)
        let pts = good.map { (x: $0.x, y: $0.y * Float(rows) / Float(cols), n: $0.n, e: logf($0.q / max(a * $0.n + b, 0.02)), w: $0.w) }
        let coarse = 4, gc = cols / coarse + 2, gr = rows / coarse + 2, levels = 5
        var bend = [Float](repeating: 0, count: gc * gr * levels)
        for l in 0..<levels { let n = Float(l) / Float(levels - 1); for r in 0..<gr { for c in 0..<gc {
            let x = Float(c * coarse) / Float(cols), y = Float(r * coarse) / Float(cols); var s: Float = 1.2, t: Float = 0
            for k in pts { let dx = (k.x - x) * 7, dy = (k.y - y) * 7, dn = (k.n - n) * 5, d = dx * dx + dy * dy + dn * dn, w = k.w / (1 + d * d); s += w; t += w * k.e }
            bend[(l * gr + r) * gc + c] = t / s
        } } }
        for r in 0..<rows { for c in 0..<cols {
            let i = r * cols + c, n = (near[i] - low) / span; let q = a * n + b; guard n > floor, q > 0.1 else { continue }
            let fl = min(n * Float(levels - 1), Float(levels) - 1.001), l = Int(fl), u = fl - Float(l), fc = Float(c) / Float(coarse), fr = Float(r) / Float(coarse), ci = Int(fc), ri = Int(fr), e = fc - Float(ci), f = fr - Float(ri)
            func at(_ l: Int) -> Float { let k = (l * gr + ri) * gc + ci; let t: Float = bend[k] * (1 - e) + bend[k + 1] * e, v: Float = bend[k + gc] * (1 - e) + bend[k + gc + 1] * e; return t * (1 - f) + v * f }
            let d = 1 / (q * expf(at(l) * (1 - u) + at(l + 1) * u)); if d < reach { z[i] = d }
        } }
        return (z, trust)
    }

    /// Pulls readings onto the flat surfaces they belong to, so walls, floors and tabletops come out true.
    /// A reading belongs when it is close to the surface and faces the same way, which leaves the clutter on a desk alone.
    static func flatten(_ v: DepthView, onto parts: [FlatPart]) -> DepthView {
        guard !parts.isEmpty else { return v }
        var out = v; let eye = v.pose.origin, ready = parts.map { (c: $0.centre - eye, n: $0.normal, u: normalize($0.along), w: normalize($0.across), h: $0.half + 0.08) }
        func at(_ c: Int, _ r: Int) -> V3? { let d = v.z[r * v.cols + c]; return d > 0 ? v.point(c, r, d) - eye : nil }
        for r in 0..<v.rows { for c in 0..<v.cols {
            let i = r * v.cols + c, d = v.z[i]; guard d > 0, let e = at(min(c + 3, v.cols - 1), r), let w = at(max(c - 3, 0), r), let s = at(c, min(r + 3, v.rows - 1)), let n = at(c, max(r - 3, 0)) else { continue }
            let k = cross(s - n, e - w), size = length(k); guard size > 1e-9 else { continue }; let facing = k / size, here = v.point(c, r, d) - eye, ray = here / d
            var best: Float = 1, to = d; let allow = 0.05 + d * 0.035
            for p in ready {
                let lean = abs(dot(facing, p.n)); guard lean > 0.75 else { continue }
                let k = dot(ray, p.n); guard abs(k) > 0.08 else { continue }; let t = dot(p.c, p.n) / k; guard t > 0.15 else { continue }
                let off = abs((d - t) * k) / allow; guard off < best else { continue }
                let q: V3 = ray * t - p.c; guard abs(dot(q, p.u)) < p.h.x, abs(dot(q, p.w)) < p.h.y else { continue }; best = off; to = d + (t - d) * clamp((lean - 0.75) * 8, 0, 1)
            }
            if best < 1 { out.z[i] = d + (to - d) * clamp((1 - best) * 3, 0, 1) }
        } }
        return out
    }

    /// Points on what has been built so far, so each new guess lines up with the ones before it.
    static func anchors(from model: RoomModel, view v: DepthView, across: Int = 11, down: Int = 9, weight: Float = 0.5) -> [Anchor] {
        var out: [Anchor] = []
        for r in 0..<down { for c in 0..<across {
            let x = (Float(c) + 0.5) / Float(across), y = (Float(r) + 0.5) / Float(down), q = (SIMD2(x, y) - v.middle) / v.focal
            let side: V3 = v.pose.right * q.x, high: V3 = v.pose.up * -q.y; let ray: V3 = v.pose.forward + side + high
            if let h = model.hit(from: v.pose.origin, along: ray) { out.append(Anchor(x: x, y: y, z: dot(h.point - v.pose.origin, v.pose.forward), weight: weight)) }
        } }
        return out
    }
}
