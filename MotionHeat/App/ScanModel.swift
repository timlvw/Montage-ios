import SwiftUI
import SceneKit

struct AppSettings: Codable, Equatable {
    var palette = Palette.iron
    var unit = TempUnit.fahrenheit
    var opacity: Float = 0.85
    var cellSize: Float = 0.04
    var mounting = Mounting()
    var aligned = false
    var showExtremes = true
}

struct ScreenMark: Identifiable, Equatable { enum Kind { case hot, cold, label }; var id: String; var at: CGPoint; var text: String; var kind: Kind }
struct LiveOverlay: Equatable { var centre: CGPoint; var side: CGFloat; var perDegree: CGFloat }
struct SavedMap: Identifiable, Equatable { var url: URL; var info: HeatMapFile.Info; var id: URL { url }; var picture: URL { url.deletingPathExtension().appendingPathExtension("jpg") } }

@MainActor final class ScanModel: ObservableObject {
    let isDemo: Bool
    let source: WorldSource
    private let link = HeatLink(), renderer = HeatRenderer()
    private let work = DispatchQueue(label: "motionheat.map", qos: .userInitiated)
    private nonisolated(unsafe) var field = HeatField(size: 0.04)      // only touched on `work`
    private nonisolated(unsafe) var frames = 0                         // same
    private let gate = DispatchSemaphore(value: 2)                     // drop pictures rather than fall behind
    private var timer: Timer?, lastFrameAt = 0.0, lastRaw: HeatImage?

    @Published var settings: AppSettings { didSet { store(); restyle(old: oldValue) } }
    @Published private(set) var linkState = LinkState.searching
    @Published private(set) var sensorOK = false
    @Published private(set) var live: HeatImage?
    @Published private(set) var liveImage: CGImage?
    @Published private(set) var mapping = false
    @Published private(set) var stats: HeatField.Stats?
    @Published private(set) var range = TempRange(low: 18, high: 30)
    @Published var rangeLocked = false
    @Published private(set) var hint: String?
    @Published private(set) var marks: [ScreenMark] = []
    @Published private(set) var overlay: LiveOverlay?
    @Published private(set) var labels: [TempLabel] = []
    @Published var aligning = false
    @Published private(set) var maps: [SavedMap] = []
    @Published var message: String?
    private var hottest: HeatCell?, coldest: HeatCell?

    var hasMap: Bool { stats != nil }
    var ready: Bool { live != nil && sensorOK }

    init(demo: Bool) {
        isDemo = demo
        settings = UserDefaults.standard.data(forKey: "settings").flatMap { try? JSONDecoder().decode(AppSettings.self, from: $0) } ?? AppSettings()
        source = demo ? DemoWorldSource() : ARWorldSource()
        if demo { settings.mounting = Mounting(); settings.aligned = true }
        source.view.scene?.rootNode.addChildNode(renderer.root)
        renderer.set(palette: settings.palette); renderer.set(opacity: settings.opacity)
        let size = settings.cellSize; work.async { self.field = HeatField(size: size) }
        source.onHint = { [weak self] s in MainActor.assumeIsolated { self?.hint = s } }
        source.onPaint = { [weak self] s, i, p in self?.paint(s, i, p) }
        link.onState = { [weak self] s in MainActor.assumeIsolated { self?.linkState = s; if s != .connected { self?.live = nil; self?.liveImage = nil; self?.sensorOK = false } } }
        link.onFrame = { [weak self] f, t in MainActor.assumeIsolated { self?.received(f, t) } }
        if let d = source as? DemoWorldSource {
            linkState = .connected; sensorOK = true
            d.mounting = { [weak self] in MainActor.assumeIsolated { self?.settings.mounting ?? Mounting() } }
            d.onFrame = { [weak self] i in MainActor.assumeIsolated { self?.took(i, ProcessInfo.processInfo.systemUptime) } }
        }
        loadMaps()
    }

