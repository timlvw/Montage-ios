// Runs the depth model on the Mac itself, outside the simulator, on the pictures the tests kept.
// swift judge.swift <model.mlmodelc> <folder>
import CoreML
import CoreVideo
import Foundation
let a = CommandLine.arguments, dir = URL(fileURLWithPath: a[2])
for (name, units) in [("cpu", MLComputeUnits.cpuOnly), ("all", .all)] {
    let c = MLModelConfiguration(); c.computeUnits = units
    guard let m = try? MLModel(contentsOf: URL(fileURLWithPath: a[1]), configuration: c) else { print("no model for", name); continue }
    for k in ["00", "01", "10", "11"] {
        guard let d = try? Data(contentsOf: dir.appendingPathComponent("fed\(k).bgra")) else { print("no picture", k); continue }
        var b: CVPixelBuffer?; CVPixelBufferCreate(nil, 518, 392, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &b); guard let b else { continue }
        CVPixelBufferLockBaseAddress(b, []); let s = CVPixelBufferGetBytesPerRow(b), p = CVPixelBufferGetBaseAddress(b)!
        d.withUnsafeBytes { q in for y in 0..<392 { memcpy(p + y * s, q.baseAddress! + y * 518 * 4, 518 * 4) } }; CVPixelBufferUnlockBaseAddress(b, [])
        let t = Date()
        do {
            let r = try m.prediction(from: MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(pixelBuffer: b)])); guard let o = r.featureValue(for: "depth")?.imageBufferValue else { print("no answer"); continue }
            CVPixelBufferLockBaseAddress(o, .readOnly); let w = CVPixelBufferGetWidth(o), h = CVPixelBufferGetHeight(o), os = CVPixelBufferGetBytesPerRow(o), op = CVPixelBufferGetBaseAddress(o)!; var raw = Data(); for y in 0..<h { raw.append(op.assumingMemoryBound(to: UInt8.self) + y * os, count: w * 2) }; CVPixelBufferUnlockBaseAddress(o, .readOnly)
            try raw.write(to: dir.appendingPathComponent("mac-\(name)-\(k).f16")); print(name, k, w, h, String(format: "%08x", CVPixelBufferGetPixelFormatType(o)), Int(Date().timeIntervalSince(t) * 1000), "ms")
        } catch { print(name, k, error) }
    }
}
