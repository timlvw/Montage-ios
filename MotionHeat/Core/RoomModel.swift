import Foundation

/// What the camera sees as distances: a small picture whose pixels are metres along the view.
struct DepthView {
    var cols: Int, rows: Int
    var z: [Float]                                   // 0 where unknown
    var focal: SIMD2<Float>, middle: SIMD2<Float>    // of the whole picture, whose sides run 0...1
    var scale: SIMD2<Float>, shift: SIMD2<Float>     // picture position to pixel position, whose centres are at .5
    var pose: Pose                                   // right runs along the columns, up runs against the rows

    init(cols: Int, rows: Int, z: [Float], focal: SIMD2<Float>, middle: SIMD2<Float>, pose: Pose, scale: SIMD2<Float>? = nil, shift: SIMD2<Float> = .zero) {
        self.cols = cols; self.rows = rows; self.z = z; self.focal = focal; self.middle = middle; self.pose = pose
        self.scale = scale ?? SIMD2(Float(cols), Float(rows)); self.shift = shift
    }
    /// Direction through a pixel, one metre along the view.
    @inline(__always) func ray(_ c: Int, _ r: Int) -> SIMD2<Float> {
        let p = (SIMD2(Float(c) + 0.5, Float(r) + 0.5) - shift) / scale; let q = (p - middle) / focal; return SIMD2(q.x, -q.y)
    }
    @inline(__always) func point(_ c: Int, _ r: Int, _ d: Float) -> V3 {
        let q = ray(c, r); let side: V3 = pose.right * (q.x * d), high: V3 = pose.up * (q.y * d); return pose.origin + side + high + pose.forward * d
    }
}

/// The camera's picture. Positions run 0...1 from the top left; colours run 0...255.
protocol Photo { func colour(_ x: Float, _ y: Float) -> V3 }
struct NoPhoto: Photo { func colour(_ x: Float, _ y: Float) -> V3 { .zero } }

struct Voxel { var sdf: Float = 1, w: Float = 0, heat: Float = 0, heatW: Float = 0, heatBest: Float = 0 }

/// One face of the surface. Its corners run around it; `slot` names the face inside its block for its piece of photo.
struct RoomFace { var a: Int32, b: Int32, c: Int32, d: Int32; var slot: Int32; var flipped: Bool }

struct BlockMesh {
    var positions: [V3] = [], normals: [V3] = [], temps: [Float] = [], cover: [Float] = [], sure: [Bool] = []
    var cells: [SIMD3<Int32>] = []                   // each corner's place in the whole room, to join blocks
    var faces: [RoomFace] = []
    @inline(__always) func centre(_ f: RoomFace) -> V3 { let s: V3 = positions[Int(f.a)] + positions[Int(f.b)]; let t: V3 = positions[Int(f.c)] + positions[Int(f.d)]; return (s + t) / 4 }
    @inline(__always) func normal(_ f: RoomFace) -> V3 { let s: V3 = normals[Int(f.a)] + normals[Int(f.b)]; let t: V3 = normals[Int(f.c)] + normals[Int(f.d)]; return normalize(s + t) }
    @inline(__always) func heatCover(_ f: RoomFace) -> Float { (cover[Int(f.a)] + cover[Int(f.b)] + cover[Int(f.c)] + cover[Int(f.d)]) / 4 }
    @inline(__always) func temp(_ f: RoomFace) -> Float { (temps[Int(f.a)] + temps[Int(f.b)] + temps[Int(f.c)] + temps[Int(f.d)]) / 4 }
    func area(_ f: RoomFace) -> Float {
        let p = positions[Int(f.a)], q = positions[Int(f.b)], r = positions[Int(f.c)], s = positions[Int(f.d)]
        return (length(cross(q - p, r - p)) + length(cross(r - p, s - p))) / 2
    }
}

final class RoomBlock {
    let at: SIMD3<Int32>
    let v: UnsafeMutablePointer<Voxel>
    fileprivate(set) var mesh = BlockMesh()
    fileprivate var stamp = 0, change: Float = 100
    fileprivate var tiles: [Int32] = []              // face slot to photo piece, -1 for none
    init(_ at: SIMD3<Int32>) { self.at = at; v = .allocate(capacity: 512); v.initialize(repeating: Voxel(), count: 512) }
    deinit { v.deinitialize(count: 512); v.deallocate() }
}

