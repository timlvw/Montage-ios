import Foundation

/// A spot on a real surface that the phone found.
struct SurfaceSample { var point: V3; var normal: V3 }

/// The map: small patches of surface, each with a running temperature.
struct HeatCell: Equatable {
    var position: V3
    var normal: V3
    var temp: Float
    var weight: Float
    var best: Float              // strongest single look so far; close, square-on looks count for more
}

struct ChunkKey: Hashable { var x: Int32, y: Int32, z: Int32 }

/// Triangles for one block of the map. `temps` is one value per corner.
struct ChunkMesh { var positions: [V3] = []; var normals: [V3] = []; var temps: [Float] = []; var indices: [UInt32] = [] }

final class HeatField {
    let size: Float                                  // patch size in metres
    private(set) var cells: [HeatCell] = []
    private var index: [Int64: Int32] = [:]
    private var chunks: [ChunkKey: [Int32]] = [:]
    private(set) var dirty: Set<ChunkKey> = []
    static let limit = 120_000

    init(size: Float) { self.size = size }

    convenience init(size: Float, cells: [HeatCell]) {
        self.init(size: size)
        for c in cells { insert(c, key: key(c.position)) }
    }

    /// Boxes along a slanted wall cover more than their own footprint, so count each one by the way it faces.
    var areaM2: Float {
        cells.reduce(0) { let n = $1.normal; return $0 + size * size / max(abs(n.x), abs(n.y), abs(n.z), 0.5) }
    }
    var isEmpty: Bool { cells.isEmpty }
    var allChunks: [ChunkKey] { Array(chunks.keys) }

    @inline(__always) private func grid(_ p: V3) -> (Int, Int, Int) {
        (Int((p.x / size).rounded(.down)), Int((p.y / size).rounded(.down)), Int((p.z / size).rounded(.down)))
    }
    @inline(__always) private func pack(_ x: Int, _ y: Int, _ z: Int) -> Int64 {
        (Int64(x & 0x1FFFFF) << 42) | (Int64(y & 0x1FFFFF) << 21) | Int64(z & 0x1FFFFF)
    }
    @inline(__always) private func key(_ p: V3) -> Int64 { let g = grid(p); return pack(g.0, g.1, g.2) }
    @inline(__always) private func chunk(_ p: V3) -> ChunkKey {
        let s = size * 24
        return ChunkKey(x: Int32((p.x / s).rounded(.down)), y: Int32((p.y / s).rounded(.down)), z: Int32((p.z / s).rounded(.down)))
    }

    /// The room axis a surface faces most: 0, 1 or 2 for x, y or z.
    @inline(__always) private static func facingAxis(_ n: V3) -> Int {
        let a = V3(abs(n.x), abs(n.y), abs(n.z)); return a.x >= a.y && a.x >= a.z ? 0 : (a.y >= a.z ? 1 : 2)
    }

    private func insert(_ c: HeatCell, key k: Int64) {
        if index[k] != nil { return }
        let n = Int32(cells.count)
        cells.append(c); index[k] = n
        let ch = chunk(c.position); chunks[ch, default: []].append(n); dirty.insert(ch)
        // Blocks next door may have reached into this spot
        for a in 0..<3 { for d in [-size, size] { var q = c.position; q[a] += d; let o = chunk(q); if o != ch, chunks[o] != nil { dirty.insert(o) } } }
    }

    /// The patch this sample belongs to: its own box, or the next one along the way the surface faces, so depth
    /// noise doesn't grow a second skin on a wall.
    private func find(_ s: SurfaceSample) -> Int? {
        let g = grid(s.point)
        if let i = index[pack(g.0, g.1, g.2)] { return Int(i) }
        let axis = Self.facingAxis(s.normal)
        for step in [1, -1] {
            guard let i = index[pack(g.0 + (axis == 0 ? step : 0), g.1 + (axis == 1 ? step : 0), g.2 + (axis == 2 ? step : 0))] else { continue }
            let c = cells[Int(i)]
            if abs(dot(c.position - s.point, c.normal)) < size, dot(c.normal, s.normal) > 0.3 { return Int(i) }
        }
        return nil
    }

