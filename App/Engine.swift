import AVFoundation
import Foundation

struct AxisSetup: Codable, Equatable { var lag: Double, motor: Double, scale: Double }     // seconds, seconds, times
struct Directions: Codable, Equatable {                                                      // what Check directions found out, for one position of the phone
    var checked = false, pan: AxisSetup?, tilt: AxisSetup?, panBy = "yaw", tiltBy = "pitch", reversePan = false, reverseTilt = false
}
struct RollWay: Codable, Equatable { var kind: String, by = "roll", sign = 1.0, options: UInt8 = 0x0a, stays = false }   // kind: speed, angle, absolute or twist
struct Settings: Codable, Equatable {
    var quality = Quality.uhd30, lens = Lens.wide, gain = 1.5, useTilt = true, backToTilt = true, recordWhileFollowing = false, handsFree = false, showCut = true, steady = false, volumeKeys = true, autoSave = true, autoVertical = false, sounds = false, light = false
    var normal = Directions(), vertical = Directions(), rollWay: RollWay?, lensFactor: [String: Double] = [:], keys: [String: LearnedButton] = [:], recordKey = "go", tripleKey = "none", slider = true
}
extension Settings {
    /// Settings saved by another version: take what is known, keep the defaults for the rest
    static func load(_ d: Data) -> Settings {
        guard let old = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let base = try? JSONEncoder().encode(Settings()), var all = try? JSONSerialization.jsonObject(with: base) as? [String: Any] else { return Settings() }
        for (k, v) in old { var one = all; one[k] = v; if let x = try? JSONSerialization.data(withJSONObject: one), (try? JSONDecoder().decode(Settings.self, from: x)) != nil { all = one } }
        return (try? JSONDecoder().decode(Settings.self, from: JSONSerialization.data(withJSONObject: all))) ?? Settings()
    }
}
/// What the screen shows
struct Screen: Equatable {
    struct Person: Equatable { var x, y, w, h: Double }
    var message = "", quarter = 3, wide = false, people: [Person] = [], target: Person?, lost = false, looking: CGPoint?, busy = false, checks = 0.0, connected = false, mode = "", battery: Int?
    var following = false, checked = false, vertical = false, turning = false, learning = false, cameraOn = false, hasRollWay = false, keys = false
}

/// The logic behind the screen: looks at each picture, steers the gimbal, checks directions, turns the phone vertically.
/// Everything in here runs on `q`, except the longer procedures, which run on `steps` and use `on { }`.
final class Engine {
    let q = DispatchQueue(label: "engine", qos: .userInteractive), steps = DispatchQueue(label: "steps", qos: .userInitiated)
    let follower = Follower(), pose = Pose(), eye = CameraEye()
    var link: GimbalLink?
    var settings = Settings() { didSet { if settings != oldValue { onSettings?(settings); apply() } } }
    var onEvent: ((Follower.Event) -> Void)?
    var onScreen: ((Screen) -> Void)?, onSettings: ((Settings) -> Void)?, record: ((Bool) -> Void)?
    private(set) var screen = Screen()
    private(set) var log: [String] = []
    private var viewAngle = 65.0
    private let started = CACurrentMediaTime()
    private var now: Double { CACurrentMediaTime() }
    init() { follower.pose = pose; eye.onError = { [weak self] e in self?.once("detection: \(e.localizedDescription)") } }

    // MARK: messages and the report
    private var said: Set<String> = []
    func note(_ s: String) { log.append(String(format: "%.1fs ", now - started) + s); if log.count > 260 { log.remove(at: 12) } }
    private func once(_ s: String) { if said.insert(s).inserted { note(s) } }
    func say(_ s: String) { if s != screen.message { screen.message = s; note(s) }; show() }
    private func show() {
        let T = follower.target
        screen.quarter = eye.quarter; screen.wide = eye.width > eye.height; screen.target = T.map { .init(x: $0.x - $0.w / 2, y: $0.y - $0.h / 2, w: $0.w, h: $0.h) }; screen.lost = (T?.lostFor ?? 0) > 0.3
        screen.people = T == nil && hold == nil ? follower.seen.map { .init(x: $0.x, y: $0.y, w: $0.w, h: $0.h) } : []; screen.looking = follower.want.map { CGPoint(x: $0.x, y: $0.y) }
        screen.following = T != nil || follower.want != nil || lookUntil > 0; screen.checks = checks; screen.connected = link?.connected == true; screen.mode = fresh ? angles?.mode ?? "" : ""; screen.battery = battery
        screen.checked = directions.checked; screen.vertical = stance != nil && !turning; screen.turning = turning; screen.busy = checking; screen.learning = finder != nil || trial != nil; screen.hasRollWay = settings.rollWay != nil; screen.keys = !settings.keys.isEmpty; screen.cameraOn = now - pictureAt < 1.5
        onScreen?(screen)
    }
    var directions: Directions { get { stance != nil ? settings.vertical : settings.normal } set { if stance != nil { settings.vertical = newValue } else { settings.normal = newValue } } }
    private var lensKey: String { settings.lens.rawValue }
    private func apply() {
        follower.gain = settings.gain; follower.useTilt = settings.useTilt; follower.hfov = viewAngle * (settings.lensFactor[lensKey] ?? 1)
        for (ax, d) in [(follower.pan, directions.pan), (follower.tilt, directions.tilt)] { ax.see = pictureAge; ax.delay = clamp(pictureAge + (d?.lag ?? 0.12) + work, 0.08, 0.75); ax.motor = d?.motor ?? 0.09; ax.scale = d?.scale ?? 1 }
        follower.usePose = directions.checked && directions.pan != nil
    }
    func cameraReady(view: Double, _ text: String) { viewAngle = view; note(text); apply(); say(link?.connected == true ? ready : "Ready. Connect the gimbal, or tap a person to try it on screen.") }
    private var ready: String { !directions.checked ? "Now tap Check directions once." : settings.handsFree && armed ? "Hands-free: keep the rider in the middle for a moment." : "Tap Follow for the person in the middle, or tap anyone." }

