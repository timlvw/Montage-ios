import SwiftUI
import SceneKit

struct SceneHost: UIViewRepresentable {
    let view: SCNView
    func makeUIView(context: Context) -> SCNView { view }
    func updateUIView(_ v: SCNView, context: Context) {}
}

struct ScanView: View {
    @EnvironmentObject var model: ScanModel
    @Environment(\.scenePhase) private var phase
    @State private var sheet: Sheet?
    @State private var naming = false
    @State private var name = ""
    @State private var confirmClear = false
    enum Sheet: String, Identifiable { case maps, settings; var id: String { rawValue } }

    var body: some View {
        ZStack {
            SceneHost(view: model.source.view).ignoresSafeArea()
            GeometryReader { g in
                ZStack { liveLayer; marksLayer }.frame(width: g.size.width, height: g.size.height)
                    .contentShape(Rectangle()).onTapGesture { p in model.tap(p) }
            }.ignoresSafeArea()
            if model.aligning { AlignLayer() } else { hud }
        }
        .background(Color.black)
        .onAppear { model.appear(); demoScreen() }
        .onChange(of: phase) { _, p in if p == .active { model.appear() } else if p == .background { model.pause() } }
        .sheet(item: $sheet) { s in
            NavigationStack { if s == .maps { MapsView() } else { SettingsView(align: { sheet = nil; model.aligning = true }) } }.environmentObject(model).preferredColorScheme(.dark).tint(.heat)
        }
        .fullScreenCover(item: $model.finished) { f in NavigationStack { ReviewView(subject: .built(f)) }.environmentObject(model).preferredColorScheme(.dark).tint(.heat) }
        .overlay { if model.building { VStack(spacing: 14) { ProgressView().controlSize(.large).tint(.white); Text("Building the room").font(.headline) }.padding(28).background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 22)) } }
        .alert("Name this map", isPresented: $naming) {
            TextField("Living room", text: $name)
            Button("Save") { let n = name.trimmingCharacters(in: .whitespaces); model.save(name: n.isEmpty ? "Heat map" : n) }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Clear this map?", isPresented: $confirmClear, titleVisibility: .visible) { Button("Clear map", role: .destructive) { model.clear() } }
        .overlay(alignment: .top) { if let m = model.message { Text(m).font(.headline).padding(.horizontal, 18).padding(.vertical, 12).background(.black.opacity(0.8), in: Capsule()).padding(.top, 60).task(id: m) { try? await Task.sleep(for: .seconds(2)); model.message = nil } } }
    }

    // What the sensor sees right now, laid over the camera
    @ViewBuilder private var liveLayer: some View {
        if let o = model.overlay, let img = model.liveImage, !model.mapping, !model.hasMap || model.aligning {
            Image(decorative: img, scale: 1).resizable().interpolation(.high).frame(width: o.side, height: o.side)
                .mask(RadialGradient(colors: [.white, .white, .clear], center: .center, startRadius: 0, endRadius: o.side * 0.5))
                .opacity(model.aligning ? 0.62 : 0.5).position(o.centre).allowsHitTesting(false)
        }
    }
    private var marksLayer: some View {
        ForEach(model.marks) { m in
            VStack(spacing: 3) {
                Text(m.text).font(.system(.subheadline, design: .rounded).weight(.bold).monospacedDigit()).foregroundStyle(.white)
                    .padding(.horizontal, 9).padding(.vertical, 5).background(m.kind == .hot ? Color(red: 0.78, green: 0.16, blue: 0.12) : m.kind == .cold ? Color(red: 0.1, green: 0.36, blue: 0.8) : .black.opacity(0.78), in: Capsule())
                Circle().fill(.white).frame(width: 9, height: 9).overlay(Circle().stroke(.black.opacity(0.6), lineWidth: 1.5))
            }.position(x: m.at.x, y: m.at.y - 18).allowsHitTesting(false)
             .accessibilityLabel("\(m.kind == .hot ? "Hottest spot" : m.kind == .cold ? "Coldest spot" : "Label"), \(m.text)")
        }
    }

    private var hud: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                LinkPill()
                Spacer()
                RoundButton(icon: "square.stack.fill", label: "Saved maps") { model.loadMaps(); sheet = .maps }
                RoundButton(icon: "gearshape.fill", label: "Settings") { sheet = .settings }
            }.padding(.horizontal, 16).padding(.top, 8)
            Spacer()
            HStack(alignment: .center) { Spacer(); RangeBar().frame(width: 58, height: 230) }.padding(.trailing, 10)
            Spacer()
            if let h = advice { Text(h).font(.headline).multilineTextAlignment(.center).padding(.horizontal, 18).padding(.vertical, 11).background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 18)).padding(.horizontal, 24).padding(.bottom, 14) }
            controls
        }
        .overlay { if let o = model.overlay, model.ready { Reticle(text: model.settings.unit.text(model.live?.centre ?? 0)).position(o.centre).ignoresSafeArea() } }
    }

    private var advice: String? {
        switch model.linkState {
        case .bluetoothOff: return "Turn on Bluetooth to reach the sensor"
        case .notAllowed: return "Allow Bluetooth for MotionHeat in Settings"
        case .searching: return "Plug in the MotionHeat board and keep it close"
        case .connecting: return nil
        case .connected: if !model.sensorOK { return "The board can't find its heat sensor. Check the four wires" }
        }
        if let h = model.hint { return h }
        if !model.settings.aligned { return "First time? Tap Align so the heat lands in the right place" }
        return !model.mapping && !model.hasMap ? "Tap the round button, then sweep slowly over the area" : nil
    }

    private var controls: some View {
        VStack(spacing: 14) {
            if let s = model.stats {
                HStack(spacing: 0) {
                    Figure(title: "Coldest", value: model.settings.unit.text(s.low)); Figure(title: "Average", value: model.settings.unit.text(s.average)); Figure(title: "Hottest", value: model.settings.unit.text(s.high)); Figure(title: "Mapped", value: model.settings.unit.area(s.area))
                }.padding(.horizontal, 12)
                if !model.mapping {
                    Button(action: model.showRoom) { Label("See the room in 3D", systemImage: "cube.transparent").font(.headline).frame(maxWidth: .infinity, minHeight: 50).foregroundStyle(.black).background(Color.heat, in: RoundedRectangle(cornerRadius: 16)) }.padding(.horizontal, 22).disabled(model.building)
                }
            }
            HStack {
                if model.hasMap && !model.mapping { SideButton(icon: "trash", title: "Clear") { confirmClear = true } } else { SideButton(icon: "scope", title: "Align") { model.aligning = true }.disabled(!model.ready || model.mapping).opacity(model.mapping ? 0 : 1) }
                Spacer()
                Button(action: model.toggleMapping) {
                    ZStack {
                        Circle().stroke(.white, lineWidth: 5).frame(width: 82, height: 82)
                        RoundedRectangle(cornerRadius: model.mapping ? 9 : 34).fill(Color.heat).frame(width: model.mapping ? 34 : 68, height: model.mapping ? 34 : 68)
                    }.animation(.snappy(duration: 0.2), value: model.mapping)
                }.disabled(!model.ready && !model.mapping).opacity(model.ready || model.mapping ? 1 : 0.4).accessibilityLabel(model.mapping ? "Pause mapping" : model.hasMap ? "Keep mapping" : "Start mapping")
                Spacer()
                SideButton(icon: "square.and.arrow.down", title: "Save") { name = ""; if model.mapping { model.toggleMapping() }; naming = true }.disabled(!model.hasMap).opacity(model.hasMap ? 1 : 0.35)
            }.padding(.horizontal, 26)
        }
        .padding(.top, 16).padding(.bottom, 10)
        .background(LinearGradient(colors: [.black.opacity(0), .black.opacity(0.75), .black.opacity(0.9)], startPoint: .top, endPoint: .bottom).padding(.top, -40).ignoresSafeArea())
    }

    /// `-screen NAME` opens a page straight away for the cloud build's pictures.
    private func demoScreen() {
        guard model.isDemo, let i = ProcessInfo.processInfo.arguments.firstIndex(of: "-screen"), i + 1 < ProcessInfo.processInfo.arguments.count else { return }
        let s = ProcessInfo.processInfo.arguments[i + 1]
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            switch s {
            case "scan": model.demoWarmUp(save: false)
            case "align": model.aligning = true
            case "room", "photo", "heat", "above": model.demoWarmUp(save: false) { model.showRoom() }
            case "maps", "review": model.demoWarmUp(save: true) { DispatchQueue.main.asyncAfter(deadline: .now() + 8) { sheet = .maps } }
            case "settings": sheet = .settings
            default: break
            }
        }
    }
}