    /// Paint one heat picture onto the surfaces in front of the sensor. Returns how many patches it touched.
    @discardableResult
    func integrate(_ samples: [SurfaceSample], image: HeatImage, sensor: Pose) -> Int {
        var touched = 0
        for s in samples {
            guard let hit = SensorOptics.project(s.point, sensor), hit.distance < 8 else { continue }
            let facing = dot(s.normal, normalize(sensor.origin - s.point))
            guard facing > 0.12 else { continue }
            let edge = max(abs(hit.col - 3.5), abs(hit.row - 3.5))
            let spread = hit.distance + 0.25
            let w = facing * (edge > 3.5 ? 0.35 : 1) / (spread * spread)
            let t = image.sample(col: hit.col, row: hit.row)
            touched += 1
            if let i = find(s) {
                var c = cells[i]
                c.best = max(c.best, w)
                let old = min(c.weight, c.best * 14)          // remembers about a second and a half, and lets a closer look take over
                c.temp = (c.temp * old + t * w) / (old + w)
                c.weight = old + w
                c.normal = normalize(c.normal + (s.normal - c.normal) * 0.08)
                // Settle toward the average depth, staying in the same box
                let settled: V3 = c.position + c.normal * (dot(s.point - c.position, c.normal) * 0.12)
                if grid(settled) == grid(c.position) { c.position = settled }
                cells[i] = c
                dirty.insert(chunk(c.position))
            } else if cells.count < Self.limit {
                insert(HeatCell(position: s.point, normal: s.normal, temp: t, weight: w, best: w), key: key(s.point))
            }
        }
        return touched
    }

    func takeDirty(max n: Int = .max) -> [ChunkKey] {
        let out = Array(dirty.prefix(n)); out.forEach { dirty.remove($0) }; return out
    }

    /// Temperature between patches, so the picture blends instead of showing tiles.
    func blended(at p: V3, fallback: Float) -> Float {
        let g = grid(p - V3(repeating: size / 2)); var sum: Float = 0, total: Float = 0
        for x in 0...1 { for y in 0...1 { for z in 0...1 {
            guard let i = index[pack(g.0 + x, g.1 + y, g.2 + z)] else { continue }
            let c = cells[Int(i)], w = max(0, 1 - length(c.position - p) / (size * 1.8))
            sum += c.temp * w; total += w
        } } }
        return total > 0.01 ? sum / total : fallback
    }

    func mesh(_ k: ChunkKey) -> ChunkMesh {
        var m = ChunkMesh()
        guard let list = chunks[k] else { return m }
        m.positions.reserveCapacity(list.count * 4); m.normals.reserveCapacity(list.count * 4)
        m.temps.reserveCapacity(list.count * 4); m.indices.reserveCapacity(list.count * 6)
        for i in list {
            let c = cells[Int(i)], n = c.normal, g = grid(c.position)
            // Tile the surface along the room's grid, tilted to lie on it, so neighbours meet without gaps
            let w = Self.facingAxis(n), u = (w + 1) % 3, v = (w + 2) % 3
            let box = [g.0, g.1, g.2]
            func open(_ axis: Int, _ step: Int) -> Bool {
                for depth in -1...1 { var q = box; q[axis] += step; q[w] += depth; if index[pack(q[0], q[1], q[2])] != nil { return false } }
                return true
            }
            // Where nothing is next door, reach half a patch further: that closes single missed spots
            let u0 = Float(box[u]) - (open(u, -1) ? 0.5 : 0), u1 = Float(box[u] + 1) + (open(u, 1) ? 0.5 : 0)
            let v0 = Float(box[v]) - (open(v, -1) ? 0.5 : 0), v1 = Float(box[v] + 1) + (open(v, 1) ? 0.5 : 0)
            let base = UInt32(m.positions.count), lift: V3 = n * 0.004
            for (cu, cv) in [(u0, v0), (u1, v0), (u1, v1), (u0, v1)] {
                var q = c.position; q[u] = cu * size; q[v] = cv * size
                let slope: Float = n[u] * (q[u] - c.position[u]) + n[v] * (q[v] - c.position[v])
                q[w] = c.position[w] - slope / n[w]
                m.positions.append(q + lift); m.normals.append(n); m.temps.append(blended(at: q, fallback: c.temp))
            }
            m.indices += [base, base + 1, base + 2, base, base + 2, base + 3]
        }
        return m
    }