/// The room being built: its shape as distances to the nearest surface, the heat on it, and a piece of photo for every face.
final class RoomModel {
    let size: Float                                  // width of one face in metres
    let reach: Float                                 // how far either side of a surface is remembered
    static let tile = 8                              // photo pixels along a face
    static let blockLimit = 9000, tileLimit = 260_000
    private(set) var blocks: [Int64: RoomBlock] = [:]
    private var order: [RoomBlock] = [], turn = 0, stamp = 0
    private var photo: [UInt8] = [], photoScore: [Float] = [], photoLight: [Float] = []
    private(set) var looks = 0

    /// A longer `reach` suits distances that are only estimates.
    init(size: Float, reach: Float? = nil) { self.size = size; self.reach = reach ?? max(size * 2.5, 0.07) }
    var isEmpty: Bool { blocks.isEmpty }
    var photoPieces: Int { photoScore.count }

    @inline(__always) private static func pack(_ x: Int, _ y: Int, _ z: Int) -> Int64 { (Int64(x & 0x1FFFFF) << 42) | (Int64(y & 0x1FFFFF) << 21) | Int64(z & 0x1FFFFF) }
    @inline(__always) private func blockAt(_ p: V3) -> (Int, Int, Int) {
        let s = size * 8; return (Int((p.x / s).rounded(.down)), Int((p.y / s).rounded(.down)), Int((p.z / s).rounded(.down)))
    }

    // MARK: looking

    /// Adds one look at the room: its shape, the camera's picture, and the heat. Returns the blocks whose drawing changed.
    @discardableResult
    func look(_ view: DepthView, photo picture: Photo?, steady: Float, heat: HeatImage?, sensor: Pose, redraw: Int = 60) -> [RoomBlock] {
        looks += 1; stamp += 1
        let clean = Self.prepare(view), eye = view.pose.origin
        var touched: [RoomBlock] = [], last = Int64.min
        for r in stride(from: 0, to: view.rows, by: 2) { for c in stride(from: 0, to: view.cols, by: 2) {
            let d = clean.z[r * view.cols + c]; guard d > 0 else { continue }
            let p = view.point(c, r, d), away = normalize(p - eye) * reach
            for q in [p - away, p, p + away] {
                let g = blockAt(q), k = Self.pack(g.0, g.1, g.2); if k == last { continue }; last = k
                let b: RoomBlock
                if let have = blocks[k] { b = have } else {
                    guard order.count < Self.blockLimit else { continue }
                    b = RoomBlock(SIMD3(Int32(g.0), Int32(g.1), Int32(g.2))); blocks[k] = b; order.append(b)
                }
                if b.stamp != stamp { b.stamp = stamp; touched.append(b) }
            }
        } }
        let lens = heat.map { HeatLens($0, sensor) }
        for b in touched { update(b, view, clean, lens, carveOnly: false) }
        // Now and then, revisit older blocks in view, so things that moved away disappear
        if !order.isEmpty {
            for _ in 0..<(order.count / 8 + 1) { turn = (turn + 1) % order.count; let b = order[turn]; if b.stamp != stamp { update(b, view, clean, nil, carveOnly: true) } }
        }
        let changed = touched.filter { $0.change > 2 }.sorted { $0.change > $1.change }.prefix(redraw)
        for b in changed { draw(b) }
        if let picture, steady > 0.15 { paint(touched, view, clean, picture, steady) }
        return Array(changed)
    }

    /// Redraws every block that is even slightly out of date.
    func refresh() -> [RoomBlock] { let l = order.filter { $0.change > 0.05 }; l.forEach(draw); return l }

    private struct Clean { var z: [Float]; var facing: [Float]; var normal: [V3] }

