import Foundation

/// A finished room: one surface, a temperature at every corner, and one picture holding a small square of photo for every face.
struct RoomMesh {
    var tile: Int, side = 1                          // photo pixels along a face, and faces along the picture
    var positions: [V3] = [], temps: [Float] = [], cover: [Float] = []
    var faces: [SIMD4<UInt32>] = [], flipped: [Bool] = []
    var picture: [UInt8] = []                        // RGBA, side * tile pixels square
    var unseen = 0                                   // faces the camera never got a good look at
    var wide: Int { side * tile }
    init(tile: Int) { self.tile = tile }

    /// Leaves out corners no face uses.
    mutating func tidy() {
        var new = [UInt32](repeating: .max, count: positions.count), p: [V3] = [], t: [Float] = [], c: [Float] = []
        func use(_ i: UInt32) -> UInt32 { let k = Int(i); if new[k] == .max { new[k] = UInt32(p.count); p.append(positions[k]); t.append(temps[k]); c.append(cover[k]) }; return new[k] }
        faces = faces.map { SIMD4(use($0.x), use($0.y), use($0.z), use($0.w)) }; positions = p; temps = t; cover = c
    }

    /// Where a face's four corners are in the picture, half a pixel in so neighbours don't bleed.
    func corners(_ i: Int) -> [SIMD2<Float>] {
        let w = Float(wide), x = Float(i % side * tile) + 0.5, y = Float(i / side * tile) + 0.5, n = Float(tile - 1)
        return [SIMD2(x, y) / w, SIMD2(x + n, y) / w, SIMD2(x + n, y + n) / w, SIMD2(x, y + n) / w]
    }
    func order(_ i: Int) -> [UInt32] { flipped[i] ? [0, 2, 1, 0, 3, 2] : [0, 1, 2, 0, 2, 3] }

    func centre(_ f: SIMD4<UInt32>) -> V3 { let a: V3 = positions[Int(f.x)] + positions[Int(f.y)], b: V3 = positions[Int(f.z)] + positions[Int(f.w)]; return (a + b) / 4 }
    func temp(_ f: SIMD4<UInt32>) -> Float { (temps[Int(f.x)] + temps[Int(f.y)] + temps[Int(f.z)] + temps[Int(f.w)]) / 4 }
    func heated(_ f: SIMD4<UInt32>) -> Float { (cover[Int(f.x)] + cover[Int(f.y)] + cover[Int(f.z)] + cover[Int(f.w)]) / 4 }
    func normal(_ i: Int) -> V3 { let f = faces[i], n = normalize(cross(positions[Int(f.z)] - positions[Int(f.x)], positions[Int(f.w)] - positions[Int(f.y)])); return flipped[i] ? -n : n }

    /// Photo and heat in one colour. Up to three quarters the heat is tinted onto the photo, so edges and furniture still show through.
    static func blend(_ photo: V3, _ heat: V3, _ amount: Float) -> V3 {
        let light = clamp(0.4 + RoomModel.light(photo) / 255 * 1.0, 0.4, 1.25), plain = clamp((amount - 0.75) * 4, 0, 1)
        let tinted: V3 = heat * (light + (1 - light) * plain)
        return (photo + (tinted - photo) * amount).clamped(lowerBound: .zero, upperBound: V3(repeating: 255))
    }

    /// The picture with the heat painted into it, for programs that only know ordinary textures.
    func baked(heat amount: Float, palette: Palette, range: TempRange) -> [UInt8] {
        var out = picture; let strip = palette.strip(), n = Float(tile - 1)
        for (i, f) in faces.enumerated() {
            let t = SIMD4(temps[Int(f.x)], temps[Int(f.y)], temps[Int(f.z)], temps[Int(f.w)]), c = SIMD4(cover[Int(f.x)], cover[Int(f.y)], cover[Int(f.z)], cover[Int(f.w)])
            guard c.max() > 0 else { continue }
            let x0 = i % side * tile, y0 = i / side * tile
            for y in 0..<tile { let v = Float(y) / n; for x in 0..<tile {
                let u = Float(x) / n, w = SIMD4((1 - u) * (1 - v), u * (1 - v), u * v, (1 - u) * v), known = (w * c).sum(); guard known > 0.01 else { continue }
                let temp = (w * c * t).sum() / known, k = Int(clamp(range.position(temp), 0, 1) * 255) * 4, o = ((y0 + y) * wide + x0 + x) * 4
                let q = Self.blend(V3(Float(picture[o]), Float(picture[o + 1]), Float(picture[o + 2])), V3(Float(strip[k]), Float(strip[k + 1]), Float(strip[k + 2])), amount * Self.shown(known))
                out[o] = UInt8(q.x); out[o + 1] = UInt8(q.y); out[o + 2] = UInt8(q.z)
            } }
        }
        return out
    }
    /// How strongly to draw heat where only part of a face was seen by the sensor.
    static func shown(_ cover: Float) -> Float { clamp((cover - 0.15) / 0.5, 0, 1) }

