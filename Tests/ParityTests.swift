import XCTest
@testable import RiderTracker

/// The web page's own code produced parity.json. The app must give the same answers.
final class ParityTests: XCTestCase {
    static let all: [String: Any] = { let u = Bundle(for: ParityTests.self).url(forResource: "parity", withExtension: "json")!; return try! JSONSerialization.jsonObject(with: Data(contentsOf: u)) as! [String: Any] }()
    func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02x", $0) }.joined() }
    func bytes(_ s: String) -> [UInt8] { stride(from: 0, to: s.count, by: 2).map { i in let a = s.index(s.startIndex, offsetBy: i); return UInt8(s[a..<s.index(a, offsetBy: 2)], radix: 16)! } }

    func testPackets() {
        for q in Self.all["speeds"] as! [[Any]] { XCTAssertEqual(hex(Packets.speed(yaw: q[0] as! Double, pitch: q[1] as! Double, roll: (q[2] as! NSNumber).doubleValue)), q[3] as! String) }
        for q in Self.all["rolls"] as! [[Any]] { XCTAssertEqual(hex(Packets.turnRoll(q[0] as! Double, options: (q[1] as! NSNumber).uint8Value, seconds: q[2] as! Double)), q[3] as! String) }
        XCTAssertEqual([0, 1, 2].map { hex(Packets.setMode($0)) }, Self.all["modes"] as! [String])
    }
    func testReader() {
        var got: [String] = []; let r = MessageReader { k, p in got.append(k); XCTAssertNotNil(GimbalStatus(p)) }
        for h in Self.all["wire"] as! [String] { let b = bytes(h); r.feed([0x55, 1, 2]); r.feed(Array(b.prefix(7))); r.feed(Array(b.dropFirst(7))) }
        XCTAssertEqual(got, ["04:27", "04:27"])
        let a = GimbalAngles(bytes("c9025501c501800000002001"))!; XCTAssertEqual(a.tilt, 71.3, accuracy: 0.01); XCTAssertEqual(a.pan, 45.3, accuracy: 0.01); XCTAssertEqual(a.mode, "Follow")
    }
    func testMotorFit() {
        for f in Self.all["fits"] as! [[String: Any]] { let l = (f["l"] as! [[NSNumber]]).map { (t: $0[0].doubleValue, d: $0[1].doubleValue) }, want = (f["b"] as! [NSNumber]).map(\.doubleValue), b = fitMotor(l, speed: 25, half: 0.9)!
            XCTAssertEqual(b.lag, want[0], accuracy: 1e-6); XCTAssertEqual(b.motor, want[1], accuracy: 1e-6); XCTAssertEqual(b.scale, want[2], accuracy: 1e-6) }
    }
    func testButtonFinder() {
        let f = ButtonFinder(); var f2 = f
        func msg(_ on: Bool, _ i: Int) {
            let noise = UInt8((i * 37) & 255), angle = UInt8((i * 11) & 255), press: UInt8 = on ? 0x3f : 0x2f, near: UInt8 = on ? 1 : 0
            f2.add("04:57", [0, 4, 0, 4, press, noise]); f2.add("04:05", [angle, 0, near, 0, 0, 0, 0, 0, 0, 0, 0, 0])
        }
        for i in 0..<60 { msg(false, i) }
        f2 = f.next(); for i in 0..<120 { msg([20, 21, 50, 51, 52, 90].contains(i), i) }
        let b = f2.result(); XCTAssertEqual(b?.kind, "04:57"); XCTAssertEqual(b?.at, 4); XCTAssertTrue(b!.isPressed("04:57", [0, 4, 0, 4, 0x3f, 9])); XCTAssertFalse(b!.isPressed("04:57", [0, 4, 0, 4, 0x2f, 9]))
        f2 = f.next(); for i in 0..<120 { msg(false, i) }; XCTAssertNil(f2.result())
    }
    func testFollowing() {
        var worst = 0.0, looks = 0
        for (n, sc) in (Self.all["scenes"] as! [[String: Any]]).enumerated() {
            let eye = PaintedEye(w: (sc["W"] as! NSNumber).doubleValue, h: (sc["H"] as! NSNumber).doubleValue), f = Follower(), pose = Pose(), usePose = sc["pose"] as! Bool
            for a in [f.pan, f.tilt] { a.delay = 0.21; a.motor = 0.11; a.scale = 1.08 }
            if usePose { f.pose = pose; f.usePose = true; f.pan.see = 0.05; f.tilt.see = 0.05 }
            var pt = 9.0; let frames = sc["frames"] as! [[String: Any]], want = sc["out"] as! [[Any]]
            for (i, fr) in frames.enumerated() {
                let t = (fr["t"] as! NSNumber).doubleValue; eye.set(fr["p"] as! [[Any]])
                while pt < t { pt = ((pt + 0.01) * 1e4).rounded() / 1e4; let az: Double = 12 * sin(pt * 0.8), el: Double = -5 + 4 * sin(pt * 0.5); pose.note(pt, az, el) }
                if i == 6, let q = eye.people.first { f.select((q.x + q.w / 2) / eye.width, (q.y + q.h / 2) / eye.height) }
                if i == 200, let b = f.neighbour(eye, 1) { f.select(b.mx, b.my) }
                let e = f.frame(eye, t), T = f.target, o = want[i]; func d(_ k: Int) -> Double { (o[k] as! NSNumber).doubleValue }
                XCTAssertEqual(e.rawValue, o[0] as! String, "scene \(n) look \(i)"); looks += 1
                var mine: [Double] = [f.out.yaw, f.out.pitch]; mine.append(T?.x ?? -1); mine.append(T?.y ?? -1); mine.append(T?.size ?? -1); mine.append(T?.lostFor ?? -1); mine.append(Double(f.seen.count)); mine.append(f.clear()?.x ?? -1)
                for k in 0..<8 { let off = abs(mine[k] - d(k + 1)); worst = max(worst, off); if off > 1e-4 { XCTFail("scene \(n) look \(i) value \(k): \(mine[k]) instead of \(d(k + 1))"); return } }
            }
        }
        print(">> same as the page in \(looks) looks, largest difference \(worst)")
    }
}
final class PaintedEye: Eye {
    struct P { var x, y, w, h, score: Double, top, low: [UInt8] }
    let width, height: Double; var people: [P] = [], px = [UInt8](repeating: 190, count: lookSize * lookSize * 4)
    init(w: Double, h: Double) { width = w; height = h }
    func set(_ l: [[Any]]) { people = l.map { q in func n(_ i: Int) -> Double { (q[i] as! NSNumber).doubleValue }; func c(_ i: Int) -> [UInt8] { (q[i] as! [NSNumber]).map(\.uint8Value) }; return P(x: n(0), y: n(1), w: n(2), h: n(3), score: n(4), top: c(5), low: c(6)) } }
    func look(x: Double, y: Double, w: Double, h: Double) -> [RawBox] {
        let L = Double(lookSize); px.withUnsafeMutableBufferPointer { b in
            b.update(repeating: 190)
            for q in people { func a(_ v: Double) -> Int { Int(min(L, max(0, (v - 0.5).rounded(.up)))) }
                let x0 = a((q.x - x) * L / w), x1 = a((q.x + q.w - x) * L / w), y0 = a((q.y - y) * L / h), y1 = a((q.y + q.h - y) * L / h), ym = a((q.y + q.h / 2 - y) * L / h)
                for r in y0..<max(y0, y1) { let c = r < ym ? q.top : q.low; for k in x0..<max(x0, x1) { let o = 4 * (r * lookSize + k); b[o] = c[0]; b[o + 1] = c[1]; b[o + 2] = c[2] } } }
        }
        return people.filter { let cx = $0.x + $0.w / 2, cy = $0.y + $0.h / 2; return cx > x && cx < x + w && cy > y && cy < y + h }.map { RawBox(x: ($0.x - x) / w, y: ($0.y - y) / h, w: $0.w / w, h: $0.h / h, score: $0.score) }
    }
    func withPixels(_ f: (UnsafePointer<UInt8>, Int, Int, Int, Int) -> Void) { px.withUnsafeBufferPointer { f($0.baseAddress!, lookSize * 4, 0, 1, 2) } }
}
