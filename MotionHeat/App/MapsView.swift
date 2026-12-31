import SwiftUI
import SceneKit
import UniformTypeIdentifiers

struct MapsView: View {
    @EnvironmentObject var model: ScanModel
    @Environment(\.dismiss) private var dismiss
    @State private var path: SavedMap?
    var body: some View {
        Group {
            if model.maps.isEmpty { ContentUnavailableView("No saved maps yet", systemImage: "square.stack", description: Text("Map an area, then tap Save.")) }
            else {
                List {
                    ForEach(model.maps) { m in
                        Button { path = m } label: {
                            HStack(spacing: 14) {
                                Thumb(url: m.picture).frame(width: 74, height: 92).clipShape(RoundedRectangle(cornerRadius: 12))
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(m.info.name).font(.headline).foregroundStyle(.white)
                                    Text(m.info.date.formatted(date: .abbreviated, time: .shortened)).font(.subheadline).foregroundStyle(.secondary)
                                    Text("\(model.settings.unit.area(m.info.area)), average \(model.settings.unit.text(m.info.average))").font(.subheadline).foregroundStyle(.secondary)
                                }
                                Spacer(); Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                            }
                        }.buttonStyle(.plain)
                    }.onDelete { i in i.map { model.maps[$0] }.forEach(model.delete) }
                }
            }
        }
        .navigationTitle("Saved maps").toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
        .navigationDestination(item: $path) { ReviewView(map: $0) }
        .onAppear { if model.isDemo, ProcessInfo.processInfo.arguments.contains("review") { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { path = model.maps.first } } }
    }
}
extension SavedMap: Hashable { func hash(into h: inout Hasher) { h.combine(url) } }

struct Thumb: View { let url: URL; var body: some View { if let i = UIImage(contentsOfFile: url.path) { Image(uiImage: i).resizable().scaledToFill() } else { Color.gray.opacity(0.3) } } }

/// A saved map in 3D, with ways to look at it and send it.
struct ReviewView: View {
    let map: SavedMap
    @EnvironmentObject var model: ScanModel
    @StateObject private var stage = ReviewStage()
    var body: some View {
        ZStack(alignment: .bottom) {
            SceneHost(view: stage.view).ignoresSafeArea(edges: .bottom)
            if let f = stage.failure { ContentUnavailableView("Can't open this map", systemImage: "exclamationmark.triangle", description: Text(f)).background(Color.panel) }
            VStack(spacing: 12) {
                HStack(spacing: 10) {
                    Text(model.settings.unit.text(map.info.range.low, decimals: 0)); LinearGradient(gradient: model.settings.palette.gradient, startPoint: .leading, endPoint: .trailing).frame(height: 14).clipShape(Capsule()); Text(model.settings.unit.text(map.info.range.high, decimals: 0))
                }.font(.footnote.weight(.bold).monospacedDigit())
                HStack(spacing: 10) {
                    Pick(title: "3D view", icon: "cube", on: !stage.fromAbove) { stage.look(above: false) }
                    Pick(title: "From above", icon: "arrow.down.to.line", on: stage.fromAbove) { stage.look(above: true) }
                }
            }.padding(16).background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 22)).padding(14)
        }
        .background(Color.black).navigationTitle(map.info.name).navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { Menu {
            ShareLink("Picture", item: Export(map: map, kind: .picture, unit: model.settings.unit, palette: model.settings.palette, shot: stage.picture), preview: SharePreview(map.info.name))
            ShareLink("3D model (PLY)", item: Export(map: map, kind: .model, unit: model.settings.unit, palette: model.settings.palette, shot: { nil }), preview: SharePreview("\(map.info.name).ply"))
            ShareLink("Temperatures (CSV)", item: Export(map: map, kind: .table, unit: model.settings.unit, palette: model.settings.palette, shot: { nil }), preview: SharePreview("\(map.info.name).csv"))
        } label: { Image(systemName: "square.and.arrow.up") }.accessibilityLabel("Share") } }
        .task { await stage.load(map, palette: model.settings.palette, unit: model.settings.unit) }
    }
}
struct Pick: View {
    var title: String, icon: String, on: Bool, action: () -> Void
    var body: some View { Button(action: action) { Label(title, systemImage: icon).font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 46).foregroundStyle(on ? .black : .white).background(on ? Color.heat : .white.opacity(0.14), in: RoundedRectangle(cornerRadius: 14)) }.accessibilityAddTraits(on ? .isSelected : []) }
}

