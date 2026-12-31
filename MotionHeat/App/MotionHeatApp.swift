import SwiftUI

@main struct MotionHeatApp: App {
    @StateObject private var model = ScanModel(demo: ProcessInfo.processInfo.arguments.contains("-demo"))
    var body: some Scene { WindowGroup { ScanView().environmentObject(model).preferredColorScheme(.dark).tint(.heat) } }
}

extension Color {
    static let heat = Color(red: 1, green: 0.55, blue: 0.1)
    static let panel = Color(red: 0.07, green: 0.08, blue: 0.1)
}
extension Palette { var gradient: Gradient { Gradient(colors: (0...12).map { let c = rgb(Float($0) / 12); return Color(red: Double(c.x) / 255, green: Double(c.y) / 255, blue: Double(c.z) / 255) }) } }
extension TempUnit { func area(_ m2: Float) -> String { self == .fahrenheit ? "\(Int((m2 * 10.7639).rounded())) sq ft" : String(format: "%.1f m²", Double(m2)) } }