    // MARK: motion sensor
    private var wantQuarter = 3, wantSince = 0.0
    func motion(_ f: (x: Double, y: Double, z: Double), _ up: (right: Double, top: Double), _ t: Double) {
        pose.add(forward: f, up: up, t: t); guard pose.plane > 0.5 else { return }
        // which way round is the phone? A new answer has to hold for a moment, and nothing changes while filming or following
        let l = pose.lean, near = (l / 90).rounded() * 90; if abs(wrapDeg(l - near)) > 32 { wantSince = t; return }
        let n = ((3 + Int(near / 90)) % 4 + 4) % 4; if n != wantQuarter { wantQuarter = n; wantSince = t }
        if n != quarter && t - wantSince > 0.35 && !recording && follower.target == nil && follower.want == nil && !checking && !aiming { quarter = n; follower.forgetSeen(); note("picture turned: quarter \(n)") }
    }
    private(set) var quarter = 3

    // MARK: pictures
    private(set) var recording = false
    private var path: [(Double, Double?)] = [], pictureAt = -9.0, pictureAge = 0.05, work = 0.03, checks = 0.0, lastLook = 0.0, glances: [(Double, Glance)]?, ages = 0
    func picture(_ pb: CVPixelBuffer, _ stamp: Double) {
        let t = now; pictureAt = t; let age = clamp(t - stamp, 0, 0.3); pictureAge += (age - pictureAge) * (ages < 20 ? 0.2 : 0.03); ages += 1
        eye.set(pb, quarter: quarter); defer { eye.clear() }
        if glances != nil { glances!.append((stamp, eye.glance())); return }
        if checking || turning { return }
        let active = follower.target != nil || follower.want != nil; if !active && t - lastLook < 0.07 { return }
        let gap = t - lastLook; lastLook = t; follower.steering = link?.connected == true; if !active { handsFree(t) }
        if let d = nextWish { nextWish = nil; if follower.target != nil { nextPerson(d) } }
        let e = follower.frame(eye, t); if recording { path.append((t - pictureAge, follower.target.flatMap { $0.lostFor < 0.3 ? $0.x : nil })) }
        if active { let took = now - t; work += (clamp(took, 0, 0.2) - work) * 0.1; if gap > 0, gap < 1 { checks += (1 / gap - checks) * 0.1 }; apply() }
        if follower.target != nil { pump(fresh: true) }
        watch(e, t); happened(e, t); show()
    }
    private func happened(_ e: Follower.Event, _ t: Double) {
        if e != .none { onEvent?(e) }
        switch e {
        case .none: return
        case .locked: before = nil; say(link?.connected != true ? "Following on screen only. Connect the gimbal to make it turn." : directions.checked ? "Following." : "Following. If it turns the wrong way, tap Stop, then Check directions."); if settings.recordWhileFollowing && !recording { autoRecording = true; record?(true) }
        case .nobody:
            if let b = before { before = nil; follower.select(b.0, b.1); say("Couldn't catch them. Back to the first person.") }
            else if again > 0 { again -= 1; lookUntil = t + 0.8 } else { say("I can't see a person there. Tap right on them, or get a bit closer.") }
        case .lost: say("Lost them. Looking…")
        case .found: say("Found them again.")
        case .gone: say(settings.handsFree && armed ? "Lost them. Waiting for someone in the middle." : "Lost them. Tap Follow or tap the person to start again."); if autoRecording { autoRecording = false; record?(false) }; rideOver(); if settings.backToTilt, let home { level(to: home, after: 0) }
        }
    }

