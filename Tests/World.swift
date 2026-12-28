import CoreImage
import UIKit
import XCTest
@testable import RiderTracker

/// A simulated ride: a gimbal that answers late and softly, a motion sensor, and a camera that sees a person in front of a textured wall
final class World: GimbalLink {
    enum Roll { case none, speed, angle, sag, twist }
    let engine: Engine, start = CACurrentMediaTime()
    var az = 0.0, el = 0.0, lean = 90.0, rider: (Double) -> (Double, Double) = { _ in (4, 0) }, hidden = false, dirYaw = 1.0, dirPitch = 1.0, roll = Roll.none, seesDegrees = 65.0, swapped = false, quiet = false, slow = 1.0
    var button = false, ghost = false, slider: UInt8 = 0xff, limit = false
    private(set) var off: [(t: Double, err: Double)] = [], commands = 0, options: [UInt8] = [], mode: UInt8 = 0x80
    private var v = (yaw: 0.0, pitch: 0.0, roll: 0.0), w = (yaw: 0.0, pitch: 0.0, roll: 0.0), until = 0.0, goal: Double?, handle = 0.0, busy = false, tick = 0
    private let work = DispatchQueue(label: "world", qos: .userInitiated), ci = CIContext(options: [.workingColorSpace: NSNull()]), wall: CIImage, person: CIImage
    private var timer: DispatchSourceTimer?, isOn = true, last = CACurrentMediaTime()
    static let px = 1280.0
    init(_ e: Engine) {
        engine = e
        let f = UIGraphicsImageRendererFormat(); f.scale = 1; var s: UInt64 = 7; func r() -> Double { s = s &* 6364136223846793005 &+ 1442695040888963407; return Double(s >> 33) / Double(UInt64(1) << 31) }
        wall = CIImage(image: UIGraphicsImageRenderer(size: CGSize(width: 2560, height: 1440), format: f).image { c in
            UIColor(white: 0.72, alpha: 1).setFill(); c.fill(CGRect(x: 0, y: 0, width: 2560, height: 1440))
            for _ in 0..<900 { UIColor(red: 0.45 + 0.5 * r(), green: 0.5 + 0.45 * r(), blue: 0.55 + 0.4 * r(), alpha: 1).setFill(); c.fill(CGRect(x: r() * 2560, y: r() * 1440, width: 8 + 70 * r(), height: 8 + 50 * r())) }
        })!
        person = CIImage(image: UIImage(contentsOfFile: Bundle(for: World.self).path(forResource: "person", ofType: "png")!)!)!
        let t = DispatchSource.makeTimerSource(queue: work); t.schedule(deadline: .now(), repeating: .milliseconds(10)); t.setEventHandler { [weak self] in self?.step() }; t.resume(); timer = t
    }
    func end() { timer?.cancel(); isOn = false }
    // the gimbal
    var connected: Bool { isOn }
    var onBytes: (([UInt8]) -> Void)?, onState: ((String?) -> Void)?
    func connect() {}
    func disconnect() { isOn = false }
    func send(_ m: [UInt8]) -> Bool {
        work.asyncAfter(deadline: .now() + 0.07) { [self] in
            commands += 1; func n(_ i: Int) -> Double { Double(Int16(bitPattern: UInt16(m[i]) | UInt16(m[i + 1]) << 8)) / 10 }
            switch m[10] {
            case 0x0c: v = (n(11), n(15), n(13)); if swapped { v = (n(15), n(11), n(13)) }; until = CACurrentMediaTime() + Double(m[18]) / 10
            case 0x14: options.append(m[17]); if m[17] & 4 == 0, m[17] & 1 == 0, roll == .angle || roll == .sag { goal = (goal ?? lean) - n(13) }
            case 0x4c: mode = [0, 0x40, 0x80][Int(m[11])]; if mode == 0x40 && roll != .twist { mode = 0 }
            default: break
            }
        }
        return true
    }
    private func step() {
        let t = CACurrentMediaTime(), dt = min(0.05, t - last); last = t; tick += 1; let c = t < until ? v : (yaw: 0.0, pitch: 0.0, roll: 0.0), k = min(1, dt / 0.08)
        w.yaw += (c.yaw - w.yaw) * k; w.pitch += (c.pitch - w.pitch) * k; w.roll += (c.roll - w.roll) * k
        az += w.yaw * dirYaw * dt; el = max(-50, min(50, el + w.pitch * dirPitch * dt)); if roll == .speed { lean -= w.roll * dt }
        if let goal { lean += max(-40, min(40, (goal - lean) * 6)) * dt; if roll == .sag { self.goal! -= (goal - 90) * 0.08 * dt } }
        if roll == .twist { if mode == 0x40 { handle = min(90, handle + 20 * dt) } else { handle = 0 }; lean = 90 + handle }
        let d = Double.pi / 180, f = (x: sin(az * d) * cos(el * d), y: cos(az * d) * cos(el * d), z: sin(el * d)), up = (right: sin(lean * d) * cos(el * d), top: cos(lean * d) * cos(el * d)); engine.q.async { [engine] in engine.motion(f, up, t) }
        let r = rider(t - start); off.append((t, r.0 - az)); if off.count > 6000 { off.removeFirst(1000) }
        if tick % 5 == 0 && !quiet {
            func le(_ v: Double) -> [UInt8] { Packets.le16(v * 10) }; let a = le(el) + le(90 - lean) + le(az), b = ghost && abs(w.yaw) > 4
            let l = [Packets.message(0x05, a + [mode, 0, 0, 0, limit ? 0x24 : 0x20, 1]), Packets.message(0x57, [0, 4, 0, 4, (button ? 0x3f : 0x2f), UInt8(tick & 255)]), Packets.message(0x99, [slider, b ? 1 : 0]), Packets.message(0x27, [0, 0, 8, 0, 0])]; engine.q.async { [self] in l.forEach { onBytes?($0) } }
        }
        if tick % 3 == 0 && !busy { busy = true; let p = render(r), done = { [self] in work.async { self.busy = false } }; engine.q.async { [engine] in engine.picture(p, t); done() } }
    }
    /// What the camera chip sees: 1280 × 720, always sideways when the phone is upright
    func render(_ r: (Double, Double)) -> CVPixelBuffer {
        let q = ((3 + Int((lean / 90).rounded())) % 4 + 4) % 4, tall = q & 1 == 1, W = tall ? 720.0 : 1280.0, H = tall ? 1280.0 : 720.0, px = 1280 / seesDegrees
        var i = wall.transformed(by: CGAffineTransform(translationX: W / 2 - 1280 - az * px, y: H / 2 - 720 - el * px)).composited(over: CIImage(color: CIColor(red: 0.6, green: 0.65, blue: 0.7)).cropped(to: CGRect(x: 0, y: 0, width: W, height: H)))
        if !hidden { let h = 0.5 * 720, k = h / person.extent.height; i = person.transformed(by: CGAffineTransform(scaleX: k, y: k).concatenating(CGAffineTransform(translationX: W / 2 + (r.0 - az) * px - person.extent.width * k / 2, y: H / 2 + (r.1 - el) * px - h / 2))).composited(over: i) }
        // turn it the way the chip would see it: the world is rotated q quarter turns clockwise
        let t = CGAffineTransform(translationX: -W / 2, y: -H / 2).concatenating(CGAffineTransform(rotationAngle: -Double(q) * .pi / 2)).concatenating(CGAffineTransform(translationX: 640, y: 360))
        var pb: CVPixelBuffer?; CVPixelBufferCreate(nil, 1280, 720, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pb); ci.render(i.cropped(to: CGRect(x: 0, y: 0, width: W, height: H)).transformed(by: t), to: pb!, bounds: CGRect(x: 0, y: 0, width: 1280, height: 720), colorSpace: nil); return pb!
    }
    func error(last s: Double) -> (typical: Double, worst: Double) { let l = work.sync { off }, e = l.filter { $0.t > CACurrentMediaTime() - s }.map { abs($0.err) }.sorted(); return (e[e.count / 2], e[Int(Double(e.count - 1) * 0.95)]) }
}
