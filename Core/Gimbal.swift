import Foundation

func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double { max(lo, min(hi, v)) }
func wrapDeg(_ d: Double) -> Double { var x = (d + 180).truncatingRemainder(dividingBy: 360); if x < 0 { x += 360 }; return x - 180 }
func roundJS(_ v: Double) -> Double { (v + 0.5).rounded(.down) }

/// Messages to and from the DJI Osmo Mobile 2. The same rules as on the web page, checked against it in the tests.
enum Packets {
    static let maxSpeed = 110.0                 // degrees per second; the gimbal itself is rated for 120
    static func crc16(_ bytes: [UInt8], _ start: UInt16 = 0xdf0c) -> UInt16 {
        var c = start
        for b in bytes { c ^= UInt16(b); for _ in 0..<8 { c = c & 1 == 1 ? (c >> 1) ^ 0x8408 : c >> 1 } }
        return c
    }
    static func crc8(_ bytes: [UInt8]) -> UInt8 {
        var c: UInt8 = 0x77
        for b in bytes { c ^= b; for _ in 0..<8 { c = c & 1 == 1 ? (c >> 1) ^ 0x8c : c >> 1 } }
        return c
    }
    static func le16(_ v: Double) -> [UInt8] { let n = Int(roundJS(v)) & 0xffff; return [UInt8(n & 255), UInt8(n >> 8)] }
    static func speed(yaw: Double, pitch: Double, tenths: UInt8 = 3, roll: Double = 0) -> [UInt8] {
        func i(_ v: Double) -> [UInt8] { le16((v.isFinite ? clamp(v, -maxSpeed, maxSpeed) : 0) * 10) }
        let body: [UInt8] = [0x02, 0x04, 0x01, 0x00, 0x00, 0x04, 0x0c] + i(yaw) + i(roll) + i(pitch) + [0x80, tenths], c = crc16(body)
        return [0x55, 0x15, 0x04, 0xa9] + body + [UInt8(c & 255), UInt8(c >> 8)]
    }
    static func message(_ command: UInt8, _ payload: [UInt8]) -> [UInt8] {
        let n = 13 + payload.count, head: [UInt8] = [0x55, UInt8(n & 255), UInt8(0x04 | n >> 8)]
        let all = head + [crc8(head), 0x02, 0x04, 0x01, 0x00, 0x00, 0x04, command] + payload, c = crc16(all, 0x3692)
        return all + [UInt8(c & 255), UInt8(c >> 8)]
    }
    /// Option bits (from DJI's own developer kit): 1 absolute angle, 2 leave yaw alone, 4 leave roll alone, 8 leave pitch alone
    static func turnRoll(_ deg: Double, options: UInt8, seconds: Double) -> [UInt8] {
        message(0x14, [0, 0] + le16(deg * 10) + [0, 0, options, UInt8(clamp(roundJS(seconds * 10), 1, 255))])
    }
    static func setMode(_ m: UInt8) -> [UInt8] { message(0x4c, [m, 0]) }
}

struct GimbalAngles: Equatable {
    var tilt = 0.0, roll = 0.0, pan = 0.0, mode = "?", limitTilt = false, limitRoll = false, limitPan = false, stuck = false, single = false, double = false, triple = false
    init?(_ p: [UInt8]) {                       // message 04:05, about 10 times a second
        guard p.count >= 12 else { return nil }
        func a(_ i: Int) -> Double { Double(Int16(bitPattern: UInt16(p[i]) | UInt16(p[i + 1]) << 8)) / 10 }
        tilt = a(0); roll = a(2); pan = a(4); mode = ["Free", "FPV", "Follow", "?"][Int(p[6] >> 6)]
        limitTilt = p[10] & 1 != 0; limitRoll = p[10] & 2 != 0; limitPan = p[10] & 4 != 0; stuck = p[10] & 0x40 != 0
        single = p[11] & 0x80 != 0; double = p[11] & 0x20 != 0; triple = p[11] & 0x40 != 0
    }
    var summary: String { ([mode] + [limitTilt ? "limit tilt" : "", limitRoll ? "limit roll" : "", limitPan ? "limit pan" : "", stuck ? "stuck" : "", single ? "single press" : "", double ? "double press" : "", triple ? "triple press" : ""].filter { !$0.isEmpty }).joined(separator: ", ") }
}
struct GimbalStatus: Equatable {
    var motorsOff = false, forward = false, portrait = false, upright = false, phoneOut = false, balance = 0, asleep = false
    init?(_ p: [UInt8]) {                       // message 04:27, about once a second
        guard p.count >= 5 else { return nil }
        motorsOff = p[1] & 4 != 0; forward = p[2] & 8 != 0; portrait = p[2] & 16 != 0; upright = p[2] & 4 != 0; phoneOut = p[3] & 1 != 0; balance = Int(p[3] >> 1 & 3); asleep = p[4] & 1 != 0
    }
}