    // MARK: following, only when asked
    private var lookUntil = 0.0, again = 0, armed = false, near: (Double, Double)?, before: (Double, Double)?, autoRecording = false
    func follow() { armed = settings.handsFree; again = 3; if screen.cameraOn == false && now - pictureAt > 1.5 { return say("Start the camera first.") }; if let b = follower.clear() { choose(b) } else { lookUntil = now + 1.5; say("Looking for a person…") } }
    private func choose(_ b: Box) { lookUntil = 0; near = nil; follower.select(b.mx, b.my); show() }
    func tap(_ x: Double, _ y: Double) { guard !checking, !turning else { return }; armed = settings.handsFree; again = 0; lookUntil = 0; before = nil; follower.select(x, y); say("Looking there…") }
    func stop(_ text: String? = nil) {
        let was = ride != nil && !checking; armed = false; levelling = nil; again = 0; before = nil; lookUntil = 0; rideOver(); follower.stop(); hold = nil; aiming = false
        if autoRecording { autoRecording = false; record?(false) }; if was, settings.backToTilt, let home { level(to: home, after: 0.7) }; say(text ?? "Stopped. Tap Follow, or tap a person.")
    }
    /// Follow and record with one press; press again to stop both
    func go() { if recording || follower.target != nil || follower.want != nil || lookUntil > 0 { let r = recording; stop(); if r { record?(false) } } else { record?(true); follow() } }
    func nextPerson(_ dir: Double) {
        guard let T = follower.target else { return follow() }; guard let b = follower.neighbour(eye, dir) else { return say("Nobody else to the \(dir > 0 ? "right" : "left").") }
        before = (T.x, T.y); follower.select(b.mx, b.my); say("Switching to the person on the \(dir > 0 ? "right" : "left")…")
    }
    private var nextWish: Double?
    private func handsFree(_ t: Double) {
        if lookUntil > 0 { if let b = follower.clear() { choose(b) } else if t > lookUntil { lookUntil = 0; say(settings.handsFree && armed ? "Nobody in view yet. Waiting for someone in the middle." : recording ? "Recording, but not following: I can't clearly see a person." : "I can't clearly see a person. Point the camera at them, or tap them.") }; return }
        guard settings.handsFree, armed, hold == nil, finder == nil, trial == nil else { near = nil; return }
        guard let b = follower.clear(within: 0.12) else { if let n = near, t - n.1 > 0.4 { near = nil }; return }
        near = (near?.0 ?? t, t); if t - near!.0 > 1.2 { choose(b) }
    }
    func recordingChanged(_ on: Bool) { recording = on; if on { path = [] }; say(on ? (follower.target != nil ? "Recording and following." : "Recording.") : "Clip finished.") }
    func takePath() -> [(Double, Double?)] { path }

    // MARK: how well it goes, for the report, and an emergency stop while the directions are unknown
    private final class Ride { let t: Double; var off: [Double] = [], trail: [String] = [], lost = 0, next = 0.0, wild: (m: Double, t: Double, last: Double, push: Double)?; init(_ t: Double) { self.t = t } }
    private var ride: Ride?, rides: [[String]] = [], home: Double?
    private func watch(_ e: Follower.Event, _ t: Double) {
        if e == .locked { if levelling == nil && ride == nil { home = pose.el }; levelling = nil; rideOver(); ride = Ride(t) }
        guard let r = ride else { return }; if e == .lost { r.lost += 1 }; guard let T = follower.target, T.lostFor == 0 else { return }
        let deg = follower.hfov / max(eye.width, eye.height), x = (T.x - 0.5) * eye.width * deg, y = (0.5 - T.y) * eye.height * deg
        if link?.connected == true && !directions.checked {
            let m = hypot(x, y); var z = r.wild ?? (m, t, t, 0); z.push += (follower.out.yaw * x + follower.out.pitch * y) / max(m, 1) * min(0.2, t - z.last); z.last = t; r.wild = z
            if z.push > 6 && m > z.m + 5 { return stop("Stopped: the camera turned away from them. Tap Check directions.") }; if t - z.t > 1 { r.wild = (m, t, t, 0) }
        }
        if t - r.t > 1 { r.off.append(abs(x)) }
        if t > r.next { r.next = t + 0.2; r.trail.append(String(format: "%.1f %.0f %.0f %.0f %.0f %.0f %.0f", t - r.t, x, y, follower.out.yaw, follower.out.pitch, pose.at(t, tilt: false), pose.el)); if r.trail.count > 100 { r.trail.removeFirst() } }
    }
    private func rideOver() {
        guard let r = ride else { return }; let o = r.off.sorted(); func at(_ f: Double) -> Double { o.isEmpty ? 0 : o[Int(Double(o.count - 1) * f)] }
        note(String(format: "followed %.0f s, off centre typical %.1f worst %.1f deg, lost %d times, %.0f checks/s, look %.0f ms, picture %.0f ms old%@", now - r.t, at(0.5), at(0.95), r.lost, checks, work * 1000, pictureAge * 1000, link?.connected == true ? "" : ", no gimbal"))
        rides.append(r.trail); if rides.count > 2 { rides.removeFirst() }; ride = nil
    }