    /// Drops pixels on the edges of things, where depth cameras invent points, and works out which way each spot faces.
    private static func prepare(_ v: DepthView) -> Clean {
        let C = v.cols, R = v.rows, n = C * R; var out = [Float](repeating: 0, count: n), face = out, norm = [V3](repeating: .zero, count: n)
        v.z.withUnsafeBufferPointer { z in
            for r in 0..<R { for c in 0..<C {
                let i = r * C + c, d = z[i]; guard d > 0.12, d < 6.5 else { continue }
                let jump = 0.05 + d * 0.07; var ok = true
                for (a, b) in [(r, c - 1), (r, c + 1), (r - 1, c), (r + 1, c)] where a >= 0 && a < R && b >= 0 && b < C { let e = z[a * C + b]; if e > 0, abs(e - d) > jump { ok = false } }
                if ok { out[i] = d }
            } }
        }
        func at(_ r: Int, _ c: Int) -> V3? { guard r >= 0, r < R, c >= 0, c < C else { return nil }; let d = out[r * C + c]; return d > 0 ? v.point(c, r, d) : nil }
        for r in 0..<R { for c in 0..<C where out[r * C + c] > 0 {
            let p = at(r, c)!
            let e = at(r, c + 2) ?? at(r, c + 1) ?? p, w = at(r, c - 2) ?? at(r, c - 1) ?? p, s = at(r + 2, c) ?? at(r + 1, c) ?? p, n = at(r - 2, c) ?? at(r - 1, c) ?? p
            let k = cross(s - n, e - w); guard length(k) > 1e-8 else { out[r * C + c] = 0; continue }
            var m = normalize(k); let look = normalize(v.pose.origin - p); if dot(m, look) < 0 { m = -m }
            norm[r * C + c] = m; face[r * C + c] = dot(m, look)
        } }
        return Clean(z: out, facing: face, normal: norm)
    }

    /// Quick lookups into one heat picture.
    private struct HeatLens {
        let t: [Float], s: Pose
        init(_ h: HeatImage, _ s: Pose) { t = h.t; self.s = s }
        static let limit = tanf(SensorOptics.halfView * radPerDeg), steps = 512
        static let table: [Float] = (0...steps).map { SensorOptics.position(atanf((Float($0) / Float(steps) * 2 - 1) * limit * 0.9999) / radPerDeg) ?? 0 }
        /// Temperature, distance and whether it's near the picture's edge.
        @inline(__always) func read(_ p: V3) -> (temp: Float, far: Float, edge: Bool)? {
            let d = p - s.origin, z = -dot(d, s.back); guard z > 0.05 else { return nil }
            let x = dot(d, s.right) / z, y = -dot(d, s.up) / z; guard abs(x) < Self.limit, abs(y) < Self.limit else { return nil }
            let c = Self.table[Int((x / Self.limit + 1) * 0.5 * Float(Self.steps))], r = Self.table[Int((y / Self.limit + 1) * 0.5 * Float(Self.steps))]
            let cc = clamp(c, 0, 7), rr = clamp(r, 0, 7), i = min(Int(cc), 6), j = min(Int(rr), 6), a = cc - Float(i), b = rr - Float(j)
            let top: Float = t[j * 8 + i] * (1 - a) + t[j * 8 + i + 1] * a, low: Float = t[j * 8 + i + 8] * (1 - a) + t[j * 8 + i + 9] * a
            return (top * (1 - b) + low * b, length(d), c < 0 || c > 7 || r < 0 || r > 7)
        }
    }