@MainActor final class ReviewStage: ObservableObject {
    let view = SCNView(frame: .zero)
    @Published var fromAbove = false
    @Published var failure: String?
    private let renderer = HeatRenderer(), cam = SCNNode()
    private var centre = V3.zero, radius: Float = 2, outward = V3(0, 0, 1)

    func load(_ m: SavedMap, palette: Palette, unit: TempUnit) async {
        guard view.scene == nil else { return }
        let url = m.url
        let built = await Task.detached(priority: .userInitiated) { () -> ([(ChunkKey, ChunkMesh)], V3, V3, V3, [TempLabel])? in
            guard let d = try? Data(contentsOf: url), let f = try? HeatMapFile(d), !f.cells.isEmpty else { return nil }
            let field = HeatField(size: f.info.cellSize, cells: f.cells); var lo = f.cells[0].position, hi = lo, n = V3.zero
            for c in f.cells { lo = V3(min(lo.x, c.position.x), min(lo.y, c.position.y), min(lo.z, c.position.z)); hi = V3(max(hi.x, c.position.x), max(hi.y, c.position.y), max(hi.z, c.position.z)); n += V3(c.normal.x, 0, c.normal.z) }
            return (field.allChunks.map { ($0, field.mesh($0)) }, lo, hi, length(n) > 1 ? normalize(n) : V3(0, 0, 1), f.info.labels)
        }.value
        guard let (meshes, lo, hi, n, labels) = built else { failure = "The file is damaged or empty."; return }
        let scene = SCNScene(); scene.background.contents = UIColor(red: 0.04, green: 0.05, blue: 0.06, alpha: 1); view.scene = scene
        renderer.set(palette: palette); renderer.set(range: m.info.range); renderer.set(opacity: 1); scene.rootNode.addChildNode(renderer.root)
        meshes.forEach { renderer.apply($0.0, $0.1) }
        for l in labels { scene.rootNode.addChildNode(Self.flag(l, unit.text(l.temp))) }
        centre = (lo + hi) / 2; radius = max(length(hi - lo) / 2, 0.3); outward = n
        let c = SCNCamera(); c.fieldOfView = 58; c.projectionDirection = .horizontal; c.zNear = 0.01; c.zFar = 200; cam.camera = c; scene.rootNode.addChildNode(cam)
        view.pointOfView = cam; view.allowsCameraControl = true; view.antialiasingMode = .multisampling4X; look(above: false, animated: false)
    }
    func look(above: Bool, animated: Bool = true) {
        fromAbove = above; view.pointOfView = cam
        // Stand on the side the surfaces face, so walls are seen from inside the room
        let eye = above ? centre + V3(0, radius * 2.2, 0.001) : centre + normalize(outward + V3(0, 0.42, 0)) * (radius * 2.2)
        let p = Pose.looking(from: eye, at: centre, up: above ? -outward : V3(0, 1, 0))
        SCNTransaction.begin(); SCNTransaction.animationDuration = animated ? 0.6 : 0; cam.simdTransform = p.matrix; SCNTransaction.commit()
        view.defaultCameraController.target = SCNVector3(centre.x, centre.y, centre.z)
    }
    nonisolated func picture() -> UIImage? { DispatchQueue.main.sync { MainActor.assumeIsolated { view.snapshot() } } }

    private static func flag(_ l: TempLabel, _ s: String) -> SCNNode {
        let font = UIFont.systemFont(ofSize: 44, weight: .bold), size = (s as NSString).size(withAttributes: [.font: font]), box = CGSize(width: size.width + 40, height: 66)
        let img = UIGraphicsImageRenderer(size: box).image { _ in UIColor.black.withAlphaComponent(0.85).setFill(); UIBezierPath(roundedRect: CGRect(origin: .zero, size: box), cornerRadius: 33).fill(); (s as NSString).draw(at: CGPoint(x: 20, y: (66 - size.height) / 2), withAttributes: [.font: font, .foregroundColor: UIColor.white]) }
        let p = SCNPlane(width: 0.26 * box.width / 150, height: 0.26 * 66 / 150); p.firstMaterial?.diffuse.contents = img; p.firstMaterial?.lightingModel = .constant; p.firstMaterial?.readsFromDepthBuffer = false; p.firstMaterial?.isDoubleSided = true
        let n = SCNNode(geometry: p); n.position = SCNVector3(l.x, l.y + 0.1, l.z); n.constraints = [SCNBillboardConstraint()]; n.renderingOrder = 10; return n
    }
}