    // MARK: sending
    struct Command { var yaw = 0.0, pitch = 0.0, roll = 0.0, raw = false; static func raw(_ by: String, _ v: Double) -> Command { Command(yaw: by == "yaw" ? v : 0, pitch: by == "pitch" ? v : 0, roll: by == "roll" ? v : 0, raw: true) } }
    var hold: Command?, aiming = false
    private var lastSend = 0.0, moving = false, sent = 0, failed = 0, timer: DispatchSourceTimer?
    func start() { let t = DispatchSource.makeTimerSource(queue: q); t.schedule(deadline: .now(), repeating: .milliseconds(30)); t.setEventHandler { [weak self] in self?.pump(fresh: false) }; t.resume(); timer = t; show() }
    @discardableResult private func send(_ m: [UInt8]) -> Bool { if link?.send(m) == true { sent += 1; failed = 0; return true }; failed += 1; return false }
    private func translate(_ c: Command) -> [UInt8] {
        var o = ["yaw": 0.0, "pitch": 0.0, "roll": 0.0]; if c.raw { o = ["yaw": c.yaw, "pitch": c.pitch, "roll": c.roll] } else { let d = directions; o[d.panBy, default: 0] += d.reversePan ? -c.yaw : c.yaw; o[d.tiltBy, default: 0] += d.reverseTilt ? -c.pitch : c.pitch }
        if let s = stance, s.way.kind == "speed" { o[s.way.by, default: 0] += s.way.sign * stanceRate(s) }
        return Packets.speed(yaw: o["yaw"]!, pitch: o["pitch"]!, roll: o["roll"]!)
    }
    /// Each command lasts 0.3 s, so the gimbal stops by itself if the app freezes. A fresh look sends at once; the timer fills the gaps
    private func pump(fresh: Bool) {
        let t = now; guard link?.connected == true, fresh || t - lastSend > (hold != nil ? 0.045 : 0.09) else { return }
        if let s = stance, !turning, s.way.kind == "angle" || s.way.kind == "absolute", t - s.fixed > 0.45, pose.leanOk(t) { let e = wrapDeg(s.target - pose.lean); if abs(e) > 3 { s.fixed = t; send(rollStep(s.way, clamp(e, -20, 20), 0.4)); return } }
        var c: Command?
        if let hold { c = hold } else if levelling != nil && follower.target == nil { c = levelStep(t) } else if follower.target != nil { c = t - lastLook > 0.5 ? Command() : Command(yaw: follower.out.yaw, pitch: follower.out.pitch) }
        if c == nil, stance?.way.kind == "speed" { c = Command() }
        if let c { moving = true; lastSend = t; send(translate(c)) } else if moving { lastSend = t; if send(translate(Command())) { moving = false } }
    }
    func aim(_ yaw: Double, _ pitch: Double) { guard !checking, !turning else { return }; if !aiming { stop(link?.connected == true ? "Aiming. Drag further to turn faster, let go to stop." : "Connect the gimbal to aim by dragging."); levelling = nil; aiming = true }; hold = Command(yaw: yaw, pitch: pitch) }
    func aimEnd() { if aiming { aiming = false; hold = nil; say(ready) } }
    private var levelling: (el: Double, from: Double, until: Double, gap: Double)?
    func levelNow() { stop(directions.checked ? "Levelling." : "Tap Check directions first."); level(to: 0, after: 0) }
    private func level(to el: Double, after: Double) { guard link?.connected == true, directions.checked, pose.live(now), abs(pose.el - el) >= 5 else { return }; levelling = (el, now + after, now + after + 6, abs(pose.el - el)) }
    private func levelStep(_ t: Double) -> Command? {
        guard let l = levelling else { return nil }; let d = l.el - pose.el; func end(_ why: String) -> Command? { levelling = nil; home = nil; note(String(format: "tilt back: %@, %.0f deg left", why, d)); return nil }
        if t < l.from { return Command() }; if !pose.live(t) { return end("no sensor") }; if abs(d) < 1 { return end("done") }; if t > l.until { return end("too slow") }; if t - l.from > 0.9 && abs(d) > l.gap + 3 { return end("wrong way") }
        return Command(pitch: clamp(d * 1.8, -25, 25) * min(1, (t - l.from) / 0.4 + 0.1))
    }

    // MARK: what the gimbal says
    private(set) var angles: GimbalAngles?, status: GimbalStatus?, battery: Int?
    private var anglesAt = -9.0, warned = -9.0, told = "", toldN = 0, kinds: [String: (n: Int, last: [UInt8], first: [UInt8], moved: [UInt8])] = [:], down: [String: Bool] = [:], pressedAt: [String: [Double]] = [:], muted: Set<String> = []
    var fresh: Bool { now - anglesAt < 1.5 }
    lazy var reader = MessageReader { [weak self] k, p in self?.heard(k, p) }
    private func warn(_ s: String) { if now - warned > 6 { warned = now; say(s) } }
    private func heard(_ kind: String, _ p: [UInt8]) {
        if var k = kinds[kind] { k.n += 1; k.last = p; if p.count == k.first.count { for i in p.indices { k.moved[i] |= p[i] ^ k.first[i] } }; kinds[kind] = k } else { kinds[kind] = (1, p, p, p.map { _ in 0 }) }
        if kind == "05:06", let b = p.first, b <= 100 { battery = Int(b) }
        if kind == "04:05", let a = GimbalAngles(p) {
            let was = angles; angles = a; anglesAt = now; if a.summary != told && toldN < 80 { toldN += 1; told = a.summary; note("gimbal: " + told) }
            if a.triple && was?.triple != true { press("triple") }
            if a.stuck { warn("The gimbal says it is stuck. Switch it off and check the balance.") } else if a.limitPan && follower.target != nil && stance == nil { warn("The gimbal can't turn any further. Turn the handle towards them.") }
        }
        if kind == "04:27", let s = GimbalStatus(p) { if s != status && toldN < 80 { toldN += 1; note("status: \(s)") }; status = s; if s.motorsOff { warn("The gimbal reports that it switched its motors off to protect them. Check the balance.") } }
        if let finder { return finder.add(kind, p) }
        if kind == "02:7c", settings.keys["record"] == nil, let b = p.first, (1...3).contains(b) { press("record") }   // DJI's usual shutter message
        for (key, b) in settings.keys where b.kind == kind { let on = b.isPressed(kind, p); if on && down[key] != true { press(key) }; down[key] = on }
    }
    func press(_ key: String) {
        let t = now; if muted.contains(key) || finder != nil || t - (pressedAt[key]?.last ?? -9) < 0.7 { return }; pressedAt[key] = (pressedAt[key] ?? []).filter { t - $0 < 12 } + [t]
        if trial != nil { trial![key, default: 0] += 1; return }; note("gimbal button: \(key)")
        if pressedAt[key]!.count > 8 { muted.insert(key); settings.keys[key] = nil; return stop("One of the gimbal's buttons kept firing by itself, so I switched it off.") }
        switch key { case "up", "down": if settings.slider { let d = key == "up" ? 1.0 : -1; if follower.target == nil { follow() } else { nextWish = d } }; case "triple": act(settings.tripleKey); default: act(settings.recordKey) }
    }
    func act(_ what: String) { if turning || checking { return }; switch what { case "go": go(); case "follow": follower.target != nil || follower.want != nil ? stop() : follow(); case "record": record?(!recording); case "level": levelNow(); case "vertical": stance != nil ? goHorizontal() : goVertical(first: false); default: break } }
    func linkState(_ message: String?) { if link?.connected != true { kinds = [:]; angles = nil; status = nil; battery = nil }; if let message { say(link?.connected == true ? message + " " + (now - pictureAt < 1.5 ? ready : "Now start the camera.") : message) } else { show() } }