    private func update(_ b: RoomBlock, _ view: DepthView, _ clean: Clean, _ lens: HeatLens?, carveOnly: Bool) {
        let s = size, pose = view.pose, fwd = pose.forward, C = view.cols, R = view.rows
        let o = (V3(Float(b.at.x), Float(b.at.y), Float(b.at.z)) * 8 + 0.5) * s, rel = o - pose.origin
        let base = V3(dot(rel, pose.right), dot(rel, pose.up), dot(rel, fwd))
        let dx = V3(pose.right.x, pose.up.x, fwd.x) * s, dy = V3(pose.right.y, pose.up.y, fwd.y) * s, dz = V3(pose.right.z, pose.up.z, fwd.z) * s
        if carveOnly {                                                      // skip blocks the camera isn't looking at
            let mid: V3 = base + (dx + dy + dz) * 3.5; guard mid.z > 0 else { return }
            let x = view.focal.x * mid.x / mid.z + view.middle.x, y = view.middle.y - view.focal.y * mid.y / mid.z; guard x > -0.1, x < 1.1, y > -0.1, y < 1.1 else { return }
        }
        let fx = view.focal.x * view.scale.x, fy = view.focal.y * view.scale.y, cx = view.middle.x * view.scale.x + view.shift.x - 0.5, cy = view.middle.y * view.scale.y + view.shift.y - 0.5
        var change: Float = 0; let near = s * 1.8, reach = self.reach
        clean.z.withUnsafeBufferPointer { Z in clean.facing.withUnsafeBufferPointer { F in
            for k in 0..<8 { for j in 0..<8 {
                var q: V3 = base + dy * Float(j) + dz * Float(k); q -= dx
                for i in 0..<8 {
                    q += dx; let z = q.z; guard z > 0.08 else { continue }
                    let gx = fx * q.x / z + cx, gy = cy - fy * q.y / z
                    guard gx > -0.5, gy > -0.5, gx < Float(C) - 0.5, gy < Float(R) - 0.5 else { continue }
                    let c = min(max(Int(gx.rounded()), 0), C - 1), r = min(max(Int(gy.rounded()), 0), R - 1); let n = r * C + c
                    var d = Z[n]; guard d > 0 else { continue }
                    // Read between pixels where the surface is smooth there
                    let c0 = Int(max(gx, 0)), r0 = Int(max(gy, 0))
                    if c0 + 1 < C, r0 + 1 < R {
                        let m = r0 * C + c0, p = Z[m], q = Z[m + 1], u = Z[m + C], v = Z[m + C + 1]
                        if p > 0, q > 0, u > 0, v > 0 { let a = max(gx, 0) - Float(c0), e = max(gy, 0) - Float(r0); let top: Float = p * (1 - a) + q * a, low: Float = u * (1 - a) + v * a; d = top * (1 - e) + low * e }
                    }
                    let slant = (1 + (q.x * q.x + q.y * q.y) / (z * z)).squareRoot(), facing = max(F[n], 0.2)
                    let dist = (d - z) * slant * facing
                    if dist < -reach { continue }
                    let f = min(1, dist / reach), at = b.v + (i + j * 8 + k * 64)
                    if carveOnly {
                        if at.pointee.w > 0, (d - z) * slant > reach * 2 { let was = at.pointee.sdf; at.pointee.sdf = (was * at.pointee.w + 1) / (at.pointee.w + 1); change += abs(at.pointee.sdf - was) }
                        continue
                    }
                    let add = (0.3 + 0.7 * facing) / (0.5 + z), old = at.pointee.w, now = old + add, was = at.pointee.sdf
                    let sdf = old > 0 ? (was * old + f * add) / now : f
                    at.pointee.sdf = sdf; at.pointee.w = min(now, 14); change += old > 0 ? abs(sdf - was) : 1
                    guard let lens, abs(dist) < near, facing > 0.22 else { continue }
                    let px = o.x + Float(i) * s, py = o.y + Float(j) * s, pz = o.z + Float(k) * s
                    guard let h = lens.read(V3(px, py, pz)), h.far < 8 else { continue }
                    let spread = h.far + 0.25, w = facing * (h.edge ? 0.35 : 1) / (spread * spread), best = max(at.pointee.heatBest, w)
                    let keep = min(at.pointee.heatW, best * 14), before = at.pointee.heat          // about a second and a half, and a closer look takes over
                    at.pointee.heatBest = best; at.pointee.heat = (before * keep + h.temp * w) / (keep + w); at.pointee.heatW = keep + w
                    change += keep > 0 ? abs(at.pointee.heat - before) * 0.15 : 0.4
                }
            } }
        } }
        b.change += change
    }

    // MARK: drawing the surface

    private static let corners: [(Int, Int, Int)] = (0..<8).map { ($0 & 1, $0 >> 1 & 1, $0 >> 2) }
    private static let edges: [(Int, Int)] = [(0, 1), (2, 3), (4, 5), (6, 7), (0, 2), (1, 3), (4, 6), (5, 7), (0, 4), (1, 5), (2, 6), (3, 7)]

