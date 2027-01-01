import SceneKit
import UIKit
import UniformTypeIdentifiers

/// A finished room with its picture, whether just built or opened from a file.
final class FinishedRoom: Identifiable, @unchecked Sendable {
    let id = UUID(), mesh: RoomMesh, info: HeatMapFile.Info, image: CGImage
    private let lock = NSLock(); private var png: Data?
    init?(mesh: RoomMesh, info: HeatMapFile.Info) {
        guard !mesh.faces.isEmpty, let i = HeatRenderer.image(mesh.picture, width: mesh.wide, height: mesh.wide) else { return nil }
        self.mesh = mesh; self.info = info; image = i
    }
    init(_ d: Data) throws {
        let f = try RoomFile(d); guard let i = UIImage(data: f.image)?.cgImage, i.width == f.mesh.wide, i.height == f.mesh.wide else { throw HeatMapFile.Problem.notAMap }
        var px = [UInt8](repeating: 255, count: i.width * i.height * 4)
        let ok = px.withUnsafeMutableBytes { (p: UnsafeMutableRawBufferPointer) -> Bool in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB), let c = CGContext(data: p.baseAddress, width: i.width, height: i.height, bitsPerComponent: 8, bytesPerRow: i.width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            c.interpolationQuality = .none; c.draw(i, in: CGRect(x: 0, y: 0, width: i.width, height: i.height)); return true
        }
        guard ok else { throw HeatMapFile.Problem.notAMap }
        var m = f.mesh; m.picture = px; mesh = m; info = f.info; image = i; png = f.image
    }
    enum Problem: Error { case noPicture }
    func encoded(name: String) throws -> Data {
        lock.lock(); defer { lock.unlock() }
        if png == nil { png = UIImage(cgImage: image).pngData() }; guard let png else { throw Problem.noPicture }
        var i = info; i.name = name; return try RoomFile.encode(info: i, mesh: mesh, image: png)
    }
    func baked(heat: Float, palette: Palette) throws -> CGImage {
        guard let i = HeatRenderer.image(mesh.baked(heat: heat, palette: palette, range: info.range), width: mesh.wide, height: mesh.wide) else { throw Problem.noPicture }; return i
    }
    /// For PCs: Windows' 3D Viewer, Blender, a web page.
    func glb(heat: Float, palette: Palette) throws -> Data {
        guard let p = UIImage(cgImage: try baked(heat: heat, palette: palette)).pngData() else { throw Problem.noPicture }; return try mesh.glb(image: p, type: "image/png")
    }
    /// For iPhones and Macs, which open it by themselves.
    func writeUSDZ(to u: URL, heat: Float, palette: Palette) throws {
        let g = RoomRenderer.geometry(mesh), m = SCNMaterial(); m.lightingModel = .physicallyBased; m.diffuse.contents = UIImage(cgImage: try baked(heat: heat, palette: palette)); m.roughness.contents = 1.0; m.metalness.contents = 0.0; m.isDoubleSided = true; g.materials = [m]
        let s = SCNScene(); s.rootNode.addChildNode(SCNNode(geometry: g)); try? FileManager.default.removeItem(at: u)
        guard s.write(to: u, options: nil, delegate: nil, progressHandler: nil), FileManager.default.fileExists(atPath: u.path) else { throw Problem.noPicture }
    }
}

/// Draws a finished room with the photo on it and the heat laid over, in any mix.
final class RoomRenderer {
    let node: SCNNode
    private let material = SCNMaterial()
    private static let base: Float = -40, span: Float = 160

    init(_ room: FinishedRoom) {
        node = SCNNode(geometry: Self.geometry(room.mesh))
        material.lightingModel = .constant; material.isDoubleSided = false; material.cullMode = .back          // walls nearest you drop away, so you can see in
        for p in [material.diffuse, material.emission] { p.wrapS = .clamp; p.wrapT = .clamp; p.minificationFilter = .linear; p.magnificationFilter = .linear; p.mipFilter = .none }
        material.diffuse.contents = room.image; material.emission.mappingChannel = 1
        // Same recipe as RoomMesh.blend, in the light units the graphics chip works in
        material.shaderModifiers = [.surface: """
        #pragma arguments
        float heatAmount;
        #pragma body
        float3 roomPhoto = _surface.diffuse.rgb;
        float3 roomHeat = _surface.emission.rgb;
        float roomAmount = heatAmount * clamp(_surface.emissionTexcoord.y, 0.0, 1.0);
        float roomLight = clamp(0.4 + sqrt(max(dot(roomPhoto, float3(0.3, 0.59, 0.11)), 0.0)), 0.4, 1.25);
        float roomPlain = clamp((heatAmount - 0.75) * 4.0, 0.0, 1.0);
        _surface.diffuse = float4(mix(roomPhoto, roomHeat * mix(roomLight * roomLight, 1.0, roomPlain), roomAmount), 1.0);
        _surface.emission = float4(0.0, 0.0, 0.0, 1.0);
        """]
        node.geometry?.materials = [material]; set(range: room.info.range); set(palette: .iron); set(heat: 0.6)
    }
    func set(palette: Palette) { material.emission.contents = HeatRenderer.image(palette.strip(), width: 256, height: 1) }
    func set(heat: Float) { material.setValue(NSNumber(value: heat), forKey: "heatAmount") }
    func set(range r: TempRange) { let w = max(r.high - r.low, 0.1); var m = SCNMatrix4MakeScale(Self.span / w, 1, 1); m.m41 = (Self.base - r.low) / w; material.emission.contentsTransform = m }

    /// Corners are repeated for every face, since each has its own piece of the picture. The second set of positions carries temperature and how well it's known.
    static func geometry(_ m: RoomMesh) -> SCNGeometry {
        var xyz: [Float] = [], uv: [Float] = [], heat: [Float] = [], idx: [UInt32] = []; let n = m.faces.count
        xyz.reserveCapacity(n * 12); uv.reserveCapacity(n * 8); heat.reserveCapacity(n * 8); idx.reserveCapacity(n * 6)
        for (i, f) in m.faces.enumerated() {
            let c = m.corners(i)
            for (k, v) in [f.x, f.y, f.z, f.w].enumerated() {
                let p = m.positions[Int(v)]; xyz.append(p.x); xyz.append(p.y); xyz.append(p.z); uv.append(c[k].x); uv.append(c[k].y)
                heat.append((m.temps[Int(v)] - base) / span); heat.append(RoomMesh.shown(m.cover[Int(v)]))
            }
            for o in m.order(i) { idx.append(UInt32(i) * 4 + o) }
        }
        func source(_ a: [Float], _ s: SCNGeometrySource.Semantic, _ k: Int) -> SCNGeometrySource { SCNGeometrySource(data: a.withUnsafeBufferPointer { Data(buffer: $0) }, semantic: s, vectorCount: n * 4, usesFloatComponents: true, componentsPerVector: k, bytesPerComponent: 4, dataOffset: 0, dataStride: k * 4) }
        return SCNGeometry(sources: [source(xyz, .vertex, 3), source(uv, .texcoord, 2), source(heat, .texcoord, 2)], elements: [SCNGeometryElement(indices: idx, primitiveType: .triangles)])
    }
}