    // MARK: longer procedures. They run on `steps`
    private var checking = false
    private func on<T>(_ f: () -> T) -> T { q.sync(execute: f) }
    private func wait(_ s: Double) { Thread.sleep(forTimeInterval: s) }
    private struct Nudge { var by: String, speed: Double, half: Double, turned: (Double, Double), moved: [(t: Double, az: Double, el: Double)], el0: Double, pictures: [(t: Double, x: Double, y: Double)] }
    private func nudge(_ by: String, _ speed: Double) -> Nudge {   // turn one way and back, and write down what the motion sensor and the picture say
        let half = 0.9, (from, az0, el0) = on { () -> (Double, Double, Double) in glances = []; hold = .raw(by, speed); pump(fresh: true); return (now, pose.at(now, tilt: false), pose.el) }
        wait(half); on { hold = .raw(by, -speed); pump(fresh: true) }; wait(half); on { hold = nil }; wait(0.6)
        let (list, pics) = on { () -> ([(t: Double, az: Double, el: Double)], [(Double, Glance)]) in let g = glances ?? []; glances = nil; return (pose.list.filter { $0.t >= from }, g) }
        let moved = list.map { (t: $0.t - from, az: $0.az - az0, el: $0.el - el0) }, big = (moved.map(\.az).max { abs($0) < abs($1) } ?? 0, moved.map(\.el).max { abs($0) < abs($1) } ?? 0)
        var shifts: [(t: Double, x: Double, y: Double)] = []; let (W, H, deg) = on { (eye.width, eye.height, follower.hfov / max(eye.width, eye.height)) }
        if let a = pics.first?.1 { let kx = deg * W / 96, ky = deg * H / 54, reach = min(16, Int((2.5 / min(kx, ky)).rounded(.up)) + 3); var c = (0.0, 0.0); for (t, g) in pics { c = g.shift(from: a, near: c, reach: reach); shifts.append((t - from, c.0 * kx, c.1 * ky)) } }
        return Nudge(by: by, speed: speed, half: half, turned: big, moved: moved, el0: el0, pictures: shifts)
    }
    func checkDirections() {
        guard !checking, !turning else { return }; guard link?.connected == true else { return say("Connect the gimbal first.") }; guard now - pictureAt < 1.5 else { return say("Start the camera first.") }
        guard pose.live(now) else { return say("Point the phone straight ahead, not up or down, and try again.") }
        stop("Checking directions. Keep the handle still and point at something with detail…"); levelling = nil; home = nil; checking = true; show(); steps.async { self.check() }
    }
    private func check() {
        wait(0.7); let used = on { stance?.way.kind == "speed" ? stance?.way.by : nil }; var tries: [String: Nudge] = [:]
        for by in ["yaw", "pitch", "roll"] where by != used && tries.count < 2 { tries[by] = nudge(by, by == "yaw" ? 25 : 18) }
        func pick() -> (String?, String?) { let all = tries.mapValues { [$0.turned.0, $0.turned.1, 0] }; return (whichCommand(all, want: 0), whichCommand(all, want: 1)) }
        var (pan, tilt) = pick(); if (pan == nil) != (tilt == nil), on({ stance == nil }) { tries["roll"] = nudge("roll", 18); (pan, tilt) = pick() }
        on {
            checking = false; note("answers: " + tries.map { String(format: "%@ turned it %.0f,%.0f", $0.key, $0.value.turned.0, $0.value.turned.1) }.joined(separator: "; ") + "; gimbal says \(angles?.summary ?? "?")")
            guard let pan, let tilt, let p = tries[pan], let u = tries[tilt] else { return say(pan == nil && tilt == nil ? "The gimbal didn't turn. Press its power button once, check that it's balanced, and try again." : pan != nil ? "In this position the gimbal turns left and right for me, but not up and down." : "In this position the gimbal only tilts for me. Copy the report for Claude.") }
            var d = Directions(checked: true); d.panBy = pan; d.tiltBy = tilt; d.reversePan = p.turned.0 < 0; d.reverseTilt = u.turned.1 < 0
            func learn(_ n: String, _ v: Nudge, _ l: [(t: Double, d: Double)]) -> AxisSetup? {
                guard let m = fitMotor(l, speed: v.speed, half: v.half) else { return nil }; let s = abs(m.scale), good = m.miss < 1.6 && s > 0.4 && s < 2.2
                note(String(format: "%@: answers after %.2f s, motor %.2f s, speed x%.2f, misfit %.1f deg%@", n, m.lag, m.motor, s, m.miss, good ? "" : ", not used")); return good ? AxisSetup(lag: m.lag, motor: max(0.03, m.motor), scale: s) : nil }
            d.pan = learn("pan", p, p.moved.map { ($0.t, $0.az) }); d.tilt = learn("tilt", u, u.moved.map { ($0.t, $0.el) })
            // how much does the picture really move per degree? A clip-on lens changes that
            func size(_ v: Nudge, _ mine: (Double, Double) -> Double, _ real: (Double, Double) -> Double) -> Double? {
                var ab = 0.0, aa = 0.0, bb = 0.0; for s in v.pictures { guard let i = v.moved.firstIndex(where: { $0.t >= s.t }) else { continue }; let m = real(v.moved[i].az, v.moved[i].el), g = mine(s.x, s.y); ab += m * g; aa += m * m; bb += g * g }
                guard aa > 50, !v.pictures.isEmpty else { return nil }; let k = ab / aa, miss = sqrt(max(0, bb - k * ab) / Double(v.pictures.count)); note(String(format: "picture moves x%.2f, misfit %.1f deg", k, miss)); return miss < 1.5 && k > 0.5 && k < 1.6 ? k : nil }
            let c = cos(p.el0 * .pi / 180), l = [size(p, { x, _ in -x }, { a, _ in a * c }), size(u, { _, y in y }, { _, e in e })].compactMap { $0 }
            if !l.isEmpty { let k = clamp((settings.lensFactor[lensKey] ?? 1) / (l.reduce(0, +) / Double(l.count)), 0.6, 1.7); settings.lensFactor[lensKey] = k; note(String(format: "lens sees %.1f deg (x%.2f)", viewAngle * k, k)) }
            directions = d; apply()
        }
        let still = on({ directions.checked }) && inFollowMode(); if on({ directions.checked && link?.connected == true }) { on { say(still ? "Directions set. Your gimbal is still in Follow mode and turns with the handle. Press its power button once for Free mode." : "Directions set. Tap Follow, or tap a person. Drag to aim.") } }
    }
    private func inFollowMode() -> Bool {     // asks for Free mode; true = still in Follow mode
        guard on({ fresh && angles?.mode == "Follow" }) else { return false }
        for _ in 0..<3 where on({ angles?.mode == "Follow" }) { on { _ = send(Packets.setMode(0)) }; wait(0.7) }
        return on { note("asked for Free mode: now \(angles?.mode ?? "?")"); return angles?.mode == "Follow" }
    }

