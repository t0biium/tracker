import AVFoundation
import CoreMotion
import SwiftUI
import XCTest
@testable import RiderTracker

final class RideTests: XCTestCase {
    static let detector = try! Detector(gpu: false)
    var e: Engine!, w: World!, records: [Bool] = []
    func begin(_ f: (World) -> Void = { _ in }) {
        e = Engine(); records = []; e.eye.find = { try Self.detector.find($0) }; w = World(e); f(w); e.link = w; w.onBytes = { [e] in e!.reader.feed($0) }
        e.record = { [unowned self] on in records.append(on); e.q.async { self.e.recordingChanged(on) } }; e.start(); e.q.sync { e.cameraReady(view: 65, "simulated camera") }; wait(1.2)
    }
    override func tearDown() { w?.end(); w = nil; e = nil }
    func wait(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
    var message: String { e.q.sync { e.screen.message } }
    @discardableResult func until(_ s: Double, _ what: String, _ f: @escaping () -> Bool) -> Bool { let end = Date().addingTimeInterval(s); while Date() < end { if f() { return true }; wait(0.05) }; XCTFail("waited for: \(what). Screen says: \(message)"); return false }
    func out(_ s: String) { print(">> " + s) }
    func press(_ f: @escaping (Bool) -> Void) { f(true); wait(0.22); f(false) }

    func testDirectionsThenFollowing() {
        for (name, setup) in [("normal", { (_: World) in }), ("both reversed", { $0.dirYaw = -1; $0.dirPitch = -1 }), ("commands swapped", { $0.swapped = true }), ("clip-on lens, upright phone", { $0.seesDegrees = 83; $0.lean = 0 })] as [(String, (World) -> Void)] {
            begin(setup); e.q.async { self.e.checkDirections() }; guard until(20, "directions set", { self.message.hasPrefix("Directions set") }) else { out(e.q.sync { e.log.joined(separator: "\n>>    ") }); return }
            let d = e.q.sync { e.settings.normal }, k = e.q.sync { e.settings.lensFactor["wide"] ?? 1 }
            XCTAssertEqual(d.reversePan, name == "both reversed"); XCTAssertEqual(d.reverseTilt, name == "both reversed"); XCTAssertEqual(d.panBy, name == "commands swapped" ? "pitch" : "yaw"); XCTAssertEqual(k, w.seesDegrees / 65, accuracy: 0.1)
            let a = w.az, b = w.el, t0 = CACurrentMediaTime() - w.start; w.rider = { t in (a + 3 + 14 * sin((t - t0) * 0.8), b + 1) }; wait(0.6); e.q.async { self.e.follow() }; until(6, "following") { self.e.q.sync { self.e.follower.target != nil } }; wait(8)
            let r = w.error(last: 6); out(String(format: "%@: typical %.1f, worst %.1f deg off; lens x%.2f; %@", name, r.typical, r.worst, k, e.q.sync { e.log.filter { $0.contains("answers after") }.joined(separator: " / ") })); XCTAssertLessThan(r.typical, 7)
            let el = w.el; e.q.async { self.e.stop() }; wait(0.5); XCTAssertNil(e.q.sync { e.follower.target }); _ = el; w.end()
        }
    }
    func testFollowsOnlyWhenAsked() {
        begin(); wait(3); XCTAssertNil(e.q.sync { e.follower.target }, "nobody asked for it"); XCTAssertFalse(e.q.sync { e.follower.seen.isEmpty })
        w.hidden = true; wait(1.5); e.q.async { self.e.go() }; until(5, "recording only") { self.message.contains("not following") }; w.hidden = false; wait(3); XCTAssertNil(e.q.sync { e.follower.target }, "must not start later by itself"); XCTAssertEqual(records, [true])
        e.q.async { self.e.go() }; wait(0.5); XCTAssertEqual(records, [true, false])
        e.q.async { self.e.go() }; until(5, "both") { self.e.q.sync { self.e.follower.target != nil } }; XCTAssertEqual(records, [true, false, true])
    }
    func testButtons() {
        begin(); e.q.async { self.e.learnButtons() }; until(6, "record") { self.message.contains("RECORD") }; for _ in 0..<3 { wait(0.9); press { self.w.button = $0 } }
        until(8, "up") { self.message.contains("UP") }; for _ in 0..<3 { wait(0.9); press { self.w.slider = $0 ? 1 : 0xff } }; until(8, "down") { self.message.contains("DOWN") }; for _ in 0..<3 { wait(0.9); press { self.w.slider = $0 ? 2 : 0xff } }
        until(20, "learned") { self.message.hasPrefix("Got it") }; out(message); XCTAssertEqual(e.q.sync { Set(e.settings.keys.keys) }, ["record", "up", "down"]); wait(0.8)
        press { self.w.button = $0 }; until(5, "the record button starts both") { self.records == [true] && self.e.q.sync { self.e.follower.target != nil } }; press { self.w.slider = $0 ? 1 : 0xff }; wait(1); out("slider: " + message); press { self.w.button = $0 }; wait(0.6); XCTAssertEqual(records, [true, false])
        for _ in 0..<10 { press { self.w.slider = $0 ? 1 : 0xff }; wait(0.75) }; XCTAssertTrue(e.q.sync { e.settings.keys["up"] == nil }, "a button that fires for ever is switched off")
    }
    func testVerticalPosition() {
        for (k, want) in [(World.Roll.speed, true), (.angle, true), (.sag, true), (.twist, true), (.none, false)] {
            begin { $0.roll = k }; e.q.async { self.e.goVertical(first: true) }; until(75, "an end") { let m = self.message; return m.hasPrefix("Vertical.") || m.contains("Copy the report") }
            let l = w.lean; out("\(k): \(message) lean \(Int(l.rounded())), commands \(Set(w.options).sorted())"); XCTAssertEqual(message.hasPrefix("Vertical."), want); if !want { XCTAssertEqual(l, 90, accuracy: 3); w.end(); continue }
            XCTAssertEqual(l, 180, accuracy: 9); wait(1); XCTAssertEqual(e.q.sync { e.quarter }, 1); e.q.async { self.e.checkDirections() }; until(20, "directions") { self.message.hasPrefix("Directions set") }
            let a = w.az, b = w.el; w.rider = { _ in (a + 6, b) }; wait(0.6); e.q.async { self.e.follow() }; wait(5); let r = w.error(last: 2); out(String(format: "   following %.1f deg off, lean %.0f", r.typical, w.lean)); XCTAssertLessThan(r.typical, 5); e.q.async { self.e.stop() }; wait(1)
            e.q.async { self.e.goHorizontal() }; until(30, "back") { self.message.hasPrefix("Horizontal") }; XCTAssertEqual(w.lean, 90, accuracy: 9); w.end()
        }
    }
    func testTapStopsTheTurn() {
        begin { $0.roll = .speed }; e.q.async { self.e.goVertical(first: true) }; until(30, "turning") { self.w.lean > 110 }; e.q.async { self.e.touchedScreen() }; until(3, "stopped") { self.message == "Stopped." }; wait(0.4); let l = w.lean; wait(1); XCTAssertEqual(w.lean, l, accuracy: 1.5)
    }
    func testEveryWayRound() {               // the same person must be found at the same place, however the phone is held
        for (lean, q) in [(0.0, 3), (90, 0), (180, 1), (-90, 2)] {
            begin { $0.lean = lean; $0.rider = { _ in (7, 4) }; $0.seesDegrees = 65 }; until(5, "quarter") { self.e.q.sync { self.e.quarter == q } }; wait(1.5)
            let (b, W, H) = e.q.sync { (e.follower.clear(), e.screen.wide ? 1280.0 : 720, e.screen.wide ? 720.0 : 1280) }; guard let b else { XCTFail("not found, quarter \(q)"); continue }
            let px = 1280 / 65.0; XCTAssertEqual(b.mx, 0.5 + 7 * px / W, accuracy: 0.06, "quarter \(q)"); XCTAssertEqual(b.my, 0.5 - 4 * px / H, accuracy: 0.08, "quarter \(q)")
            let s = Place.screen(CGPoint(x: b.mx, y: b.my), q), u = Place.upright(s, q); XCTAssertEqual(u.x, b.mx, accuracy: 1e-9); XCTAssertEqual(u.y, b.my, accuracy: 1e-9); w.end()
        }
    }
    func testOldSettings() throws {
        var s = Settings(); s.gain = 2.1; s.normal.checked = true; s.normal.pan = AxisSetup(lag: 0.1, motor: 0.2, scale: 1.1); var d = try JSONSerialization.jsonObject(with: JSONEncoder().encode(s)) as! [String: Any]
        d["autoVertical"] = nil; d["quality"] = "8k"; d["something"] = 4; let l = Settings.load(try JSONSerialization.data(withJSONObject: d)); XCTAssertEqual(l.gain, 2.1); XCTAssertEqual(l.normal, s.normal); XCTAssertEqual(l.quality, .uhd30); XCTAssertEqual(Settings.load(Data([1, 2])), Settings())
    }
    func testMotionSensor() {
        let d = 20.0 * .pi / 180, x = (cos(0.5), -sin(0.5), 0.0), f = (sin(0.5) * cos(d), cos(0.5) * cos(d), sin(d)), z = (-f.0, -f.1, -f.2), y = (z.1 * x.2 - z.2 * x.1, z.2 * x.0 - z.0 * x.2, z.0 * x.1 - z.1 * x.0), g = CMAccel(-x.2, -y.2, -z.2)
        for flip in [false, true] {
            let r = flip ? matrix((x.0, y.0, z.0), (x.1, y.1, z.1), (x.2, y.2, z.2)) : matrix(x, y, z), (a, up) = Motion.read(r, gravity: g), p = Pose(); p.add(forward: a, up: up, t: 1)
            XCTAssertEqual(p.el, 20, accuracy: 0.01); XCTAssertEqual(p.at(1, tilt: false), 0.5 * 180 / .pi, accuracy: 0.01); XCTAssertEqual(p.lean, 0, accuracy: 0.01)
        }
    }
    func testVerticalCut() async throws {
        for turned in [false, true] {
            let u = URL(fileURLWithPath: NSTemporaryDirectory() + "wide\(turned).mov"), o = URL(fileURLWithPath: NSTemporaryDirectory() + "tall\(turned).mp4"), x: (Double) -> Double = { 0.5 + 0.28 * sin($0 * 1.5) }
            try await Self.film(u, x, turned: turned); let path = stride(from: 0.0, to: 3, by: 0.07).map { t in ((t * 100).rounded() / 100, Optional(x(t))) }
            let info = try await TallClip.make(from: u, to: o, middle: { TallClip.smooth(path, length: $0) }) { _ in }; out(info); let a = AVURLAsset(url: o), tr = try await a.loadTracks(withMediaType: .video)[0], size = try await tr.load(.naturalSize); XCTAssertEqual(size, CGSize(width: 1080, height: 1920))
            let g = AVAssetImageGenerator(asset: a); g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = .zero; var worst = 0.0
            for t in [0.4, 1.0, 1.7, 2.4] { let c = try await g.image(at: CMTime(seconds: t, preferredTimescale: 600)).image; worst = max(worst, abs(Self.bar(c) - 0.5)) }; out(String(format: "rider at most %.3f of the width from the middle", worst)); XCTAssertLessThan(worst, 0.09)
        }
    }
    @MainActor func testScreens() throws {
        let dir = URL(fileURLWithPath: "/tmp/shots"); try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true); let m = AppModel()
        func shot(_ n: String, _ wide: Bool, _ s: Screen, _ f: (() -> Void)? = nil) { m.screen = s; f?(); let v = ZStack { Color(red: 0.62, green: 0.7, blue: 0.78); Controls(panel: .constant(nil), wide: wide) }.frame(width: wide ? 852 : 393, height: wide ? 393 : 852).environmentObject(m).environment(\.colorScheme, .dark); let r = ImageRenderer(content: v); r.scale = 2; if let d = r.uiImage?.pngData() { try? d.write(to: dir.appendingPathComponent(n + ".png")) } }
        var s = Screen(); s.message = "Ready. Connect the gimbal, or tap a person to try it on screen."; s.cameraOn = true; s.quarter = 0; s.wide = true; shot("1-start", true, s)
        s.connected = true; s.battery = 74; s.message = "Gimbal connected. Now tap Check directions once."; shot("2-connected", true, s); s.checked = true; s.hasRollWay = true; s.message = "Tap Follow for the person in the middle, or tap anyone."; shot("3-ready", true, s)
        shot("4-ready-upright", false, s) { m.clips = [Clip(file: "a.mov", made: Date(), seconds: 12, wide: true)] }; s.following = true; s.target = .init(x: 0.4, y: 0.3, w: 0.2, h: 0.5); s.checks = 28; s.message = "Recording and following."; shot("5-riding", true, s) { m.recordingSince = Date().addingTimeInterval(-7) }
    }

