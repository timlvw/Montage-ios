import Accelerate
import CoreImage
import CoreML

/// Runs the depth model on a piece of the camera's picture. Nothing leaves the phone.
final class DepthEstimator {
    private let model: MLModel, context = CIContext(options: [.cacheIntermediates: false])
    static let width = 518, height = 392                       // what the model takes
    /// One half of the upright picture has just the model's shape.
    static let share = (3.0 / 4.0) * Double(height) / Double(width)
    static let cols = 129, rows = 98

    init?(units: MLComputeUnits = .all) {
        guard let u = Bundle.main.url(forResource: "DepthAnythingV2SmallF16", withExtension: "mlmodelc") else { return nil }
        let c = MLModelConfiguration(); c.computeUnits = units
        guard let m = try? MLModel(contentsOf: u, configuration: c) else { return nil }; model = m
    }

    /// Bigger means nearer. `top` is where the piece starts, 0...1 down the upright picture.
    func near(camera: CVPixelBuffer, top: Double) -> [Float]? { near(upright: CIImage(cvPixelBuffer: camera).oriented(.right), top: top, share: Self.share) }

    func near(upright: CIImage, top: Double, share: Double) -> [Float]? {
        // A new one every time: when one was used again and again, Core ML went on answering for an earlier picture
        var made: CVPixelBuffer?; CVPixelBufferCreate(nil, Self.width, Self.height, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferCGImageCompatibilityKey: true] as CFDictionary, &made)
        guard let input = made else { return nil }
        let e = upright.extent, piece = CGRect(x: e.minX, y: e.minY + e.height * (1 - top - share), width: e.width, height: e.height * share)
        let image = upright.cropped(to: piece).transformed(by: CGAffineTransform(translationX: -piece.minX, y: -piece.minY)).transformed(by: CGAffineTransform(scaleX: Double(Self.width) / piece.width, y: Double(Self.height) / piece.height))
        context.render(image, to: input, bounds: CGRect(x: 0, y: 0, width: Self.width, height: Self.height), colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        CVPixelBufferLockBaseAddress(input, .readOnly); CVPixelBufferUnlockBaseAddress(input, .readOnly)      // waits until the drawing is done
        guard let f = try? MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(pixelBuffer: input)]), let r = try? model.prediction(from: f), let out = r.featureValue(for: "depth")?.imageBufferValue else { return nil }
        return Self.shrink(out)
    }

    /// Averages the answer down to the size the room is built from.
    private static func shrink(_ b: CVPixelBuffer) -> [Float]? {
        CVPixelBufferLockBaseAddress(b, .readOnly); defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
        let w = CVPixelBufferGetWidth(b), h = CVPixelBufferGetHeight(b); guard let base = CVPixelBufferGetBaseAddress(b), w >= cols, h >= rows, CVPixelBufferGetPixelFormatType(b) == kCVPixelFormatType_OneComponent16Half else { return nil }
        var full = [Float](repeating: 0, count: w * h), from = vImage_Buffer(data: base, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: CVPixelBufferGetBytesPerRow(b))
        let ok = full.withUnsafeMutableBytes { p in var to = vImage_Buffer(data: p.baseAddress!, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w * 4); return vImageConvert_Planar16FtoPlanarF(&from, &to, 0) == kvImageNoError }
        guard ok else { return nil }
        var out = [Float](repeating: 0, count: cols * rows)
        for r in 0..<rows { let y0 = r * h / rows, y1 = max((r + 1) * h / rows, y0 + 1); for c in 0..<cols {
            let x0 = c * w / cols, x1 = max((c + 1) * w / cols, x0 + 1); var s: Float = 0
            for y in y0..<y1 { for x in x0..<x1 { s += full[y * w + x] } }; out[r * cols + c] = s / Float((y1 - y0) * (x1 - x0))
        } }
        return out
    }
}

/// Keeps a camera picture readable for as long as something is using it.
final class HeldPicture {
    let buffer: CVPixelBuffer
    init(_ b: CVPixelBuffer) { buffer = b; CVPixelBufferLockBaseAddress(b, .readOnly) }
    deinit { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
}

/// Colours from the camera's picture, either as the camera stores it (sideways) or from a piece of it turned upright.
struct CameraPhoto: Photo {
    private let held: HeldPicture, y: UnsafePointer<UInt8>, c: UnsafePointer<UInt8>, ys: Int, cs: Int, w: Int, h: Int
    private let upright: (top: Float, share: Float)?
    init?(_ held: HeldPicture, upright: (top: Float, share: Float)?) {
        let b = held.buffer; guard CVPixelBufferGetPlaneCount(b) == 2, let p = CVPixelBufferGetBaseAddressOfPlane(b, 0), let q = CVPixelBufferGetBaseAddressOfPlane(b, 1) else { return nil }
        self.held = held; self.upright = upright; y = UnsafePointer(p.assumingMemoryBound(to: UInt8.self)); c = UnsafePointer(q.assumingMemoryBound(to: UInt8.self))
        ys = CVPixelBufferGetBytesPerRowOfPlane(b, 0); cs = CVPixelBufferGetBytesPerRowOfPlane(b, 1); w = CVPixelBufferGetWidthOfPlane(b, 0); h = CVPixelBufferGetHeightOfPlane(b, 0)
    }
    func colour(_ x: Float, _ yy: Float) -> V3 {
        var u = x, v = yy; if let k = upright { u = k.top + yy * k.share; v = 1 - x }
        let i = min(max(Int(u * Float(w) - 0.5), 0), w - 2), j = min(max(Int(v * Float(h) - 0.5), 0), h - 2), a = y + j * ys + i, b = c + (j >> 1) * cs + (i >> 1) * 2
        let l = Float(Int(a[0]) + Int(a[1]) + Int(a[ys]) + Int(a[ys + 1])) / 4, cb = Float(b[0]) - 128, cr = Float(b[1]) - 128
        return V3(l + 1.402 * cr, l - 0.3441 * cb - 0.7141 * cr, l + 1.772 * cb).clamped(lowerBound: .zero, upperBound: V3(repeating: 255))
    }
}