    /// One row per face that has a temperature.
    func csv(unit: TempUnit) -> String {
        var s = "x_m,y_m,z_m,temperature_\(unit == .celsius ? "C" : "F")\n"
        for f in faces where heated(f) > 0.5 { let p = centre(f); s += String(format: "%.3f,%.3f,%.3f,%.2f\n", Double(p.x), Double(p.y), Double(p.z), Double(unit.value(temp(f)))) }
        return s
    }

    /// A .glb file: the common 3D format for PCs, phones and the web. `image` is the picture as a PNG or JPEG.
    func glb(image: Data, type: String) throws -> Data {
        var pos = Data(), uv = Data(), idx = Data(), lo = V3(repeating: 1e9), hi = V3(repeating: -1e9)
        func put<T>(_ v: T, _ d: inout Data) { withUnsafeBytes(of: v) { d.append(contentsOf: $0) } }
        pos.reserveCapacity(faces.count * 48); uv.reserveCapacity(faces.count * 32); idx.reserveCapacity(faces.count * 24)
        for (i, f) in faces.enumerated() {
            for k in [f.x, f.y, f.z, f.w] { let p = positions[Int(k)]; put(p.x, &pos); put(p.y, &pos); put(p.z, &pos); lo = V3(min(lo.x, p.x), min(lo.y, p.y), min(lo.z, p.z)); hi = V3(max(hi.x, p.x), max(hi.y, p.y), max(hi.z, p.z)) }
            for c in corners(i) { put(c.x, &uv); put(c.y, &uv) }
            for o in order(i) { put((UInt32(i) * 4 + o).littleEndian, &idx) }
        }
        var img = image; while img.count % 4 != 0 { img.append(0) }
        let n = faces.count, a = pos.count, b = a + uv.count, c = b + idx.count
        let json: [String: Any] = [
            "asset": ["version": "2.0", "generator": "MotionHeat"], "scene": 0, "scenes": [["nodes": [0]]], "nodes": [["mesh": 0, "name": "Room"]],
            "extensionsUsed": ["KHR_materials_unlit"],
            "meshes": [["primitives": [["attributes": ["POSITION": 0, "TEXCOORD_0": 1], "indices": 2, "material": 0]]]],
            "materials": [["name": "Room", "doubleSided": true, "pbrMetallicRoughness": ["baseColorTexture": ["index": 0], "metallicFactor": 0, "roughnessFactor": 1], "extensions": ["KHR_materials_unlit": [String: Any]()]] as [String: Any]],
            "textures": [["source": 0, "sampler": 0]], "samplers": [["magFilter": 9729, "minFilter": 9729, "wrapS": 33071, "wrapT": 33071]], "images": [["bufferView": 3, "mimeType": type]],
            "accessors": [["bufferView": 0, "componentType": 5126, "count": n * 4, "type": "VEC3", "min": [lo.x, lo.y, lo.z].map(Double.init), "max": [hi.x, hi.y, hi.z].map(Double.init)] as [String: Any],
                          ["bufferView": 1, "componentType": 5126, "count": n * 4, "type": "VEC2"] as [String: Any], ["bufferView": 2, "componentType": 5125, "count": n * 6, "type": "SCALAR"] as [String: Any]],
            "bufferViews": [["buffer": 0, "byteOffset": 0, "byteLength": a, "target": 34962], ["buffer": 0, "byteOffset": a, "byteLength": b - a, "target": 34962], ["buffer": 0, "byteOffset": b, "byteLength": c - b, "target": 34963], ["buffer": 0, "byteOffset": c, "byteLength": image.count]],
            "buffers": [["byteLength": c + img.count]]]
        var head = try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys]); while head.count % 4 != 0 { head.append(0x20) }
        var out = Data(); out.reserveCapacity(28 + head.count + c + img.count)
        for v in [UInt32(0x46546C67), 2, UInt32(28 + head.count + c + img.count), UInt32(head.count), 0x4E4F534A] { put(v.littleEndian, &out) }
        out.append(head); put(UInt32(c + img.count).littleEndian, &out); put(UInt32(0x004E4942).littleEndian, &out)
        out.append(pos); out.append(uv); out.append(idx); out.append(img)
        return out
    }
}