struct LinkPill: View {
    @EnvironmentObject var model: ScanModel
    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(colour).frame(width: 10, height: 10)
            Text(text).font(.subheadline.weight(.semibold)).lineLimit(1)
        }.padding(.horizontal, 14).frame(height: 44).background(.black.opacity(0.62), in: Capsule())
    }
    private var colour: Color { model.linkState == .connected ? (model.sensorOK ? .green : .yellow) : model.linkState == .bluetoothOff || model.linkState == .notAllowed ? .red : .orange }
    private var text: String {
        switch model.linkState {
        case .connected: return model.isDemo ? "Demo room" : model.sensorOK ? "Sensor connected" : "No heat sensor"
        case .connecting: return "Connecting..."
        case .searching: return "Looking for the board"
        case .bluetoothOff: return "Bluetooth is off"
        case .notAllowed: return "Bluetooth not allowed"
        }
    }
}

struct RoundButton: View {
    var icon: String, label: String, action: () -> Void
    var body: some View { Button(action: action) { Image(systemName: icon).font(.system(size: 18, weight: .semibold)).foregroundStyle(.white).frame(width: 44, height: 44).background(.black.opacity(0.62), in: Circle()) }.accessibilityLabel(label) }
}
struct SideButton: View {
    var icon: String, title: String, action: () -> Void
    var body: some View { Button(action: action) { VStack(spacing: 5) { Image(systemName: icon).font(.system(size: 22, weight: .medium)); Text(title).font(.footnote.weight(.semibold)) }.foregroundStyle(.white).frame(width: 64, height: 58).contentShape(Rectangle()) } }
}
struct Figure: View {
    var title: String, value: String
    var body: some View { VStack(spacing: 2) { Text(value).font(.system(.title3, design: .rounded).weight(.bold).monospacedDigit()).minimumScaleFactor(0.7).lineLimit(1); Text(title).font(.caption).foregroundStyle(.white.opacity(0.75)) }.frame(maxWidth: .infinity).accessibilityElement(children: .combine) }
}
struct Reticle: View {
    var text: String
    var body: some View {
        ZStack {
            Circle().stroke(.black.opacity(0.4), lineWidth: 5).frame(width: 36, height: 36); Circle().stroke(.white, lineWidth: 2.2).frame(width: 36, height: 36); Circle().fill(.white).frame(width: 5, height: 5)
            Text(text).font(.system(.title3, design: .rounded).weight(.bold).monospacedDigit()).padding(.horizontal, 10).padding(.vertical, 4).background(.black.opacity(0.62), in: Capsule()).offset(y: 42)
        }.allowsHitTesting(false)
    }
}
/// The colour scale. Tap to hold it still.
struct RangeBar: View {
    @EnvironmentObject var model: ScanModel
    var body: some View {
        Button { model.rangeLocked.toggle() } label: {
            VStack(spacing: 6) {
                Text(model.settings.unit.text(model.range.high, decimals: 0)).font(.footnote.weight(.bold).monospacedDigit())
                RoundedRectangle(cornerRadius: 8).fill(LinearGradient(gradient: model.settings.palette.gradient, startPoint: .bottom, endPoint: .top)).frame(width: 16).overlay(RoundedRectangle(cornerRadius: 8).stroke(.white.opacity(0.5), lineWidth: 1))
                Text(model.settings.unit.text(model.range.low, decimals: 0)).font(.footnote.weight(.bold).monospacedDigit())
                Image(systemName: model.rangeLocked ? "lock.fill" : "lock.open").font(.caption)
            }.foregroundStyle(.white).padding(.vertical, 10).frame(maxWidth: .infinity).background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 16))
        }.accessibilityLabel("Color scale from \(model.settings.unit.text(model.range.low, decimals: 0)) to \(model.settings.unit.text(model.range.high, decimals: 0))").accessibilityHint(model.rangeLocked ? "Tap to let it adjust by itself" : "Tap to hold it still")
    }
}