    private func draw(_ b: RoomBlock) {
        var near = [UnsafeMutablePointer<Voxel>?](repeating: nil, count: 27)
        for z in 0..<3 { for y in 0..<3 { for x in 0..<3 { near[x + y * 3 + z * 9] = blocks[Self.pack(Int(b.at.x) + x - 1, Int(b.at.y) + y - 1, Int(b.at.z) + z - 1)]?.v } } }
        // Voxels -1...8 around the block, so its edges meet its neighbours'
        var v = [UnsafeMutablePointer<Voxel>?](repeating: nil, count: 1000)
        for z in -1...8 { for y in -1...8 { for x in -1...8 {
            let n = (x + 8) >> 3, m = (y + 8) >> 3, o = (z + 8) >> 3
            guard let p = near[n + m * 3 + o * 9] else { continue }
            let q = p + ((x & 7) + (y & 7) * 8 + (z & 7) * 64); if q.pointee.w > 0.45 { v[(x + 1) + (y + 1) * 10 + (z + 1) * 100] = q }
        } } }
        var m = BlockMesh(), vertex = [Int32](repeating: -1, count: 729)
        let origin = SIMD3<Int32>(b.at.x * 8, b.at.y * 8, b.at.z * 8)
        for z in 0..<9 { for y in 0..<9 { for x in 0..<9 {
            let i = x + y * 10 + z * 100; guard let p0 = v[i], let p1 = v[i + 1], let p2 = v[i + 10], let p3 = v[i + 11], let p4 = v[i + 100], let p5 = v[i + 101], let p6 = v[i + 110], let p7 = v[i + 111] else { continue }
            let s = (p0.pointee.sdf, p1.pointee.sdf, p2.pointee.sdf, p3.pointee.sdf, p4.pointee.sdf, p5.pointee.sdf, p6.pointee.sdf, p7.pointee.sdf)
            let inside = (s.0 < 0 ? 1 : 0) + (s.1 < 0 ? 1 : 0) + (s.2 < 0 ? 1 : 0) + (s.3 < 0 ? 1 : 0) + (s.4 < 0 ? 1 : 0) + (s.5 < 0 ? 1 : 0) + (s.6 < 0 ? 1 : 0) + (s.7 < 0 ? 1 : 0)
            if inside == 0 || inside == 8 { continue }
            let p = [p0, p1, p2, p3, p4, p5, p6, p7]; var sum = V3.zero, n: Float = 0
            for (a, c) in Self.edges {
                let sa = p[a].pointee.sdf, sc = p[c].pointee.sdf; guard (sa < 0) != (sc < 0) else { continue }
                let t = sa / (sa - sc), ka = Self.corners[a], kc = Self.corners[c]
                let from = V3(Float(ka.0), Float(ka.1), Float(ka.2)), to = V3(Float(kc.0), Float(kc.1), Float(kc.2)); sum += from + (to - from) * t; n += 1
            }
            let cell = origin &+ SIMD3(Int32(x - 1), Int32(y - 1), Int32(z - 1)), corner = V3(Float(cell.x), Float(cell.y), Float(cell.z)) + 0.5
            let gx: Float = (s.1 - s.0) + (s.3 - s.2) + (s.5 - s.4) + (s.7 - s.6), gy: Float = (s.2 - s.0) + (s.3 - s.1) + (s.6 - s.4) + (s.7 - s.5), gz: Float = (s.4 - s.0) + (s.5 - s.1) + (s.6 - s.2) + (s.7 - s.3)
            var heat: Float = 0, hw: Float = 0, all: Float = 0, some: Float = 0, sure = false
            for q in p { let k = max(0.02, 1 - abs(q.pointee.sdf)); all += k; if q.pointee.heatW > 0 { some += k; let w = k * min(q.pointee.heatW, 3); heat += q.pointee.heat * w; hw += w; if q.pointee.heatW > q.pointee.heatBest * 1.5 { sure = true } } }
            vertex[x + y * 9 + z * 81] = Int32(m.positions.count)
            m.positions.append((corner + sum / n) * size); m.normals.append(normalize(V3(gx, gy, gz))); m.temps.append(hw > 0 ? heat / hw : 0); m.cover.append(some / all); m.sure.append(sure); m.cells.append(cell)
        } } }
        let step = [1, 10, 100], back = [1, 9, 81]
        for z in 0..<8 { for y in 0..<8 { for x in 0..<8 {
            let i = (x + 1) + (y + 1) * 10 + (z + 1) * 100; guard let p = v[i] else { continue }; let here = p.pointee.sdf < 0
            for a in 0..<3 {
                guard let q = v[i + step[a]], (q.pointee.sdf < 0) != here else { continue }
                let c = (x + 1) + (y + 1) * 9 + (z + 1) * 81, u = back[(a + 1) % 3], w = back[(a + 2) % 3]
                let f0 = vertex[c - u - w], f1 = vertex[c - w], f2 = vertex[c], f3 = vertex[c - u]; guard f0 >= 0, f1 >= 0, f2 >= 0, f3 >= 0 else { continue }
                m.faces.append(RoomFace(a: f0, b: f1, c: f2, d: f3, slot: Int32((x + y * 8 + z * 64) * 3 + a), flipped: !here))
            }
        } } }
        b.mesh = m; b.change = 0
    }