    // helpers
    typealias V3 = (Double, Double, Double)
    func matrix(_ a: V3, _ b: V3, _ c: V3) -> CMRotationMatrix { CMRotationMatrix(m11: a.0, m12: a.1, m13: a.2, m21: b.0, m22: b.1, m23: b.2, m31: c.0, m32: c.1, m33: c.2) }
    func CMAccel(_ x: Double, _ y: Double, _ z: Double) -> CMAcceleration { CMAcceleration(x: x, y: y, z: z) }
    static func film(_ u: URL, _ x: @escaping (Double) -> Double, turned: Bool) async throws {
        try? FileManager.default.removeItem(at: u); let w = try AVAssetWriter(url: u, fileType: .mov), i = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 3840, AVVideoHeightKey: 2160]), a = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: i, sourcePixelBufferAttributes: nil)
        if turned { i.transform = CGAffineTransform(rotationAngle: .pi).concatenating(CGAffineTransform(translationX: 3840, y: 2160)) }; w.add(i); w.startWriting(); w.startSession(atSourceTime: .zero); let ci = CIContext()
        for n in 0..<90 {
            let t = Double(n) / 30; var pb: CVPixelBuffer?; CVPixelBufferCreate(nil, 3840, 2160, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pb); let c = turned ? 1 - x(t) : x(t)
            ci.render(CIImage(color: .white).cropped(to: CGRect(x: c * 3840 - 60, y: 300, width: 120, height: 1500)).composited(over: CIImage(color: CIColor(red: 0.1, green: 0.2, blue: 0.3)).cropped(to: CGRect(x: 0, y: 0, width: 3840, height: 2160))), to: pb!)
            while !i.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }; a.append(pb!, withPresentationTime: CMTime(value: Int64(n), timescale: 30))
        }
        i.markAsFinished(); await w.finishWriting()
    }
    static func bar(_ c: CGImage) -> Double {  // middle of the white bar, 0…1
        var row = [UInt8](repeating: 0, count: 108 * 4); let g = CGContext(data: &row, width: 108, height: 1, bitsPerComponent: 8, bytesPerRow: 432, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!; g.draw(c, in: CGRect(x: 0, y: -96, width: 108, height: 192))
        var s = 0.0, n = 0.0; for i in 0..<108 where row[i * 4] > 150 { s += Double(i) + 0.5; n += 1 }; return n > 0 ? s / n / 108 : -9
    }
}
