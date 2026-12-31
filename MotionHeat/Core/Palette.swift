import Foundation

/// The same four colour sets as the board's screen.
enum Palette: String, CaseIterable, Codable, Identifiable {
    case iron = "Iron", aurora = "Aurora", iceFire = "Ice and fire", white = "White hot"
    var id: String { rawValue }
    private var stops: [(Float, SIMD3<Float>)] {
        switch self {
        case .iron: return [(0, [4, 2, 22]), (40, [42, 6, 108]), (92, [146, 12, 142]), (140, [222, 58, 72]), (186, [252, 140, 16]), (226, [255, 214, 60]), (255, [255, 252, 224])]
        case .aurora: return [(0, [3, 8, 30]), (56, [10, 48, 128]), (112, [0, 142, 168]), (160, [62, 212, 128]), (206, [216, 236, 84]), (255, [255, 250, 226])]
        case .iceFire: return [(0, [0, 24, 78]), (70, [0, 108, 196]), (128, [168, 224, 246]), (150, [250, 232, 206]), (200, [250, 140, 48]), (255, [196, 24, 20])]
        case .white: return [(0, [6, 7, 9]), (128, [112, 116, 122]), (255, [255, 255, 255])]
        }
    }
    /// 0 = coldest, 1 = hottest. Red, green, blue from 0 to 255.
    func rgb(_ v: Float) -> SIMD3<UInt8> {
        let x = clamp(v, 0, 1) * 255, s = stops
        for i in 1..<s.count where x <= s[i].0 {
            let c = s[i - 1].1 + (s[i].1 - s[i - 1].1) * ((x - s[i - 1].0) / (s[i].0 - s[i - 1].0))
            return SIMD3<UInt8>(UInt8(c.x), UInt8(c.y), UInt8(c.z))
        }
        let l = s[s.count - 1].1; return SIMD3<UInt8>(UInt8(l.x), UInt8(l.y), UInt8(l.z))
    }
    /// A strip of RGBA pixels from cold to hot.
    func strip(_ n: Int = 256) -> [UInt8] { (0..<n).flatMap { i -> [UInt8] in let c = rgb(Float(i) / Float(n - 1)); return [c.x, c.y, c.z, 255] } }
}

struct TempRange: Codable, Equatable {
    var low: Float, high: Float
    func position(_ t: Float) -> Float { (t - low) / max(high - low, 0.1) }
    /// At least 4 C wide, so sensor noise never looks like heat.
    static func fitting(low: Float, high: Float) -> TempRange {
        let mid = (low + high) / 2, half = max((high - low) / 2, 2); return TempRange(low: mid - half, high: mid + half)
    }
    func eased(toward r: TempRange, _ k: Float) -> TempRange { TempRange(low: low + (r.low - low) * k, high: high + (r.high - high) * k) }
}

enum TempUnit: String, Codable, CaseIterable {
    case fahrenheit = "°F", celsius = "°C"
    func value(_ c: Float) -> Float { self == .celsius ? c : c * 1.8 + 32 }
    func text(_ c: Float, decimals: Int = 1) -> String { String(format: "%.\(decimals)f°", Double(value(c))) }
}