    // MARK: the photo

    private func paint(_ list: [RoomBlock], _ view: DepthView, _ clean: Clean, _ picture: Photo, _ steady: Float) {
        struct Job { var block: RoomBlock, face: RoomFace, score: Float, slot: Int32 }
        let pose = view.pose, eye = pose.origin; var jobs: [Job] = [], ratios: [Float] = []
        @inline(__always) func place(_ p: V3) -> SIMD3<Float>? {
            let d = p - eye, z = -dot(d, pose.back); guard z > 0.1 else { return nil }
            return SIMD3(view.focal.x * dot(d, pose.right) / z + view.middle.x, view.middle.y - view.focal.y * dot(d, pose.up) / z, z)
        }
        for b in list where !b.mesh.faces.isEmpty {
            if b.tiles.isEmpty { b.tiles = [Int32](repeating: -1, count: 1536) }
            for f in b.mesh.faces {
                let p = b.mesh.centre(f), look = eye - p, far = length(look), facing = dot(b.mesh.normal(f), look) / max(far, 0.01); guard facing > 0.2 else { continue }
                let have = b.tiles[Int(f.slot)], score = facing / max(far * far, 0.3) * steady
                if have >= 0, score < photoScore[Int(have)] * 1.3, ratios.count > 300 { continue }
                guard let q = place(p), q.x > 0.03, q.x < 0.97, q.y > 0.03, q.y < 0.97 else { continue }
                // Not hidden behind something nearer
                let c = Int(q.x * view.scale.x + view.shift.x), r = Int(q.y * view.scale.y + view.shift.y); guard c >= 0, r >= 0, c < view.cols, r < view.rows else { continue }
                let d = clean.z[r * view.cols + c]; guard d > 0, abs(d - q.z) < 0.03 + q.z * 0.03 + reach * 0.35 else { continue }
                if have >= 0 {
                    let now = Self.light(picture.colour(q.x, q.y)), was = photoLight[Int(have)]; if now > 25, now < 225, was > 25, was < 225 { ratios.append(was / now) }
                    if score < photoScore[Int(have)] * 1.3 { continue }
                } else if photoScore.count + jobs.count >= Self.tileLimit { continue }
                jobs.append(Job(block: b, face: f, score: score, slot: have))
            }
        }
        // The camera keeps changing its exposure; bring this picture to the brightness of what's already there
        var gain: Float = 1; if ratios.count > 40 { ratios.sort(); gain = powf(clamp(ratios[ratios.count / 2], 0.5, 2), 0.85) }        // not all the way, or small errors add up
        if jobs.count > 3500 { jobs.sort { $0.slot < 0 && $1.slot >= 0 }; jobs.removeLast(jobs.count - 3500) }
        let N = Self.tile, last = Float(N - 1)
        for j in jobs {
            let m = j.block.mesh, a = m.positions[Int(j.face.a)], b = m.positions[Int(j.face.b)], c = m.positions[Int(j.face.c)], d = m.positions[Int(j.face.d)]
            guard let A = place(a), let B = place(b), let C = place(c), let D = place(d) else { continue }
            var slot = Int(j.slot); let fresh = slot < 0
            if fresh { slot = photoScore.count; photoScore.append(0); photoLight.append(0); photo.append(contentsOf: repeatElement(255, count: N * N * 4)); j.block.tiles[Int(j.face.slot)] = Int32(slot) }
            var total: Float = 0
            photo.withUnsafeMutableBufferPointer { px in
                for y in 0..<N { let v = Float(y) / last; for x in 0..<N {
                    let u = Float(x) / last, top: V3 = A * (1 - u) + B * u, low: V3 = D * (1 - u) + C * u, q: V3 = top * (1 - v) + low * v
                    var k = picture.colour(clamp(q.x, 0, 1), clamp(q.y, 0, 1)) * gain; let o = (slot * N * N + y * N + x) * 4
                    if !fresh { k = k * 0.75 + V3(Float(px[o]), Float(px[o + 1]), Float(px[o + 2])) * 0.25 }
                    k = k.clamped(lowerBound: .zero, upperBound: V3(repeating: 255)); total += Self.light(k)
                    px[o] = UInt8(k.x); px[o + 1] = UInt8(k.y); px[o + 2] = UInt8(k.z)
                } }
            }
            photoScore[slot] = j.score; photoLight[slot] = total / Float(N * N)
        }
    }
    @inline(__always) static func light(_ c: V3) -> Float { c.x * 0.3 + c.y * 0.59 + c.z * 0.11 }

