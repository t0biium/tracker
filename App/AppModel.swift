import AudioToolbox
import AVFoundation
import Photos
import SwiftUI

struct Clip: Codable, Identifiable, Equatable {
    var id: String { file }
    var file: String, made: Date, seconds: Double, wide: Bool, saved = false, vertical = false, hasVertical = false, wantsVertical = false, path: [[Double]] = []     // path: seconds, x (-1 = not seen)
    var url: URL { Self.folder.appendingPathComponent(file) }
    static let folder: URL = { let u = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Clips"); try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true); return u }()
    var megabytes: Double { Double((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) / 1e6 }
}

@MainActor final class AppModel: ObservableObject {
    @Published var screen = Screen()
    @Published var settings = Settings() { didSet { if settings != oldValue { settingsChanged(oldValue) } } }
    @Published var clips: [Clip] = []
    @Published var recordingSince: Date?
    @Published var converting: String?
    @Published var progress = 0.0
    @Published var notice: String?
    @Published var nearby: [(name: String, id: UUID)] = []
    let engine: Engine, camera: Camera, gimbal: BluetoothGimbal, motion: Motion
    private var fromEngine = false, conversion: Task<Void, Never>?, detectorReady = false
    static let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
    private static let list = Clip.folder.appendingPathComponent("clips.json")

    init() {
        let e = Engine(); engine = e; camera = Camera(pictures: e.q); gimbal = BluetoothGimbal(queue: e.q); motion = Motion(queue: e.q)
        if let d = UserDefaults.standard.data(forKey: "settings"), case let s = Settings.load(d) { settings = s; e.settings = s }
        if let d = try? Data(contentsOf: Self.list), let l = try? JSONDecoder().decode([Clip].self, from: d) { clips = l.filter { FileManager.default.fileExists(atPath: $0.url.path) } }
        e.link = gimbal; gimbal.onBytes = { [weak e] in e?.reader.feed($0) }; gimbal.onState = { [weak e] in e?.linkState($0) }; gimbal.onNote = { [weak e] in e?.note($0) }
        gimbal.onNearby = { [weak self] l in Task { @MainActor in self?.nearby = l } }
        e.onScreen = { [weak self] s in Task { @MainActor in if self?.screen != s { self?.screen = s } } }
        e.onSettings = { [weak self] s in Task { @MainActor in guard let self else { return }; self.fromEngine = true; self.settings = s; self.fromEngine = false } }
        e.record = { [weak self] on in Task { @MainActor in on ? self?.startRecording() : self?.stopRecording() } }
        e.onEvent = { [weak self] v in Task { @MainActor in self?.sound(v) } }
        camera.onPicture = { [weak e] p, t in e?.picture(p, t) }
        camera.onReady = { [weak e] v, s in e?.q.async { e?.cameraReady(view: v, s) } }
        camera.onProblem = { [weak e] s in e?.q.async { e?.say(s) } }; camera.onNote = { [weak e] s in e?.q.async { e?.note(s) } }
        camera.onClip = { [weak self] u, a, b, err in Task { @MainActor in await self?.clipDone(u, a, b, err) } }
    }
    static private(set) weak var shared: AppModel?
    private func tell(_ f: @escaping (Engine) -> Void) { let e = engine; e.q.async { f(e) } }
    private func settingsChanged(_ old: Settings) {
        if let d = try? JSONEncoder().encode(settings) { UserDefaults.standard.set(d, forKey: "settings") }; if fromEngine { return }
        let s = settings; tell { $0.settings = s }; if s.quality != old.quality || s.lens != old.lens || s.steady != old.steady, detectorReady { startCamera() }
    }
    private var begun = false
    func begin() {
        guard !begun else { return }; begun = true; Self.shared = self; UIApplication.shared.isIdleTimerDisabled = true; engine.start()
        if ProcessInfo.processInfo.arguments.contains("-quiet") { return }     // the tests drive the engine themselves
        watchHeat(); motion.start { [weak engine] f, u, t in engine?.motion(f, u, t) }
        let e = engine; e.q.async { e.say("Starting…") }
        DispatchQueue.global(qos: .userInitiated).async {
            var d: Detector? = (try? Detector(gpu: true)) ?? (try? Detector(gpu: false)), wrong = 0
            e.q.async { if let first = d { e.note("detection on the \(first.name)"); e.eye.find = { p in
                do { let r = try d!.find(p); wrong = 0; return r } catch { wrong += 1; if wrong == 3, d!.name == "GPU", let slow = try? Detector(gpu: false) { d = slow; e.note("detection moved to the CPU: \(error.localizedDescription)") }; throw error } } } else { e.say("Person detection couldn't start. Copy the report for Claude.") } }
            Task { @MainActor in self.detectorReady = true; self.startCamera() }
        }
    }
    private func watchHeat() {
        NotificationCenter.default.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in Task { @MainActor in
            let h = ProcessInfo.processInfo.thermalState; self?.tell { $0.note("phone heat: \(["normal", "warm", "hot", "too hot"][min(3, h.rawValue)])"); if h == .serious || h == .critical { $0.say("The phone is getting hot. Choose 1080p, 30 fps or give it a break.") } } } }
    }
    private func sound(_ v: Follower.Event) { guard settings.sounds else { return }; switch v { case .locked, .found: AudioServicesPlaySystemSound(1057); case .lost, .gone: AudioServicesPlaySystemSound(1053); default: break } }
    func startCamera() { guard recordingSince == nil else { return }; camera.start(settings.lens, settings.quality, steady: settings.steady) }
    func background() { stopRecording(); tell { $0.stop("Stopped because the app was left.") } }
    func active() { if begun, detectorReady { startCamera() }; let g = gimbal, e = engine; if screen.connected == false, UserDefaults.standard.string(forKey: "gimbal-id") != nil, begun { e.q.async { g.connect() } } }

    // buttons
    func connect() { let g = gimbal; engine.q.async { g.connected ? g.disconnect() : g.connect() } }
    func open(_ id: UUID) { let g = gimbal; engine.q.async { g.open(id: id) } }
    func check() { tell { $0.checkDirections() } }
    func follow() { tell { $0.follow() } }
    func stop() { tell { $0.stop() } }
    func tap(_ p: CGPoint) { tell { $0.tap(p.x, p.y) } }
    func aim(_ d: CGSize) {
        func v(_ p: Double) -> Double { let a = max(0, abs(p) - 14) / 130; return (p < 0 ? -1 : 1) * min(100, 12 * min(1, a * 6) + 88 * a * a) }
        let y = v(d.width), p = -v(d.height) * 0.7; tell { $0.aim(y, p) }
    }
    func aimEnd() { tell { $0.aimEnd() } }
    func touched() { tell { $0.touchedScreen() } }
    func level() { tell { $0.levelNow() } }
    func vertical(first: Bool = false) { tell { $0.stance != nil ? $0.goHorizontal() : $0.goVertical(first: first) } }
    func learn() { tell { $0.learnButtons() } }
    func forgetButtons() { settings.keys = [:] }
    func volumeKey() { guard settings.volumeKeys, conversion == nil else { return }; tell { $0.note("volume key"); $0.act($0.settings.recordKey) } }
    func film(_ on: Bool) { tell { if on != ($0.recording) { $0.go() } } }       // from Siri or the Action button
    func toggleRecording() { recordingSince == nil ? startRecording() : stopRecording() }
    func copyReport() {
        let l = clips.count, head = ["Rider Tracker app \(Self.version)", "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion), \(Self.model)", "camera \(settings.lens.title) \(settings.quality.title), heat \(ProcessInfo.processInfo.thermalState.rawValue), \(l) clips, notice \(notice ?? "-")"], e = engine
        e.q.async { let t = e.report(head); Task { @MainActor in UIPasteboard.general.string = t; self.tell { $0.say("Report copied. Paste it to Claude.") } } }
    }
    static var model: String { var u = utsname(); uname(&u); return withUnsafeBytes(of: &u.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } }

    // clips
    private func startRecording() {
        guard recordingSince == nil, camera.running else { return }; if autoConversion { conversion?.cancel() }; if settings.sounds { AudioServicesPlaySystemSound(1117) }; if settings.light { camera.light(true) }; let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd-HH-mm-ss"; let u = Clip.folder.appendingPathComponent("ride-\(f.string(from: Date())).mov")
        recordingSince = Date(); let e = engine, c = camera; e.q.async { let q = e.quarter; e.recordingChanged(true); c.record(to: u, quarter: q) }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }
    private func stopRecording() { guard recordingSince != nil else { return }; camera.finish(); camera.light(false) }
    private func clipDone(_ u: URL, _ begun: Double, _ ended: Double, _ error: String?) async {
        recordingSince = nil; let e = engine, raw: [(Double, Double?)] = await withCheckedContinuation { k in e.q.async { let p = e.takePath(); e.recordingChanged(false); k.resume(returning: p) } }
        UINotificationFeedbackGenerator().notificationOccurred(error == nil ? .success : .error)
        guard let length = try? await AVURLAsset(url: u).load(.duration).seconds, length > 0.2 else { tell { $0.say("Nothing was recorded (\(error ?? "too short")). Try again.") }; try? FileManager.default.removeItem(at: u); return }
        let start = ended - length, wide = await TallClip.isWide(u); let c = Clip(file: u.lastPathComponent, made: Date(), seconds: length, wide: wide, wantsVertical: wide && settings.autoVertical, path: Self.tidy(raw, start, ended))
        clips.insert(c, at: 0); keepList(); let seen = raw.filter { $0.1 != nil }.count; tell { $0.note(String(format: "clip %.1f s, %@, %d looks, %d with the rider, began %.2f s after the command%@", length, wide ? "wide" : "tall", raw.count, seen, start - begun, error.map { ", " + $0 } ?? "")) }
        if settings.autoSave { await save(c) } else { tell { $0.say("Clip ready. Open Clips to save it.") } }
        if settings.sounds { AudioServicesPlaySystemSound(1118) }; nextVertical()
    }
    private static func tidy(_ raw: [(Double, Double?)], _ start: Double, _ end: Double) -> [[Double]] {
        var l: [[Double]] = []; for (t, x) in raw where t >= start - 1 && t <= end + 1 { let s = ((t - start) * 1000).rounded() / 1000, p = x.map { ($0 * 10000).rounded() / 10000 } ?? -1; l.append([s, p]) }; return l
    }
    private func keepList() { if let d = try? JSONEncoder().encode(clips) { try? d.write(to: Self.list, options: .atomic) } }
    private func change(_ c: Clip, _ f: (inout Clip) -> Void) { if let i = clips.firstIndex(where: { $0.id == c.id }) { f(&clips[i]); keepList() } }
    func save(_ c: Clip) async {
        let ok = await PHPhotoLibrary.requestAuthorization(for: .addOnly); guard ok == .authorized || ok == .limited else { notice = "Saving to Photos isn't allowed. Open iPhone Settings, Apps, Rider Tracker, Photos. The clip is kept here."; return }
        let u = c.url; do { try await PHPhotoLibrary.shared().performChanges { let r = PHAssetCreationRequest.forAsset(); r.addResource(with: .video, fileURL: u, options: nil) }; change(c) { $0.saved = true }; tell { $0.say("Saved to Photos.") } }
        catch { notice = "Couldn't save to Photos (\(error.localizedDescription)). The clip is kept here." }
    }
    private var autoConversion = false
    private func nextVertical() { if conversion == nil, recordingSince == nil, let c = clips.last(where: { $0.wantsVertical && !$0.hasVertical }) { makeVertical(c, alone: true) } }
    func makeVertical(_ c: Clip, alone: Bool = false) {
        guard conversion == nil, recordingSince == nil else { return }; converting = c.id; progress = 0; autoConversion = alone; tell { if alone { $0.say("Making the vertical version…") } else { $0.stop("Making the vertical clip…") } }
        conversion = Task { [weak self] in
            let out = Clip.folder.appendingPathComponent((c.file as NSString).deletingPathExtension + "-vertical.mp4"), path = c.path.map { ($0[0], $0[1] < 0 ? nil : Optional($0[1])) }
            do {
                let info = try await TallClip.make(from: c.url, to: out, middle: { TallClip.smooth(path, length: $0) }) { p in Task { @MainActor in self?.progress = p } }
                guard let self else { return }; self.tell { $0.note("vertical: " + info) }; let v = Clip(file: out.lastPathComponent, made: Date(), seconds: c.seconds, wide: false, vertical: true)
                self.clips.removeAll { $0.id == v.id }; self.change(c) { $0.hasVertical = true; $0.wantsVertical = false }; self.clips.insert(v, at: self.clips.firstIndex { $0.id == c.id } ?? 0); self.keepList(); if self.settings.autoSave { await self.save(v) }
            } catch is CancellationError { if self?.recordingSince == nil { self?.change(c) { $0.wantsVertical = false }; self?.tell { $0.say("Stopped. The horizontal clip is still there.") } } }
            catch { self?.change(c) { $0.wantsVertical = false }; self?.notice = "Couldn't make the vertical clip (\(error.localizedDescription)). The horizontal one is still there."; self?.tell { $0.note("vertical: \(error)") } }
            self?.converting = nil; self?.conversion = nil; self?.nextVertical()
        }
    }
    func cancelVertical() { conversion?.cancel() }
    func delete(_ l: [Clip]) { for c in l { try? FileManager.default.removeItem(at: c.url) }; clips.removeAll { c in l.contains { $0.id == c.id } }; keepList() }
}
