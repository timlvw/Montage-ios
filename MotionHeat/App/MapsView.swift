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
        .navigationDestination(item: $path) { ReviewView(subject: .saved($0)) }
        .onAppear { if model.isDemo, ProcessInfo.processInfo.arguments.contains("review") { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { path = model.maps.first } } }
    }
}
extension SavedMap: Hashable { func hash(into h: inout Hasher) { h.combine(url) } }

struct Thumb: View { let url: URL; var body: some View { if let i = UIImage(contentsOfFile: url.path) { Image(uiImage: i).resizable().scaledToFill() } else { Color.gray.opacity(0.3) } } }

/// A room in 3D, just built or saved, with ways to look at it and send it.
struct ReviewView: View {
    enum Subject { case saved(SavedMap), built(FinishedRoom) }
    let subject: Subject
    @EnvironmentObject var model: ScanModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var stage = ReviewStage()
    @State private var heat: Float = Self.firstMix
    @State private var naming = false
    @State private var name = ""
    @State private var saved = false
    private static var firstMix: Float { let a = ProcessInfo.processInfo.arguments; return a.contains("photo") ? 0 : a.contains("heat") ? 1 : 0.6 }
    private var info: HeatMapFile.Info { switch subject { case .saved(let m): return m.info; case .built(let f): return f.info } }
    private var title: String { if case .built = subject { return "Your room" }; return info.name }
    var body: some View {
        ZStack(alignment: .bottom) {
            SceneHost(view: stage.view).ignoresSafeArea(edges: .bottom)
            if let f = stage.failure { ContentUnavailableView("Can't open this map", systemImage: "exclamationmark.triangle", description: Text(f)).background(Color.panel) }
            VStack(spacing: 14) {
                if stage.room != nil {
                    VStack(spacing: 4) {
                        Slider(value: $heat, in: 0...1).accessibilityLabel("Mix of camera picture and heat")
                        HStack { Label("Camera", systemImage: "camera.fill"); Spacer(); Label("Heat", systemImage: "flame.fill") }.font(.footnote.weight(.semibold)).foregroundStyle(.white.opacity(0.85))
                    }
                }
                HStack(spacing: 10) {
                    Text(model.settings.unit.text(info.range.low, decimals: 0)); LinearGradient(gradient: model.settings.palette.gradient, startPoint: .leading, endPoint: .trailing).frame(height: 14).clipShape(Capsule()); Text(model.settings.unit.text(info.range.high, decimals: 0))
                }.font(.footnote.weight(.bold).monospacedDigit())
                HStack(spacing: 10) {
                    Pick(title: "3D view", icon: "cube", on: !stage.fromAbove) { stage.look(above: false) }
                    Pick(title: "From above", icon: "arrow.down.to.line", on: stage.fromAbove) { stage.look(above: true) }
                }
            }.padding(16).background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 22)).padding(14)
        }
        .background(Color.black).navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if case .built(let f) = subject {
                ToolbarItem(placement: .topBarLeading) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) { Button(saved ? "Saved" : "Save") { name = ""; naming = true }.disabled(saved).accessibilityHint("Keeps \(f.info.name) in Saved maps") }
            }
            ToolbarItem(placement: .topBarTrailing) { shareMenu }
        }
        .alert("Name this map", isPresented: $naming) {
            TextField("Living room", text: $name)
            Button("Save") { if case .built(let f) = subject { let n = name.trimmingCharacters(in: .whitespaces); model.save(f, name: n.isEmpty ? "Heat map" : n, picture: stage.view.snapshot()); saved = true } }
            Button("Cancel", role: .cancel) {}
        }
        .onChange(of: heat) { _, h in stage.mix(h) }
        .task { await stage.load(subject, palette: model.settings.palette, unit: model.settings.unit); stage.mix(heat); if ProcessInfo.processInfo.arguments.contains("above") { stage.look(above: true, animated: false) } }
    }
    private func item(_ k: Export.Kind) -> Export {
        var url: URL?; if case .saved(let m) = subject { url = m.url }
        return Export(name: title, url: url, room: stage.room, kind: k, unit: model.settings.unit, palette: model.settings.palette, heat: heat, shot: { [stage] in stage.picture() })
    }
    private var shareMenu: some View {
        Menu {
            ShareLink("Picture", item: item(.picture), preview: SharePreview(title))
            if stage.room != nil {
                ShareLink("3D model for a PC (GLB)", item: item(.glb), preview: SharePreview("\(title).glb"))
                ShareLink("3D model for iPhone or Mac (USDZ)", item: item(.usdz), preview: SharePreview("\(title).usdz"))
            } else { ShareLink("3D model (PLY)", item: item(.ply), preview: SharePreview("\(title).ply")) }
            ShareLink("Temperatures (CSV)", item: item(.table), preview: SharePreview("\(title).csv"))
        } label: { Image(systemName: "square.and.arrow.up") }.accessibilityLabel("Share")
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
    @Published private(set) var room: FinishedRoom?
    private let renderer = HeatRenderer(), cam = SCNNode()
    private var drawn: RoomRenderer?, centre = V3.zero, radius: Float = 2, outward = V3(0, 0, 1), lift: Float = 0.42

    func mix(_ heat: Float) { drawn?.set(heat: heat) }

    func load(_ subject: ReviewView.Subject, palette: Palette, unit: TempUnit) async {
        guard view.scene == nil else { return }
        switch subject {
        case .built(let f): show(f, palette, unit)
        case .saved(let m):
            let url = m.url
            if let f = await Task.detached(priority: .userInitiated, operation: { (try? Data(contentsOf: url)).flatMap { try? FinishedRoom($0) } }).value { show(f, palette, unit); return }
            await loadOld(m, palette: palette, unit: unit)
        }
    }

    private func show(_ f: FinishedRoom, _ palette: Palette, _ unit: TempUnit) {
        let d = RoomRenderer(f); d.set(palette: palette); drawn = d; room = f
        // Aim at the bulk of the room, not at a stray far corner
        func mid(_ k: KeyPath<V3, Float>, _ q: Float) -> Float { let v = f.mesh.positions.map { $0[keyPath: k] }.sorted(); return v[Int(Float(v.count - 1) * q)] }
        let lo = V3(mid(\.x, 0.01), mid(\.y, 0.01), mid(\.z, 0.01)), hi = V3(mid(\.x, 0.99), mid(\.y, 0.99), mid(\.z, 0.99))
        var n = V3.zero; for i in stride(from: 0, to: f.mesh.faces.count, by: 3) { let k = f.mesh.normal(i); n += V3(k.x, 0, k.z) }
        let strong = length(n) / Float(max(f.mesh.faces.count / 3, 1)); lift = 0.42 + 0.5 * (1 - min(strong * 3, 1))      // a room seen all the way round is best looked down into
        stage(d.node, f.info.labels, unit, lo, hi, strong > 0.02 ? normalize(n) : V3(0, 0, 1))
    }
    private func stage(_ node: SCNNode, _ labels: [TempLabel], _ unit: TempUnit, _ lo: V3, _ hi: V3, _ facing: V3) {
        let scene = SCNScene(); scene.background.contents = UIColor(red: 0.04, green: 0.05, blue: 0.06, alpha: 1); view.scene = scene; scene.rootNode.addChildNode(node)
        for l in labels { scene.rootNode.addChildNode(Self.flag(l, unit.text(l.temp))) }
        centre = (lo + hi) / 2; radius = max(length(hi - lo) / 2, 0.3); outward = facing
        let c = SCNCamera(); c.fieldOfView = 58; c.projectionDirection = .horizontal; c.zNear = 0.02; c.zFar = 200; cam.camera = c; scene.rootNode.addChildNode(cam)
        view.pointOfView = cam; view.allowsCameraControl = true; view.antialiasingMode = .multisampling4X; look(above: false, animated: false)
    }

    /// Maps saved before the app kept the room itself.
    private func loadOld(_ m: SavedMap, palette: Palette, unit: TempUnit) async {
        let url = m.url
        let built = await Task.detached(priority: .userInitiated) { () -> ([(ChunkKey, ChunkMesh)], V3, V3, V3, [TempLabel])? in
            guard let d = try? Data(contentsOf: url), let f = try? HeatMapFile(d), !f.cells.isEmpty else { return nil }
            let field = HeatField(size: f.info.cellSize, cells: f.cells); var lo = f.cells[0].position, hi = lo, n = V3.zero
            for c in f.cells { lo = V3(min(lo.x, c.position.x), min(lo.y, c.position.y), min(lo.z, c.position.z)); hi = V3(max(hi.x, c.position.x), max(hi.y, c.position.y), max(hi.z, c.position.z)); n += V3(c.normal.x, 0, c.normal.z) }
            return (field.allChunks.map { ($0, field.mesh($0)) }, lo, hi, length(n) > 1 ? normalize(n) : V3(0, 0, 1), f.info.labels)
        }.value
        guard let (meshes, lo, hi, n, labels) = built else { failure = "The file is damaged or empty."; return }
        renderer.set(palette: palette); renderer.set(range: m.info.range); renderer.set(opacity: 1); meshes.forEach { renderer.apply($0.0, $0.1) }
        stage(renderer.root, labels, unit, lo, hi, n)
    }
    func look(above: Bool, animated: Bool = true) {
        fromAbove = above; view.pointOfView = cam
        // Stand on the side the surfaces face, so walls are seen from inside the room
        let eye = above ? centre + V3(0, radius * 2.2, 0.001) : centre + normalize(outward + V3(0, lift, 0)) * (radius * 2.0)
        let p = Pose.looking(from: eye, at: centre, up: above ? -outward : V3(0, 1, 0))
        SCNTransaction.begin(); SCNTransaction.animationDuration = animated ? 0.6 : 0; cam.simdTransform = p.matrix; SCNTransaction.commit()
        view.defaultCameraController.target = SCNVector3(centre.x, centre.y, centre.z)
    }
    nonisolated func picture() -> UIImage? {
        let take: @Sendable () -> UIImage? = { MainActor.assumeIsolated { self.view.snapshot() } }; return Thread.isMainThread ? take() : DispatchQueue.main.sync(execute: take)
    }

    private static func flag(_ l: TempLabel, _ s: String) -> SCNNode {
        let font = UIFont.systemFont(ofSize: 44, weight: .bold), size = (s as NSString).size(withAttributes: [.font: font]), box = CGSize(width: size.width + 40, height: 66)
        let img = UIGraphicsImageRenderer(size: box).image { _ in UIColor.black.withAlphaComponent(0.85).setFill(); UIBezierPath(roundedRect: CGRect(origin: .zero, size: box), cornerRadius: 33).fill(); (s as NSString).draw(at: CGPoint(x: 20, y: (66 - size.height) / 2), withAttributes: [.font: font, .foregroundColor: UIColor.white]) }
        let p = SCNPlane(width: 0.26 * box.width / 150, height: 0.26 * 66 / 150); p.firstMaterial?.diffuse.contents = img; p.firstMaterial?.lightingModel = .constant; p.firstMaterial?.readsFromDepthBuffer = false; p.firstMaterial?.isDoubleSided = true
        let n = SCNNode(geometry: p); n.position = SCNVector3(l.x, l.y + 0.1, l.z); n.constraints = [SCNBillboardConstraint()]; n.renderingOrder = 10; return n
    }
}