    // MARK: vertical position (experimental)
    final class Stance { let target: Double; var way: RollWay, back = 0.0, sum = 0.0, last: Double?, busy = false, fixed = 0.0, top = 25.0, stays = false; init(_ t: Double, _ w: RollWay) { target = t; way = w } }
    private(set) var stance: Stance?
    private var turning = false, stopTry = false
    func touchedScreen() { if turning { stopTry = true; hold = Command(raw: true); pump(fresh: true) } }
    private func stanceRate(_ s: Stance) -> Double {
        let t = now, dt = min(0.2, t - (s.last ?? t)); s.last = t; if !pose.leanOk(t) { return 0 }; let e = wrapDeg(s.target - pose.lean), far = abs(e)
        if s.stays { s.busy = far > 3 ? true : far < 1 ? false : s.busy; if !s.busy { return 0 } }; if far < 15 { s.sum = clamp(s.sum + e * 1.2 * dt, -35, 35) }
        return clamp(1.8 * e + (s.stays ? 0 : s.sum), -s.top - 10, s.top + 10)
    }
    private func rollStep(_ w: RollWay, _ e: Double, _ sec: Double) -> [UInt8] { Packets.turnRoll(w.kind == "absolute" ? (angles?.roll ?? 0) + e * w.sign : e * w.sign, options: w.options, seconds: sec) }
    private var problem: String { stopTry ? "Stopped." : link?.connected != true ? "The gimbal connection dropped." : angles?.stuck == true ? "The gimbal says it is stuck. Switch it off and check the balance." : status?.motorsOff == true ? "The gimbal switched its motors off. Check the balance." : "I lost track of how the phone is turned. Point it straight ahead and try again." }
    private func giveUp() -> Bool { on { stopTry || link?.connected != true || now - (pose.list.last?.t ?? 0) > 1 || pose.plane < 0.45 || angles?.stuck == true || status?.motorsOff == true } }
    private func pause(_ s: Double) -> Bool { let end = now + s; while now < end { if giveUp() { return false }; wait(0.02) }; return true }
    private func lean() -> Double { on { pose.lean } }