    /// First patch along a line of sight, for tapping on the map.
    func hit(from o: V3, along d: V3) -> HeatCell? {
        var best: HeatCell?, nearest = Float.greatestFiniteMagnitude
        let dir = normalize(d)
        for c in cells {
            let v = c.position - o, along = dot(v, dir)
            guard along > 0.05, along < nearest, length(v - dir * along) < size * 0.8 else { continue }
            nearest = along; best = c
        }
        return best
    }

    var hottest: HeatCell? { cells.filter { $0.weight > $0.best * 1.5 }.max { $0.temp < $1.temp } }
    var coldest: HeatCell? { cells.filter { $0.weight > $0.best * 1.5 }.min { $0.temp < $1.temp } }

    struct Stats: Equatable { var low: Float, high: Float, average: Float, area: Float, count: Int }
    /// Low and high ignore the outer 1 % so one noisy patch can't stretch the colours.
    var stats: Stats? {
        guard cells.count > 20 else { return nil }
        let t = cells.map(\.temp).sorted(), n = t.count
        return Stats(low: t[n / 100], high: t[n - 1 - n / 100], average: t.reduce(0, +) / Float(n), area: areaM2, count: n)
    }
}

/// Turns a grid of measured points into surface samples, dropping edges where the depth jumps.
enum Surface {
    static func samples(points: [V3?], columns: Int, eye: V3) -> [SurfaceSample] {
        let rows = points.count / max(columns, 1); var out: [SurfaceSample] = []
        guard rows > 1, columns > 1 else { return out }
        out.reserveCapacity(points.count)
        for r in 0..<(rows - 1) { for c in 0..<(columns - 1) {
            guard let p = points[r * columns + c], let q = points[r * columns + c + 1], let s = points[(r + 1) * columns + c] else { continue }
            let far = length(p - eye), jump = 0.03 + far * 0.09
            guard length(q - p) < jump, length(s - p) < jump else { continue }
            // A wider triangle gives a steadier direction from noisy depth
            var qq = q, ss = s
            if c + 3 < columns, let w = points[r * columns + c + 3], length(w - p) < jump * 3 { qq = w }
            if r + 3 < rows, let w = points[(r + 3) * columns + c], length(w - p) < jump * 3 { ss = w }
            var n = normalize(cross(qq - p, ss - p)); if dot(n, eye - p) < 0 { n = -n }
            out.append(SurfaceSample(point: p, normal: n))
        } }
        return out
    }

    /// Phones without a depth scanner give a coarse grid of hits; fill in between them where they agree.
    static func refine(points: [V3?], columns: Int, by k: Int) -> (points: [V3?], columns: Int) {
        let rows = points.count / columns, C = (columns - 1) * k + 1, R = (rows - 1) * k + 1
        var out = [V3?](repeating: nil, count: C * R)
        for r in 0..<R { for c in 0..<C {
            let i = min(c / k, columns - 2), j = min(r / k, rows - 2), a = Float(c - i * k) / Float(k), b = Float(r - j * k) / Float(k)
            guard let p00 = points[j * columns + i], let p10 = points[j * columns + i + 1],
                  let p01 = points[(j + 1) * columns + i], let p11 = points[(j + 1) * columns + i + 1] else { continue }
            let mid = (p00 + p10 + p01 + p11) / 4
            // Four corners of a flat patch: opposite corners average to the same point
            guard length((p00 + p11) / 2 - (p10 + p01) / 2) < 0.03 + length(p00 - p11) * 0.10, length(p00 - mid) < 1.2 else { continue }
            let top = p00 * (1 - a) + p10 * a, bottom = p01 * (1 - a) + p11 * a
            out[r * C + c] = top * (1 - b) + bottom * b
        } }
        return (out, C)
    }
}
