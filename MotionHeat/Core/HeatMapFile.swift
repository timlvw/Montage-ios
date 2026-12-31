import Foundation

struct TempLabel: Codable, Equatable, Identifiable {
    var id = UUID()
    var x: Float, y: Float, z: Float
    var temp: Float
    var point: V3 { V3(x, y, z) }
}

/// A saved map: a little JSON header, then the patches.
struct HeatMapFile {
    struct Info: Codable, Equatable {
        var name: String
        var date: Date
        var cellSize: Float
        var range: TempRange
        var labels: [TempLabel]
        var average: Float
        var area: Float
    }
    var info: Info
    var cells: [HeatCell]
    static let magic = Array("MHT1".utf8)
    enum Problem: Error { case notAMap }

    func encoded() throws -> Data {
        let e = JSONEncoder(); e.dateEncodingStrategy = .secondsSince1970
        let head = try e.encode(info); var d = Data(Self.magic)
        func put(_ v: UInt32) { d.append(contentsOf: [UInt8(v & 255), UInt8(v >> 8 & 255), UInt8(v >> 16 & 255), UInt8(v >> 24)]) }
        put(UInt32(head.count)); d.append(head); put(UInt32(cells.count))
        d.reserveCapacity(d.count + cells.count * 32)
        for c in cells { for f in [c.position.x, c.position.y, c.position.z, c.normal.x, c.normal.y, c.normal.z, c.temp, c.weight] { put(f.bitPattern) } }
        return d
    }

    static func info(from data: Data) throws -> (Info, Int) {
        let b = [UInt8](data.prefix(8))
        guard b.count == 8, Array(b[0..<4]) == magic else { throw Problem.notAMap }
        let n = Int(b[4]) | Int(b[5]) << 8 | Int(b[6]) << 16 | Int(b[7]) << 24
        guard n > 0, data.count >= 12 + n else { throw Problem.notAMap }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .secondsSince1970
        return (try dec.decode(Info.self, from: data.subdata(in: data.startIndex + 8 ..< data.startIndex + 8 + n)), 8 + n)
    }

    init(info: Info, cells: [HeatCell]) { self.info = info; self.cells = cells }

    init(_ data: Data) throws {
        let (i, at) = try Self.info(from: data), b = [UInt8](data)
        func u32(_ o: Int) -> UInt32 { UInt32(b[o]) | UInt32(b[o + 1]) << 8 | UInt32(b[o + 2]) << 16 | UInt32(b[o + 3]) << 24 }
        let n = Int(u32(at)); guard b.count >= at + 4 + n * 32 else { throw Problem.notAMap }
        info = i; cells = []; cells.reserveCapacity(n)
        for k in 0..<n {
            let f = (0..<8).map { Float(bitPattern: u32(at + 4 + k * 32 + $0 * 4)) }
            guard f.allSatisfy(\.isFinite) else { throw Problem.notAMap }
            cells.append(HeatCell(position: V3(f[0], f[1], f[2]), normal: V3(f[3], f[4], f[5]), temp: f[6], weight: f[7], best: f[7] / 4))
        }
    }

    /// One row per patch, metres and degrees.
    func csv(unit: TempUnit) -> String {
        var s = "x_m,y_m,z_m,temperature_\(unit == .celsius ? "C" : "F")\n"
        for c in cells { s += String(format: "%.3f,%.3f,%.3f,%.2f\n", Double(c.position.x), Double(c.position.y), Double(c.position.z), Double(unit.value(c.temp))) }
        return s
    }

    /// Coloured 3D model that MeshLab, Blender and most viewers open.
    func ply(palette: Palette) -> Data {
        let field = HeatField(size: info.cellSize, cells: cells); var verts = Data(), faces = Data(); var nv = 0, nf = 0
        func f32(_ v: Float, _ d: inout Data) { withUnsafeBytes(of: v.bitPattern.littleEndian) { d.append(contentsOf: $0) } }
        for k in field.allChunks {
            let m = field.mesh(k), base = UInt32(nv)
            for i in m.positions.indices {
                let p = m.positions[i]; f32(p.x, &verts); f32(p.y, &verts); f32(p.z, &verts)
                let c = palette.rgb(info.range.position(m.temps[i])); verts.append(contentsOf: [c.x, c.y, c.z])
            }
            for t in stride(from: 0, to: m.indices.count, by: 3) {
                faces.append(3); for q in 0..<3 { withUnsafeBytes(of: (m.indices[t + q] + base).littleEndian) { faces.append(contentsOf: $0) } }
            }
            nv += m.positions.count; nf += m.indices.count / 3
        }
        let head = "ply\nformat binary_little_endian 1.0\nelement vertex \(nv)\nproperty float x\nproperty float y\nproperty float z\nproperty uchar red\nproperty uchar green\nproperty uchar blue\nelement face \(nf)\nproperty list uchar uint vertex_indices\nend_header\n"
        return Data(head.utf8) + verts + faces
    }
}