/// A saved room: a JSON header, the surface, then the picture as a PNG.
struct RoomFile {
    struct Shape: Codable, Equatable { var tile: Int, side: Int, corners: Int, faces: Int, picture: Int }
    private struct Head: Codable { var info: HeatMapFile.Info; var shape: Shape }
    static let magic = Array("MHT2".utf8)
    var info: HeatMapFile.Info, mesh: RoomMesh, image: Data                   // the mesh's own `picture` is left empty; decode `image`

    static func encode(info: HeatMapFile.Info, mesh m: RoomMesh, image: Data) throws -> Data {
        let e = JSONEncoder(); e.dateEncodingStrategy = .secondsSince1970
        let head = try e.encode(Head(info: info, shape: Shape(tile: m.tile, side: m.side, corners: m.positions.count, faces: m.faces.count, picture: image.count)))
        var d = Data(magic); func put(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        d.reserveCapacity(head.count + m.positions.count * 20 + m.faces.count * 17 + image.count + 16); put(UInt32(head.count)); d.append(head)
        for i in m.positions.indices { let p = m.positions[i]; for f in [p.x, p.y, p.z, m.temps[i], m.cover[i]] { put(f.bitPattern) } }
        for f in m.faces { put(f.x); put(f.y); put(f.z); put(f.w) }
        d.append(contentsOf: m.flipped.map { $0 ? 1 : 0 }); d.append(image); return d
    }
    private static func head(_ d: Data) throws -> (Head, Int) {
        let b = [UInt8](d.prefix(8)); guard b.count == 8, Array(b[0..<4]) == magic else { throw HeatMapFile.Problem.notAMap }
        let n = Int(b[4]) | Int(b[5]) << 8 | Int(b[6]) << 16 | Int(b[7]) << 24; guard n > 0, d.count >= 8 + n else { throw HeatMapFile.Problem.notAMap }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .secondsSince1970
        return (try dec.decode(Head.self, from: d.subdata(in: d.startIndex + 8 ..< d.startIndex + 8 + n)), 8 + n)
    }
    static func info(from d: Data) throws -> HeatMapFile.Info { try head(d).0.info }

    init(_ d: Data) throws {
        let (h, at) = try Self.head(d), s = h.shape
        guard s.tile > 1, s.side > 0, s.corners >= 0, s.faces >= 0, s.picture >= 0, s.corners < 50_000_000, s.faces < 50_000_000, s.faces <= s.side * s.side, d.count == at + s.corners * 20 + s.faces * 17 + s.picture else { throw HeatMapFile.Problem.notAMap }
        var m = RoomMesh(tile: s.tile); m.side = s.side
        try d.withUnsafeBytes { raw in
            func u(_ o: Int) -> UInt32 { UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: o, as: UInt32.self)) }; func f(_ o: Int) -> Float { Float(bitPattern: u(o)) }
            for i in 0..<s.corners { let o = at + i * 20, p = V3(f(o), f(o + 4), f(o + 8)), t = f(o + 12), c = f(o + 16); guard p.x.isFinite, p.y.isFinite, p.z.isFinite, t.isFinite, c.isFinite else { throw HeatMapFile.Problem.notAMap }; m.positions.append(p); m.temps.append(t); m.cover.append(c) }
            let q = at + s.corners * 20, r = q + s.faces * 16
            for i in 0..<s.faces { let v = SIMD4(u(q + i * 16), u(q + i * 16 + 4), u(q + i * 16 + 8), u(q + i * 16 + 12)); guard v.max() < UInt32(s.corners) else { throw HeatMapFile.Problem.notAMap }; let flag: UInt8 = raw.load(fromByteOffset: r + i, as: UInt8.self); m.faces.append(v); m.flipped.append(flag != 0) }
        }
        info = h.info; mesh = m; image = d.subdata(in: d.endIndex - s.picture ..< d.endIndex)
    }
}