/// Makes the shared file only when it's actually sent.
struct Export: Transferable {
    enum Kind { case picture, model, table }
    let map: SavedMap, kind: Kind, unit: TempUnit, palette: Palette, shot: @Sendable () -> UIImage?
    enum Problem: Error { case noPicture }
    func file() throws -> URL {
        let safe = map.info.name.components(separatedBy: CharacterSet(charactersIn: "/\\:?*\"<>|")).joined(separator: " ")
        let u = FileManager.default.temporaryDirectory.appendingPathComponent(safe.isEmpty ? "Heat map" : safe).appendingPathExtension(kind == .picture ? "png" : kind == .model ? "ply" : "csv")
        switch kind {
        case .picture: guard let d = shot()?.pngData() else { throw Problem.noPicture }; try d.write(to: u)
        case .model: try HeatMapFile(Data(contentsOf: map.url)).ply(palette: palette).write(to: u)
        case .table: try Data(HeatMapFile(Data(contentsOf: map.url)).csv(unit: unit).utf8).write(to: u)
        }
        return u
    }
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .png) { SentTransferredFile(try $0.file()) }.exportingCondition { $0.kind == .picture }
        FileRepresentation(exportedContentType: .commaSeparatedText) { SentTransferredFile(try $0.file()) }.exportingCondition { $0.kind == .table }
        FileRepresentation(exportedContentType: .data) { SentTransferredFile(try $0.file()) }.exportingCondition { $0.kind == .model }
    }
}

struct SettingsView: View {
    @EnvironmentObject var model: ScanModel
    @Environment(\.dismiss) private var dismiss
    var align: () -> Void
    var body: some View {
        Form {
            Section("Look") {
                Picker("Colors", selection: $model.settings.palette) { ForEach(Palette.allCases) { Text($0.rawValue).tag($0) } }
                LinearGradient(gradient: model.settings.palette.gradient, startPoint: .leading, endPoint: .trailing).frame(height: 18).clipShape(Capsule())
                Picker("Temperature", selection: $model.settings.unit) { ForEach(TempUnit.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
                VStack(alignment: .leading) { Text("Heat strength over the camera"); Slider(value: $model.settings.opacity, in: 0.35...1).accessibilityLabel("Heat strength over the camera") }
                Toggle("Mark the hottest and coldest spots", isOn: $model.settings.showExtremes)
            }
            Section { Picker("Detail", selection: $model.settings.cellSize) { Text("Fine, small areas").tag(Float(0.025)); Text("Normal, rooms").tag(Float(0.04)); Text("Coarse, whole floors").tag(Float(0.08)) }.disabled(model.hasMap) } footer: { Text(model.hasMap ? "Clear the current map to change this." : "The sensor has 64 pixels, so sharpness comes from sweeping slowly and getting close.") }
            Section("Sensor position") {
                Button("Line up the heat again", action: align).disabled(!model.ready)
                Stepper("Left of the camera: \(cm(-model.settings.mounting.right)) cm", value: $model.settings.mounting.right, in: -0.25...0.25, step: -0.005)
                Stepper("Below the camera: \(cm(-model.settings.mounting.up)) cm", value: $model.settings.mounting.up, in: -0.25...0.25, step: -0.005)
            }
            Section { LabeledContent("Depth scanner", value: model.source.hasDepthScanner ? "Yes, best results" : "No, uses the camera") } footer: { Text("Readings are good to about 4.5 °F (2.5 °C). Small hot spots read too cool, and shiny metal and glass read wrong. Don't use it to judge wiring, a fever or whether something is safe to touch.") }
        }.navigationTitle("Settings").toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
    }
    private func cm(_ m: Float) -> String { String(format: "%.1f", Double(m * 100)) }
}