    func goVertical(first: Bool) {
        guard !turning, !checking, stance == nil else { return }; if recording { return say("Stop recording first.") }; guard link?.connected == true else { return say("Connect the gimbal first.") }
        guard pose.leanOk(now) else { return say("Point the phone straight ahead first.") }
        stop("Get ready."); levelling = nil; home = nil; turning = true; stopTry = false; if first { settings.rollWay = nil }; show()
        steps.async { let m = self.turnVertical(); self.on { self.turning = false; self.hold = nil; self.apply(); self.say(m) } }
    }
    private func turnVertical() -> String {
        let from = (lean() / 90).rounded() * 90, target = wrapDeg(from + 90)
        for i in [3, 2, 1] { on { say("Handle forward, hold still, fingers clear. The phone turns by itself. Tap the screen to stop. Starting in \(i)…") }; if !pause(1) { return on { problem } } }
        on { note(String(format: "vertical: from %.0f to %.0f, handle %@, mode %@", from, target, status.map { $0.forward ? "forward" : "not forward" } ?? "?", angles?.mode ?? "?")); say("Turning. Tap the screen to stop.") }; _ = inFollowMode()
        switch reach(target) { case .there: break; case .stopped: return on { problem }; case .none: return "The gimbal doesn't roll with any command I know. Copy the report for Claude."; case .stuck: return String(format: "The gimbal only turned %.0f of the 90 degrees. Copy the report for Claude.", abs(wrapDeg(lean() - from))) }
        guard pause(1.2), let s = on({ stance }) else { on { stance = nil }; return on { problem } }
        if s.way.kind != "twist" {               // does it stay by itself, also while speed commands arrive?
            on { stance = nil; say("Nearly there. Checking whether it stays…") }; let a = lean(); if !pause(1.5) { return on { problem } }; let b = lean(); on { hold = Command(raw: true) }; let ok = pause(1.5); on { hold = nil }; if !ok { return on { problem } }
            let c = lean(); on { note(String(format: "left alone it leaned back %.0f deg, with speed commands %.0f deg", wrapDeg(b - a), wrapDeg(c - b))); s.way.stays = abs(wrapDeg(c - a)) < 4; s.stays = s.way.stays; s.sum = 0 }
            if !s.way.stays { on { say("Almost done…") }; if s.way.kind == "speed" ? turnTo(target, s.way) == .stopped : stepTo(target, s.way) == .stopped { return on { problem } } }; on { stance = s }; if !pause(0.3) { on { stance = nil }; return on { problem } }
        }
        return on { s.back = from; settings.rollWay = s.way; return "Vertical. " + ready }
    }
    private enum End { case there, stopped, stuck, none }
    private func reach(_ target: Double) -> End {
        if let w = on({ settings.rollWay }) { switch w.kind { case "speed": let r = turnTo(target, w); if r != .stuck { return r }; case "twist": return twist(target); default: return stepTo(target, w) } }
        var best: End = .none
        for i in 0..<4 {
            let a = probe(); if giveUp() { return .stopped }; guard let by = whichCommand(a, want: 2) else { break }
            let r = turnTo(target, RollWay(kind: "speed", by: by, sign: a[by]![2] < 0 ? -1 : 1)); if r != .stuck { return r }; best = .stuck; if i == 3 { return .stuck }
        }
        for w in [RollWay(kind: "angle", options: 0x0a), RollWay(kind: "angle", options: 0), RollWay(kind: "absolute", options: 0x0b)] {
            if w.kind == "absolute" && !on({ fresh }) { continue }; let a = lean(); var peak = 0.0; on { _ = send(rollStep(w, 20, 0.8)) }
            for _ in 0..<18 { if !pause(0.1) { return .stopped }; let d = wrapDeg(lean() - a); if abs(d) > abs(peak) { peak = d } }
            on { note(String(format: "roll by %@, option %d: leaned %.0f, then %.0f deg, gimbal says roll %.1f", w.kind, w.options, peak, wrapDeg(pose.lean - a), angles?.roll ?? 0)) }
            if abs(peak) > 7 { var v = w; v.sign = peak < 0 ? -1 : 1; let r = stepTo(target, v); if r != .stuck { return r }; best = .stuck; break }
        }
        let t = twist(target); return t == .none ? best : t
    }
    private func probe() -> [String: [Double]] {
        var out: [String: [Double]] = [:]; func s() -> [Double] { on { [pose.at(now, tilt: false), pose.el, pose.lean] } }
        for by in ["roll", "yaw", "pitch"] {
            let a = s(); on { hold = .raw(by, 15); pump(fresh: true) }; if !pause(0.7) { break }; on { hold = .raw(by, -15) }; wait(0.15); let b = s(); out[by] = [b[0] - a[0], b[1] - a[1], wrapDeg(b[2] - a[2])]; if !pause(0.7) { break }; on { hold = Command(raw: true) }; if !pause(0.45) { break }
        }
        on { hold = nil; note("probe (right, up, lean): " + out.map { k, v in String(format: "%@ %.1f %.1f %.1f", k, v[0], v[1], v[2]) }.joined(separator: "; ")) }; return out
    }
    private func turnTo(_ target: Double, _ w: RollWay) -> End {
        let from = lean(), t0 = now; var best = abs(wrapDeg(target - from)), bestAt = t0; on { let s = Stance(target, w); stance = s; pump(fresh: true) }
        while true {
            wait(0.03); if giveUp() { on { stance = nil }; return .stopped }; let t = now, left = abs(wrapDeg(target - lean()))
            if left < 2.5 { on { note(String(format: "turned %.0f deg in %.1f s", wrapDeg(pose.lean - from), t - t0)) }; return .there }
            if left < best - 1 { best = left; bestAt = t }; if t - bestAt > 1.3 || left > best + 12 { on { stance = nil; note(String(format: "stuck after %.0f deg, %.0f to go", wrapDeg(pose.lean - from), left)) }; return .stuck }
        }
    }
    private func stepTo(_ target: Double, _ w: RollWay) -> End {
        on { stance = nil }; let from = lean(); var best = abs(wrapDeg(target - from)), bad = 0
        for _ in 0..<24 {
            let e = wrapDeg(target - lean()); if abs(e) < 3 { on { note(String(format: "stepped %.0f deg by angle", wrapDeg(pose.lean - from))); stance = Stance(target, w) }; return .there }
            let s = clamp(e, -20, 20), sec = max(0.4, abs(s) / 25); on { _ = send(rollStep(w, s, sec)) }; if !pause(sec + 0.35) { return .stopped }
            let left = abs(wrapDeg(target - lean())); if left < best - 3 || left < 3 { best = left; bad = 0 } else { bad += 1 }
            if bad > 2 { on { note(String(format: "by angle: got %.0f deg, %.0f to go, gimbal says roll %.1f", wrapDeg(pose.lean - from), left, angles?.roll ?? 0)) }; if left < 12 { on { stance = Stance(target, w) }; return .there }; return .stuck }
        }
        return .stuck
    }
    private func twist(_ target: Double) -> End {   // in FPV mode the phone may roll with the handle
        guard on({ fresh }) else { return .none }; on { _ = send(Packets.setMode(1)) }; if !pause(0.9) { return .stopped }; let mode = on { angles?.mode ?? "?" }; on { note("asked for FPV mode: now \(mode)") }
        func back() { on { _ = send(Packets.setMode(0)) } }; if mode != "FPV" { back(); return .none }
        on { say("One more idea. Slowly twist the whole handle a quarter turn counterclockwise.") }; let from = lean(), end = now + 15
        while now < end { if !pause(0.05) { back(); return .stopped }; if abs(wrapDeg(target - lean())) < 8 { if !pause(1.5) { back(); return .stopped }; if abs(wrapDeg(target - lean())) < 12 { on { note("the phone turned with the handle"); stance = Stance(target, RollWay(kind: "twist")) }; return .there } } }
        on { note(String(format: "twisted: leaned %.0f deg", wrapDeg(pose.lean - from))) }; back(); return .none
    }
    func goHorizontal() {
        guard let s = stance, !turning else { return }; if recording { return say("Stop recording first.") }; stop("Turning back. Tap the screen to stop."); levelling = nil; home = nil; turning = true; stopTry = false; show()
        steps.async { var r = End.there; switch s.way.kind { case "twist": self.on { _ = self.send(Packets.setMode(0)) }; self.wait(0.9); case "speed": r = self.turnTo(s.back, s.way); default: r = self.stepTo(s.back, s.way) }
            self.on { self.stance = nil; self.turning = false; self.hold = nil; self.apply(); self.say(r == .there ? "Horizontal. " + self.ready : "Turned off. If the phone isn't level, press the power button twice quickly.") } }
    }