    // MARK: answers

    /// The heat drawn over the live camera: only where the sensor has actually looked.
    func heatMesh(_ b: RoomBlock) -> ChunkMesh {
        var out = ChunkMesh(); let m = b.mesh; guard m.cover.contains(where: { $0 > 0.5 }) else { return out }
        out.positions = zip(m.positions, m.normals).map { $0 + $1 * 0.004 }; out.normals = m.normals; out.temps = m.temps
        for f in m.faces where m.cover[Int(f.a)] > 0.5 && m.cover[Int(f.b)] > 0.5 && m.cover[Int(f.c)] > 0.5 && m.cover[Int(f.d)] > 0.5 { out.indices += Self.triangles(f) }
        return out
    }
    static func triangles(_ f: RoomFace) -> [UInt32] {
        let (a, b, c, d) = (UInt32(f.a), UInt32(f.b), UInt32(f.c), UInt32(f.d)); return f.flipped ? [a, c, b, a, d, c] : [a, b, c, a, c, d]
    }
    static func key(_ b: RoomBlock) -> ChunkKey { ChunkKey(x: b.at.x, y: b.at.y, z: b.at.z) }

    struct Spot: Equatable { var position: V3, temp: Float }
    struct Summary: Equatable { var stats: HeatField.Stats; var hottest: Spot?, coldest: Spot?; var room: Float }
    /// Low and high ignore the outer 1 %, so one noisy spot can't stretch the colours.
    func summary() -> Summary? {
        var t: [Float] = [], area: Float = 0, room: Float = 0, hot: Spot?, cold: Spot?
        for b in order { let m = b.mesh; for f in m.faces {
            let a = m.area(f); room += a; guard m.heatCover(f) > 0.5 else { continue }
            let v = m.temp(f); t.append(v); area += a; guard m.sure[Int(f.a)] else { continue }
            if v > hot?.temp ?? -1e9 { hot = Spot(position: m.centre(f), temp: v) }; if v < cold?.temp ?? 1e9 { cold = Spot(position: m.centre(f), temp: v) }
        } }
        guard t.count > 20 else { return nil }; t.sort(); let n = t.count
        return Summary(stats: HeatField.Stats(low: t[n / 100], high: t[n - 1 - n / 100], average: t.reduce(0, +) / Float(n), area: area, count: n), hottest: hot, coldest: cold, room: room)
    }

    private func voxel(_ p: V3) -> Voxel? {
        let g = (p / size); let x = Int(g.x.rounded(.down)), y = Int(g.y.rounded(.down)), z = Int(g.z.rounded(.down))
        guard let b = blocks[Self.pack(x >> 3, y >> 3, z >> 3)] else { return nil }; let v = b.v[(x & 7) + (y & 7) * 8 + (z & 7) * 64]; return v.w > 0.45 ? v : nil
    }
    /// First surface along a line of sight, and its temperature if the sensor has seen it.
    func hit(from o: V3, along d: V3) -> (point: V3, temp: Float?)? {
        let dir = normalize(d); var last: (Float, Float)?, t: Float = 0.1
        while t < 9 {
            guard let v = voxel(o + dir * t) else { last = nil; t += size * 0.5; continue }
            if v.sdf < 0, let l = last { let at = o + dir * (l.0 + (t - l.0) * l.1 / (l.1 - v.sdf)); var sum: Float = 0, w: Float = 0
                for k in RoomModel.corners { let q = at + (V3(Float(k.0), Float(k.1), Float(k.2)) - 0.5) * size; if let n = voxel(q), n.heatW > 0 { sum += n.heat; w += 1 } }
                return (at, w > 0 ? sum / w : nil) }
            last = v.sdf >= 0 ? (t, v.sdf) : nil; t += size * 0.5
        }
        return nil
    }

    // MARK: finishing

