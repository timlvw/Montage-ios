import SceneKit
import UIKit

/// Draws the map in the camera view. Each corner carries its temperature as a texture position, so changing the
/// colours or the range never rebuilds the map.
final class HeatRenderer {
    let root = SCNNode()
    private var nodes: [ChunkKey: SCNNode] = [:]
    private let material = SCNMaterial()
    private static let base: Float = -40, span: Float = 160           // temperatures the texture position can carry

    init() {
        material.lightingModel = .constant; material.isDoubleSided = true; material.blendMode = .alpha
        material.diffuse.wrapS = .clamp; material.diffuse.wrapT = .clamp; material.diffuse.minificationFilter = .linear; material.diffuse.magnificationFilter = .linear
        material.diffuse.mipFilter = .none; set(palette: .iron); set(range: TempRange(low: 18, high: 30)); set(opacity: 0.85)
    }
    func set(palette: Palette) { material.diffuse.contents = Self.image(palette.strip(), width: 256, height: 1) }
    func set(opacity: Float) { material.transparency = CGFloat(opacity) }
    func set(range r: TempRange) {
        let w = max(r.high - r.low, 0.1); var m = SCNMatrix4MakeScale(Self.span / w, 1, 1); m.m41 = (Self.base - r.low) / w
        material.diffuse.contentsTransform = m
    }
    func clear() { nodes.values.forEach { $0.removeFromParentNode() }; nodes.removeAll() }

    func apply(_ key: ChunkKey, _ m: ChunkMesh) {
        guard !m.indices.isEmpty else { nodes.removeValue(forKey: key)?.removeFromParentNode(); return }
        var xyz: [Float] = [], uv: [Float] = []; xyz.reserveCapacity(m.positions.count * 3); uv.reserveCapacity(m.positions.count * 2)
        for i in m.positions.indices { let p = m.positions[i]; xyz.append(p.x); xyz.append(p.y); xyz.append(p.z); uv.append((m.temps[i] - Self.base) / Self.span); uv.append(0.5) }
        func source(_ a: [Float], _ s: SCNGeometrySource.Semantic, _ n: Int) -> SCNGeometrySource {
            SCNGeometrySource(data: a.withUnsafeBufferPointer { Data(buffer: $0) }, semantic: s, vectorCount: m.positions.count, usesFloatComponents: true, componentsPerVector: n, bytesPerComponent: 4, dataOffset: 0, dataStride: n * 4)
        }
        let g = SCNGeometry(sources: [source(xyz, .vertex, 3), source(uv, .texcoord, 2)], elements: [SCNGeometryElement(indices: m.indices, primitiveType: .triangles)])
        g.materials = [material]
        if let n = nodes[key] { n.geometry = g } else { let n = SCNNode(geometry: g); nodes[key] = n; root.addChildNode(n) }
    }

    static func image(_ rgba: [UInt8], width: Int, height: Int) -> CGImage? {
        guard let p = CGDataProvider(data: Data(rgba) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: p, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// The live 8 x 8 picture, stretched the way the lens sees it so it lies on the camera image correctly.
    static func live(_ h: HeatImage, _ range: TempRange, _ palette: Palette, side n: Int = 88) -> CGImage? {
        let strip = palette.strip(); var px = [UInt8](repeating: 0, count: n * n * 4)
        let at = (0..<n).map { i -> Float in SensorOptics.position(atanf((Float(i) + 0.5) / Float(n) * 2 * liveHalf - liveHalf) / radPerDeg) ?? 0 }
        for r in 0..<n { for c in 0..<n {
            let i = Int(clamp(range.position(h.sample(col: at[c], row: at[r])), 0, 1) * 255) * 4, o = (r * n + c) * 4
            px[o] = strip[i]; px[o + 1] = strip[i + 1]; px[o + 2] = strip[i + 2]; px[o + 3] = 255
        } }
        return image(px, width: n, height: n)
    }
    /// Half the picture's width at one metre.
    static let liveHalf: Float = tanf(35.5 * radPerDeg)
}