/// Lines the heat picture up with the camera, once, after clipping the sensor on.
struct AlignLayer: View {
    @EnvironmentObject var model: ScanModel
    @State private var start: Mounting?
    var body: some View {
        ZStack {
            Color.clear.contentShape(Rectangle()).ignoresSafeArea()
                .gesture(DragGesture(minimumDistance: 1).onChanged { g in if start == nil { start = model.settings.mounting }; model.dragHeat(by: g.translation, from: start!) }.onEnded { _ in start = nil })
            VStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Line up the heat").font(.title2.weight(.bold))
                    Text("Hold your hand, or a hot mug, about an arm's length in front of the phone. If the warm patch moves the wrong way when you do, tap Turn. Then drag it onto your hand.").font(.body).fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(18).background(.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 22))
                Spacer()
                HStack(spacing: 12) {
                    Button { model.settings.mounting.turn = (model.settings.mounting.turn + 1) % 4 } label: { Label("Turn", systemImage: "rotate.right").frame(maxWidth: .infinity, minHeight: 52) }.background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 16))
                    Button { let t = model.settings.mounting.turn; model.settings.mounting = Mounting(); model.settings.mounting.turn = t } label: { Text("Center").frame(maxWidth: .infinity, minHeight: 52) }.background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 16))
                    Button { model.finishAligning() } label: { Text("Done").frame(maxWidth: .infinity, minHeight: 52) }.foregroundStyle(.black).background(Color.heat, in: RoundedRectangle(cornerRadius: 16))
                }.font(.headline).foregroundStyle(.white)
            }.padding(16)
        }
    }
}