    /// The whole room as one surface with one picture, ready to look at, save or send.
    func finished() -> RoomMesh {
        order.forEach(draw)
        var out = RoomMesh(tile: Self.tile), index: [Int64: UInt32] = [:], slots: [Int32] = []
        for b in order {
            let m = b.mesh; var here = [UInt32](repeating: 0, count: m.positions.count)
            for i in m.positions.indices {
                let c = m.cells[i], k = Self.pack(Int(c.x), Int(c.y), Int(c.z))
                if let have = index[k] { here[i] = have } else { let n = UInt32(out.positions.count); index[k] = n; here[i] = n; out.positions.append(m.positions[i]); out.temps.append(m.temps[i]); out.cover.append(m.cover[i]) }
            }
            for f in m.faces {
                out.faces.append(SIMD4(here[Int(f.a)], here[Int(f.b)], here[Int(f.c)], here[Int(f.d)])); out.flipped.append(f.flipped)
                slots.append(b.tiles.isEmpty ? -1 : b.tiles[Int(f.slot)])
            }
        }
        // Drop crumbs: little bits of surface floating on their own
        var parent = Array(0..<out.positions.count); func root(_ i: Int) -> Int { var r = i; while parent[r] != r { parent[r] = parent[parent[r]]; r = parent[r] }; return r }
        for f in out.faces { let a = root(Int(f.x)); for k in [f.y, f.z, f.w] { let c = root(Int(k)); if c != a { parent[c] = a } } }
        var count = [Int](repeating: 0, count: parent.count); for f in out.faces { count[root(Int(f.x))] += 1 }
        let crumb = Int(0.03 / (size * size)) + 4, keep = out.faces.indices.filter { count[root(Int(out.faces[$0].x))] >= crumb }
        out.faces = keep.map { out.faces[$0] }; out.flipped = keep.map { out.flipped[$0] }; slots = keep.map { slots[$0] }
        out.tidy()
        let N = Self.tile, side = max(1, Int(Double(slots.count).squareRoot().rounded(.up))), wide = side * N
        out.side = side; out.picture = [UInt8](repeating: 255, count: wide * wide * 4)
        for (i, s) in slots.enumerated() {
            let x0 = i % side * N, y0 = i / side * N
            for y in 0..<N { let to = ((y0 + y) * wide + x0) * 4
                if s >= 0 { let from = (Int(s) * N + y) * N * 4; for k in 0..<(N * 4) { out.picture[to + k] = photo[from + k] } } }
        }
        fill(&out, slots)
        return out
    }

    /// Faces without a photo take their colours from the faces around them.
    private func fill(_ m: inout RoomMesh, _ slots: [Int32]) {
        let bare = slots.indices.filter { slots[$0] < 0 }; m.unseen = bare.count; guard !bare.isEmpty else { return }
        let N = Self.tile; var sum = [SIMD4<Float>](repeating: .zero, count: m.positions.count)
        for (i, s) in slots.enumerated() where s >= 0 {
            let f = m.faces[i], at = Int(s) * N * N * 4
            for (k, o) in [(f.x, 0), (f.y, N - 1), (f.z, N * N - 1), (f.w, N * (N - 1))] { let q = at + o * 4; sum[Int(k)] += SIMD4(Float(photo[q]), Float(photo[q + 1]), Float(photo[q + 2]), 1) }
        }
        for i in sum.indices where sum[i].w > 0 { sum[i] /= sum[i].w }
        for _ in 0..<40 {
            var add: [Int: SIMD4<Float>] = [:]
            for i in bare { let f = m.faces[i], k = [Int(f.x), Int(f.y), Int(f.z), Int(f.w)], known = k.reduce(SIMD4<Float>.zero) { $0 + sum[$1] }; guard known.w > 0, known.w < 4 else { continue }; for j in k where sum[j].w == 0 { add[j, default: .zero] += known / known.w } }
            if add.isEmpty { break }; for (j, v) in add { sum[j] = v / v.w }
        }
        for i in bare {
            let f = m.faces[i], c = [f.x, f.y, f.z, f.w].map { k -> V3 in let v = sum[Int(k)]; return v.w > 0 ? V3(v.x, v.y, v.z) : V3(120, 124, 130) }, x0 = i % m.side * N, y0 = i / m.side * N
            for y in 0..<N { for x in 0..<N {
                let u = Float(x) / Float(N - 1), v = Float(y) / Float(N - 1), top: V3 = c[0] * (1 - u) + c[1] * u, low: V3 = c[3] * (1 - u) + c[2] * u, q: V3 = top * (1 - v) + low * v, o = ((y0 + y) * m.wide + x0 + x) * 4
                m.picture[o] = UInt8(q.x); m.picture[o + 1] = UInt8(q.y); m.picture[o + 2] = UInt8(q.z)
            } }
        }
    }
}
