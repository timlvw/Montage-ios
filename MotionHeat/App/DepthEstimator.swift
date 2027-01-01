import Accelerate
import CoreML

/// Runs the depth model on a piece of the camera's picture. Nothing leaves the phone.
final class DepthEstimator {
    private let model: MLModel
    static let width = 518, height = 392                       // what the model takes
    /// One half of the upright picture has just the model's shape.
    static let share = (3.0 / 4.0) * Double(height) / Double(width)
    static let cols = 129, rows = 98

    init?(units: MLComputeUnits = .all, from file: URL? = Bundle.main.url(forResource: "DepthAnythingV2SmallF16", withExtension: "mlmodelc")) {
        guard let u = file else { return nil }
        let c = MLModelConfiguration(); c.computeUnits = units
        guard let m = try? MLModel(contentsOf: u, configuration: c) else { return nil }; model = m
    }

    /// Bigger means nearer. `top` is where the piece starts, 0...1 down the upright picture.
    func near(camera: CVPixelBuffer, top: Double) -> [Float]? {
        guard let input = Self.piece(of: camera, top: top), let f = try? MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(pixelBuffer: input)]), let r = try? model.prediction(from: f), let out = r.featureValue(for: "depth")?.imageBufferValue else { return nil }
        return Self.shrink(out)
    }

    /// Cuts one half out of the camera's picture, turns it upright and shrinks it to what the model takes.
    /// The camera's picture lies on its side: its columns run down the phone, and its rows from right to left.
    static func piece(of b: CVPixelBuffer, top: Double) -> CVPixelBuffer? {
        guard CVPixelBufferGetPlaneCount(b) == 2 else { return nil }
        CVPixelBufferLockBaseAddress(b, .readOnly); defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
        var made: CVPixelBuffer?; CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &made)
        guard let out = made, let yp = CVPixelBufferGetBaseAddressOfPlane(b, 0), let cp = CVPixelBufferGetBaseAddressOfPlane(b, 1) else { return nil }
        CVPixelBufferLockBaseAddress(out, []); defer { CVPixelBufferUnlockBaseAddress(out, []) }; guard let op = CVPixelBufferGetBaseAddress(out) else { return nil }
        let y = yp.assumingMemoryBound(to: UInt8.self), c = cp.assumingMemoryBound(to: UInt8.self), o = op.assumingMemoryBound(to: UInt8.self)
        let ys = CVPixelBufferGetBytesPerRowOfPlane(b, 0), cs = CVPixelBufferGetBytesPerRowOfPlane(b, 1), os = CVPixelBufferGetBytesPerRow(out), w = CVPixelBufferGetWidthOfPlane(b, 0), h = CVPixelBufferGetHeightOfPlane(b, 0)
        // Each new pixel averages the few it covers
        let n: Int = max(1, Int((Double(h) / Double(width)).rounded())), half = Double(n) / 2, part = Int32(n * n)
        func spot(_ at: Double, _ size: Int) -> Int { let i = Int(at * Double(size) - half); return min(max(i, 0), size - n) }
        var across = [Int](repeating: 0, count: width)
        for x in 0..<width { let u: Double = (Double(x) + 0.5) / Double(width); across[x] = spot(1 - u, h) }
        func byte(_ v: Int32) -> UInt8 { UInt8(min(max(v >> 10, 0), 255)) }
        for r in 0..<height {
            let down: Double = (Double(r) + 0.5) / Double(height), i = spot(top + down * share, w), line = o + r * os, ci = ((i + n / 2) >> 1) * 2
            for x in 0..<width {
                let j = across[x]; var l: Int32 = 0
                for q in 0..<n { let p = y + (j + q) * ys + i; for k in 0..<n { l += Int32(p[k]) } }
                let uv = c + ((j + n / 2) >> 1) * cs + ci, cb: Int32 = Int32(uv[0]) - 128, cr: Int32 = Int32(uv[1]) - 128, lum: Int32 = l * 1024 / part, d = line + x * 4
                let blue: Int32 = lum + 1815 * cb, red: Int32 = lum + 1436 * cr; var green: Int32 = lum - 352 * cb; green -= 731 * cr
                d[0] = byte(blue); d[1] = byte(green); d[2] = byte(red); d[3] = 255
            }
        }
        return out
    }

    /// Averages the answer down to the size the room is built from.
    static func shrink(_ b: CVPixelBuffer) -> [Float]? {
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