/// 0x55 | length (10 bits) + version | crc8 | from | to | number (2) | type | set | command | payload | crc16.
/// Messages arrive cut into pieces: collect the bytes and take out whole, undamaged ones.
final class MessageReader {
    private var buf: [UInt8] = []
    let onMessage: (String, [UInt8]) -> Void
    init(_ f: @escaping (String, [UInt8]) -> Void) { onMessage = f }
    func feed(_ data: [UInt8]) {
        buf += data
        while buf.count >= 13 {
            let n = Int(buf[1]) | Int(buf[2] & 3) << 8
            if buf[0] != 0x55 || n < 13 || n > 300 { buf.removeFirst(); continue }
            if buf.count < n { break }
            let c = Packets.crc16(Array(buf[0..<(n - 2)]), 0x3692)
            if UInt8(c & 255) != buf[n - 2] || UInt8(c >> 8) != buf[n - 1] { buf.removeFirst(); continue }
            let m = Array(buf[0..<n]); buf.removeFirst(n)
            onMessage(String(format: "%02x:%02x", m[9], m[10]), Array(m[11..<(n - 2)]))
        }
        if buf.count > 600 { buf = [] }
    }
}

struct LearnedButton: Codable, Equatable { var kind: String; var at: Int; var base: UInt8; var mask: UInt8; var value: UInt8
    func isPressed(_ k: String, _ p: [UInt8]) -> Bool { k == kind && at < p.count && (p[at] ^ base) & mask == value }
}
/// Finds a button without knowing the message format: note what is steady while nobody touches it,
/// then look for the one bit that comes and goes exactly three times.
final class ButtonFinder {
    static let notButtons: Set<String> = ["04:05", "04:27", "04:24", "05:06", "00:f1"]   // angles, warnings, settings and battery change all the time
    private final class Rest { let first: [UInt8]; var moved: [UInt8]; init(_ p: [UInt8]) { first = p; moved = p.map { _ in 0 } } }
    private final class Kind { var rises: [[Int]], was: [UInt8], vals: [Int]; init(_ n: Int) { rises = Array(repeating: Array(repeating: 0, count: 8), count: n); was = Array(repeating: 0, count: n); vals = Array(repeating: 0, count: n) } }
    private var rest: [String: Rest] = [:], kinds: [String: Kind] = [:], diary: [String: [String: Int]] = [:]
    var pressing = false
    var heardAnything: Bool { !rest.isEmpty }
    func add(_ kind: String, _ p: [UInt8]) {
        if Self.notButtons.contains(kind) { return }
        if !pressing {
            if let r = rest[kind], r.first.count == p.count { for i in p.indices { r.moved[i] |= p[i] ^ r.first[i] } } else { rest[kind] = Rest(p) }
            return
        }
        guard let r = rest[kind], r.first.count == p.count else { return }
        let s = zip(p, r.moved).map { String(format: "%02x", $0 & ~$1) }.joined(); if diary[kind]?[s] != nil || (diary[kind]?.count ?? 0) < 8 { diary[kind, default: [:]][s, default: 0] += 1 }
        let k = kinds[kind] ?? Kind(p.count); kinds[kind] = k
        for i in p.indices {
            let d = (p[i] ^ r.first[i]) & ~r.moved[i]
            for b in 0..<8 where d >> b & 1 == 1 && k.was[i] >> b & 1 == 0 { k.rises[i][b] += 1 }
            k.was[i] = d; if d != 0 { k.vals[i] = k.vals[i] == 0 || k.vals[i] == Int(d) ? Int(d) : -1 }
        }
    }
    func next() -> ButtonFinder { let f = ButtonFinder(); f.rest = rest; f.pressing = true; return f }
    var heard: String { let l = diary.filter { $0.value.count > 1 }.map { k, v in k + " " + v.map { "\($0.key)x\($0.value)" }.joined(separator: " ") }; return l.isEmpty ? "nothing changed" : l.joined(separator: " | ") }
    func result() -> LearnedButton? {
        var best: (LearnedButton, Int)?
        for (kind, k) in kinds { guard let r = rest[kind] else { continue }
            let busy = k.rises.filter { $0.contains { $0 > 0 } }.count          // a message full of changes is movement, not a button
            for i in k.rises.indices { for b in 0..<8 where k.rises[i][b] == 3 && k.was[i] >> b & 1 == 0 && k.vals[i] > 0 && busy <= 3 && busy < (best?.1 ?? 99) {
                best = (LearnedButton(kind: kind, at: i, base: r.first[i], mask: ~r.moved[i], value: UInt8(k.vals[i])), busy) } }
        }
        return best?.0
    }
}