    // MARK: learning the gimbal's buttons
    private var finder: ButtonFinder?, trial: [String: Int]?
    func learnButtons() {
        guard link?.connected == true, finder == nil, trial == nil, !turning, !checking else { return say("Connect the gimbal first.") }; stop("Hold still. Don't touch any gimbal button…"); settings.keys = [:]; muted = []; finder = ButtonFinder(); show()
        steps.async { [self] in
            wait(3.5); var keys: [String: LearnedButton] = [:]
            for (key, text) in [("record", "Press the RECORD button"), ("up", "Push the zoom slider UP"), ("down", "Push the zoom slider DOWN")] {
                on { finder = finder?.next(); say("\(text) 3 times, about one second apart.") }; wait(7.5); on { let b = finder?.result(); note("\(key): \(b.map { "\($0)" } ?? "nothing"); heard \(finder?.heard ?? "-")"); if let b, !keys.values.contains(b) { keys[key] = b } }
            }
            on { finder = nil; if !keys.isEmpty { settings.keys = keys; trial = [:]; pressedAt = [:]; say("Now swing the gimbal around gently. Don't touch its buttons…") } }
            if !keys.isEmpty { wait(6); on { for (k, n) in trial ?? [:] where keys[k] != nil { keys[k] = nil; note("\(k) dropped: fired \(n) times by itself") }; trial = nil; settings.keys = keys } }
            let names = ["record": "record button", "up": "slider up", "down": "slider down"]; on { say(keys.isEmpty ? "The gimbal didn't report those buttons. The record button may still work as a volume key: try it." : "Got it: " + ["record", "up", "down"].filter { keys[$0] != nil }.map { names[$0]! }.joined(separator: ", ") + ".") }
        }
    }

    func report(_ head: [String]) -> String {
        func hex(_ p: [UInt8]) -> String { p.prefix(40).map { String(format: "%02x", $0) }.joined() }; let e = JSONEncoder(); e.outputFormatting = .sortedKeys
        var l = head; l.append("gimbal \(link?.connected == true ? "connected" : "not connected"), sent \(sent), failed \(failed), battery \(battery.map(String.init) ?? "?")")
        l.append("settings " + (String(data: (try? e.encode(settings)) ?? Data(), encoding: .utf8) ?? "?"))
        l.append(String(format: "picture %.0f ms old, look %.0f ms, view %.1f deg, quarter %d, lean %.0f, looking up %.0f", pictureAge * 1000, work * 1000, follower.hfov, quarter, pose.lean, pose.el)); l += log
        for r in rides { l.append("steering (s, right, up, turn, tilt, camera right, camera up): " + r.joined(separator: " | ")) }
        l.append("gimbal now: \(angles.map { "\($0)" } ?? "?") \(status.map { "\($0)" } ?? "?")")
        for (k, v) in kinds.sorted(by: { $0.key < $1.key }) { l.append("heard \(k) x\(v.n) last \(hex(v.last)) changes \(hex(v.moved))") }
        return l.joined(separator: "\n")
    }
}