/// Makes the shared file only when it's actually sent.
struct Export: Transferable {
    enum Kind { case picture, glb, usdz, ply, table }
    let name: String, url: URL?, room: FinishedRoom?, kind: Kind, unit: TempUnit, palette: Palette, heat: Float, shot: @Sendable () -> UIImage?
    enum Problem: Error { case noPicture }
    func file() throws -> URL {
        let safe = name.components(separatedBy: CharacterSet(charactersIn: "/\\:?*\"<>|")).joined(separator: " "), ends: [Kind: String] = [.picture: "png", .glb: "glb", .usdz: "usdz", .ply: "ply", .table: "csv"]
        let u = FileManager.default.temporaryDirectory.appendingPathComponent(safe.isEmpty ? "Heat map" : safe).appendingPathExtension(ends[kind]!)
        func old() throws -> HeatMapFile { guard let url else { throw Problem.noPicture }; return try HeatMapFile(Data(contentsOf: url)) }
        switch kind {
        case .picture: guard let d = shot()?.pngData() else { throw Problem.noPicture }; try d.write(to: u)
        case .glb: guard let room else { throw Problem.noPicture }; try room.glb(heat: heat, palette: palette).write(to: u)
        case .usdz: guard let room else { throw Problem.noPicture }; try room.writeUSDZ(to: u, heat: heat, palette: palette)
        case .ply: try old().ply(palette: palette).write(to: u)
        case .table: try Data((try room?.mesh.csv(unit: unit) ?? old().csv(unit: unit)).utf8).write(to: u)
        }
        return u
    }
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .png) { SentTransferredFile(try $0.file()) }.exportingCondition { $0.kind == .picture }
        FileRepresentation(exportedContentType: .commaSeparatedText) { SentTransferredFile(try $0.file()) }.exportingCondition { $0.kind == .table }
        FileRepresentation(exportedContentType: .usdz) { SentTransferredFile(try $0.file()) }.exportingCondition { $0.kind == .usdz }
        FileRepresentation(exportedContentType: .data) { SentTransferredFile(try $0.file()) }.exportingCondition { $0.kind == .glb || $0.kind == .ply }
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
            Section { LabeledContent("Depth scanner", value: model.source.hasDepthScanner ? "Yes, best results" : "No, estimated from the camera") } footer: { Text("Readings are good to about 4.5 °F (2.5 °C). Small hot spots read too cool, and shiny metal and glass read wrong. Don't use it to judge wiring, a fever or whether something is safe to touch.") }
            Section { LabeledContent("Depth model", value: "Depth Anything V2 Small") } footer: { Text("Runs on this phone. Pictures aren't sent anywhere. Used under the Apache License 2.0.") }
        }.navigationTitle("Settings").toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
    }
    private func cm(_ m: Float) -> String { String(format: "%.1f", Double(m * 100)) }
}