    func appear() {
        if !isDemo { link.start() }
        source.start()
        if timer == nil { timer = Timer.scheduledTimer(withTimeInterval: 1 / 20, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } } }
    }
    func pause() { source.stop(); timer?.invalidate(); timer = nil }

    // MARK: heat in

    private func received(_ f: HeatFrame, _ t: Double) {
        sensorOK = f.sensorOK
        guard f.sensorOK else { live = nil; liveImage = nil; return }
        took(HeatImage(frame: f, turn: settings.mounting.turn), t)
    }
    private func took(_ i: HeatImage, _ t: Double) {
        lastFrameAt = t; live = i.smoothed(after: live)
        if let l = live {
            if !rangeLocked {
                let want = stats.map { TempRange.fitting(low: min($0.low, mapping ? $0.low : l.low), high: max($0.high, mapping ? $0.high : l.high)) } ?? .fitting(low: l.low, high: l.high)
                range = range.eased(toward: want, 0.15); renderer.set(range: range)
            }
            liveImage = HeatRenderer.live(l, range, settings.palette)
        }
        // The map averages the noise away by itself, so it gets the untouched reading: smoothing would smear it while moving
        if mapping { source.submit(i, receivedAt: t, mounting: settings.mounting) }
    }

    private nonisolated func paint(_ samples: [SurfaceSample], _ image: HeatImage, _ sensor: Pose) {
        if isDemo { gate.wait() } else { guard gate.wait(timeout: .now()) == .success else { return } }
        work.async { [self] in
            defer { gate.signal() }
            field.integrate(samples, image: image, sensor: sensor); frames += 1
            let meshes = field.takeDirty(max: 40).map { ($0, field.mesh($0)) }
            let full = frames % 5 == 0 ? (field.stats, field.hottest, field.coldest) : nil
            DispatchQueue.main.async { MainActor.assumeIsolated {
                for (k, m) in meshes { self.renderer.apply(k, m) }
                if let f = full { self.stats = f.0; self.hottest = f.1; self.coldest = f.2 }
            } }
        }
    }

    // MARK: controls

    func toggleMapping() {
        mapping.toggle(); UIApplication.shared.isIdleTimerDisabled = mapping
        UIImpactFeedbackGenerator(style: mapping ? .medium : .light).impactOccurred()
        if mapping { aligning = false } else { refreshAll() }
    }
    func clear() {
        mapping = false; labels = []; stats = nil; hottest = nil; coldest = nil; marks = []; rangeLocked = false
        let size = settings.cellSize
        work.async { [self] in field = HeatField(size: size); frames = 0; DispatchQueue.main.async { self.renderer.clear() } }
    }
    /// Redraw everything that was left waiting.
    private func refreshAll() {
        work.async { [self] in
            let meshes = field.takeDirty().map { ($0, field.mesh($0)) }, f = (field.stats, field.hottest, field.coldest)
            DispatchQueue.main.async { MainActor.assumeIsolated { for (k, m) in meshes { self.renderer.apply(k, m) }; self.stats = f.0; self.hottest = f.1; self.coldest = f.2 } }
        }
    }
    /// Tap a surface to pin its temperature there. Tapping a pin removes it.
    func tap(_ p: CGPoint) {
        guard !aligning, hasMap else { return }
        if let m = marks.first(where: { $0.kind == .label && hypot($0.at.x - p.x, $0.at.y - p.y) < 34 }) { labels.removeAll { $0.id.uuidString == m.id }; return }
        let v = source.view, a = v.unprojectPoint(SCNVector3(Float(p.x), Float(p.y), 0)), b = v.unprojectPoint(SCNVector3(Float(p.x), Float(p.y), 1))
        let o = V3(a.x, a.y, a.z), d = V3(b.x, b.y, b.z) - o
        work.async { [self] in
            guard let c = field.hit(from: o, along: d) else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { self.labels.append(TempLabel(x: c.position.x, y: c.position.y, z: c.position.z, temp: c.temp)); UIImpactFeedbackGenerator(style: .light).impactOccurred() } }
        }
    }
    func dragHeat(by t: CGSize, from start: Mounting) {
        guard let o = overlay, o.perDegree > 0 else { return }
        settings.mounting.yaw = clamp(start.yaw + Float(t.width / o.perDegree), -40, 40); settings.mounting.pitch = clamp(start.pitch - Float(t.height / o.perDegree), -40, 40)
    }
    func finishAligning() { settings.aligned = true; aligning = false }

    // MARK: drawing helpers

    private func project(_ p: V3) -> CGPoint? {
        guard let c = source.camera, dot(p - c.origin, c.forward) > 0.05 else { return nil }
        let q = source.view.projectPoint(SCNVector3(p.x, p.y, p.z)); return q.x.isFinite && q.y.isFinite ? CGPoint(x: CGFloat(q.x), y: CGFloat(q.y)) : nil
    }
    private func tick() {
        if !isDemo, live != nil, ProcessInfo.processInfo.systemUptime - lastFrameAt > 2 { live = nil; liveImage = nil }
        if let c = source.camera {
            let s = settings.mounting.sensorPose(camera: c), d: Float = 1.2, mid = s.origin + s.forward * d
            if let m = project(mid), let r = project(mid + s.right * (HeatRenderer.liveHalf * d)), let g = project(s.origin + (s.forward * cosf(radPerDeg) + s.right * sinf(radPerDeg)) * d) {
                overlay = LiveOverlay(centre: m, side: hypot(r.x - m.x, r.y - m.y) * 2, perDegree: hypot(g.x - m.x, g.y - m.y))
            }
        }
        var out: [ScreenMark] = []
        func mark(_ id: String, _ p: V3, _ t: Float, _ k: ScreenMark.Kind) { if let at = project(p) { out.append(ScreenMark(id: id, at: at, text: settings.unit.text(t), kind: k)) } }
        if settings.showExtremes, hasMap { if let h = hottest { mark("hot", h.position, h.temp, .hot) }; if let c = coldest { mark("cold", c.position, c.temp, .cold) } }
        for l in labels { mark(l.id.uuidString, l.point, l.temp, .label) }
        if out != marks { marks = out }
    }
    private func restyle(old: AppSettings) {
        if old.palette != settings.palette { renderer.set(palette: settings.palette) }
        if old.opacity != settings.opacity { renderer.set(opacity: settings.opacity) }
        if old.cellSize != settings.cellSize, !hasMap { clear() }
    }
    private func store() { if !isDemo, let d = try? JSONEncoder().encode(settings) { UserDefaults.standard.set(d, forKey: "settings") } }

    // MARK: saved maps

    static var folder: URL { let u = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Maps"); try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true); return u }
    func loadMaps() {
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: nil)) ?? []
        maps = files.filter { $0.pathExtension == "mheat" }.compactMap { u in
            guard let d = try? Data(contentsOf: u, options: .mappedIfSafe), let i = try? HeatMapFile.info(from: d).0 else { return nil }
            return SavedMap(url: u, info: i)
        }.sorted { $0.info.date > $1.info.date }
    }
    func save(name: String) {
        guard let s = stats else { return }
        if mapping { toggleMapping() }
        let shot = source.view.snapshot().jpegData(compressionQuality: 0.8), r = range, l = labels, u = Self.folder.appendingPathComponent(UUID().uuidString).appendingPathExtension("mheat")
        work.async { [self] in
            let f = HeatMapFile(info: .init(name: name, date: Date(), cellSize: field.size, range: r, labels: l, average: s.average, area: field.areaM2), cells: field.cells)
            var ok = false
            do { try f.encoded().write(to: u, options: .atomic); try shot?.write(to: u.deletingPathExtension().appendingPathExtension("jpg")); ok = true } catch {}
            DispatchQueue.main.async { MainActor.assumeIsolated { self.message = ok ? "Saved to Maps" : "Couldn't save. The phone may be out of space"; self.loadMaps() } }
        }
    }
    func delete(_ m: SavedMap) { try? FileManager.default.removeItem(at: m.url); try? FileManager.default.removeItem(at: m.picture); loadMaps() }

    // MARK: demo

    func demoWarmUp(seconds: Float = 26, save: Bool) {
        guard let d = source as? DemoWorldSource else { return }
        if !mapping { toggleMapping() }
        d.fastForward(seconds)
        work.async { DispatchQueue.main.async { MainActor.assumeIsolated { self.refreshAll(); if save { DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.save(name: "Living room") } } } } }
    }
}
