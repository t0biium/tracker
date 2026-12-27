import Foundation

final class Box {                               // fractions of the upright frame; at…: the same box as a fraction of the last look
    var x, y, w, h, score: Double, t = 0.0, atX, atY, atW, atH: Double, hist: [Float]?
    init(x: Double, y: Double, w: Double, h: Double, score: Double, at: (Double, Double, Double, Double) = (0, 0, 0, 0)) { self.x = x; self.y = y; self.w = w; self.h = h; self.score = score; (atX, atY, atW, atH) = at }
    var mx: Double { x + w / 2 }
    var my: Double { y + h / 2 }
}
struct RawBox { var x, y, w, h, score: Double }
struct Square { var cx, cy, side: Double }
/// Looks at a part of the current picture (in upright pixels), enlarged to look × look, and says where people are in it (fractions of that part)
protocol Eye: AnyObject {
    var width: Double { get }
    var height: Double { get }
    func look(x: Double, y: Double, w: Double, h: Double) -> [RawBox]
    /// red, green, blue of the last look at a pixel
    func withPixels(_ f: (UnsafePointer<UInt8>, _ rowBytes: Int, _ r: Int, _ g: Int, _ b: Int) -> Void)
}
let lookSize = 320

func colourSim(_ a: [Float]?, _ b: [Float]?) -> Double { guard let a, let b else { return 0.5 }; var s = 0.0; for i in a.indices { s += Double(min(a[i], b[i])) }; return s }
func overlap(_ a: Box, _ b: Box) -> Double { let w = min(a.x + a.w, b.x + b.w) - max(a.x, b.x), h = min(a.y + a.h, b.y + b.h) - max(a.y, b.y); return w > 0 && h > 0 ? w * h / min(a.w * a.h, b.w * b.h) : 0 }

/// Follows one person. Carried over from the web page (version 3.5) and checked against it, look by look, in the tests.
final class Follower {
    enum Event: String { case none = "", locked, nobody, lost, found, gone }
    static let lostAfter = 0.6, coastFor = 1.6, giveUp = 6.0
    final class Target { var x, y, w, h, size: Double, vx = 0.0, vy = 0.0, hist, first, now: [Float], usual = 0.85, lostFor = 0.0, company = -9.0, crossed = -9.0, votes = 0, miss = [0.1, 0.2], lift = 0.0, guess: [(Double, Double)?] = [nil, nil]
        init(x: Double, y: Double, w: Double, h: Double, size: Double, hist: [Float]) { self.x = x; self.y = y; self.w = w; self.h = h; self.size = size; self.hist = hist; first = hist; now = hist } }
    private final class Other { var x, y, size, t, beside, vx, vy: Double, n: Int, hist: [Float]; init(x: Double, y: Double, size: Double, t: Double, beside: Double, n: Int, hist: [Float]) { self.x = x; self.y = y; self.size = size; self.t = t; self.beside = beside; vx = 0; vy = 0; self.n = n; self.hist = hist } }
    var hfov = 65.0, gain = 1.5, useTilt = true, steering = true, pose: Pose?, usePose = false
    let pan = Axis(), tilt = Axis()
    private(set) var out = (yaw: 0.0, pitch: 0.0), target: Target?, want: (x: Double, y: Double, tries: Int)?, seen: [Box] = []
    private var sights: [Box] = [], others: [Other] = [], last: Double?, turn = 0, maybe: (x: Double, y: Double, t: Double, n: Int)?

    func stop() { target = nil; want = nil; pan.reset(); tilt.reset(); out = (0, 0) }
    func select(_ x: Double, _ y: Double) { stop(); want = (x, y, 0) }
    func forgetSeen() { seen = []; sights = [] }
    /// The person nearest the middle of the picture
    func middle(within: Double = 1) -> Box? {
        var best: Box?, bd = within
        for b in seen { let d = max(abs(b.mx - 0.5), abs(b.my - 0.5) * 0.8) - 0.15 * min(1, b.score) - 0.2 * max(b.w, b.h); if d < bd { bd = d; best = b } }
        return best
    }
    /// The same, but only somebody who is clearly a person: seen at least twice within the last second, and well at least once
    func clear(within: Double = 1) -> Box? { guard let b = middle(within: within) else { return nil }; let s = sights.filter { overlap($0, b) > 0.3 }; return s.count > 1 && s.contains { $0.score >= 0.5 } ? b : nil }
    /// The next person to the right (1) or left (-1) of the one being followed
    func neighbour(_ eye: Eye, _ dir: Double) -> Box? {
        guard let T = target else { return nil }; let W = eye.width, H = eye.height, wide = W >= H, short = min(W, H), me = Box(x: T.x - T.w / 2, y: T.y - T.h / 2, w: T.w, h: T.h, score: 1); var all: [Box] = []
        for far in [nil, 0.0, 1.0] as [Double?] { for b in scan(eye, far.map { Square(cx: wide ? $0 * W : W / 2, cy: wide ? H / 2 : $0 * H, side: short) }) where b.score >= 0.35 && overlap(b, me) < 0.3 && !all.contains(where: { overlap($0, b) > 0.4 }) { all.append(b) } }
        var best: Box?, bd = Double.infinity
        for b in all { let dx = (b.mx - T.x) * W * dir, d = dx + 0.4 * abs(b.my - T.y) * H; if dx > 0.25 * T.w * W && d < bd { bd = d; best = b } }
        return best
    }
    private func scan(_ eye: Eye, _ sq: Square?) -> [Box] {
        let W = eye.width, H = eye.height; var x = 0.0, y = 0.0, w = W, h = H
        if let sq { let s = min(sq.side, W, H); x = clamp(sq.cx - s / 2, 0, W - s); y = clamp(sq.cy - s / 2, 0, H - s); w = s; h = s }
        return eye.look(x: x, y: y, w: w, h: h).map { b in Box(x: (x + b.x * w) / W, y: (y + b.y * h) / H, w: b.w * w / W, h: b.h * h / H, score: b.score, at: (b.x, b.y, b.w, b.h)) }
    }
    private func colours(_ eye: Eye, _ b: Box) -> [Float] {  // clothing colours: top half and bottom half separately
        let L = Double(lookSize), cw = max(0.2, b.atW * 0.56 * L / 12), ch = max(0.2, b.atH * 0.8 * L / 16), x0 = (b.atX + b.atW * 0.22) * L, y0 = (b.atY + b.atH * 0.1) * L
        let nx = Int(clamp(roundJS(cw), 1, 4)), ny = Int(clamp(roundJS(ch), 1, 4)); var h = [Float](repeating: 0, count: 128)
        eye.withPixels { p, row, ro, go, bo in
            for i in 0..<192 {
                let col = i % 12, r_ = (i - col) / 12, off = i < 96 ? 0 : 64; var r = 0.0, g = 0.0, l = 0.0
                for v in 0..<ny { for u in 0..<nx {
                    let py = Int(clamp((y0 + (Double(r_) + (Double(v) + 0.5) / Double(ny)) * ch).rounded(.down), 0, L - 1)), px = Int(clamp((x0 + (Double(col) + (Double(u) + 0.5) / Double(nx)) * cw).rounded(.down), 0, L - 1)), o = py * row + 4 * px
                    r += Double(p[o + ro]); g += Double(p[o + go]); l += Double(p[o + bo])
                } }
                let c = [r, g, l].map { z -> (Double, Double) in let v = z / Double(nx * ny) / 85.1, f = v.rounded(.down); return (f, v - f) }
                for k in 0..<8 {                 // share each pixel between neighbouring colour bins, so a small change of light matters less
                    var w = 1.0 / 192, n = 0
                    for j in 0..<3 { let up = k >> j & 1; w *= up == 1 ? c[j].1 : 1 - c[j].1; n = n * 4 + min(3, Int(c[j].0) + up) }
                    h[off + n] = Float(Double(h[off + n]) + w)
                }
            }
        }
        return h
    }
    private func hist(_ eye: Eye, _ b: Box) -> [Float] { if let h = b.hist { return h }; let h = colours(eye, b); b.hist = h; return h }
    /// Drop faint boxes that touch a much clearer one: usually an arm, a board or a shadow of the same person
    private func whole(_ l: [Box]) -> [Box] { l.filter { b in !l.contains { $0.score > 0.35 && $0.score > 2 * b.score && overlap(b, $0) > 0.1 } } }

    private func pick(_ eye: Eye, _ boxes: [Box], _ t: Double) -> Box? {
        let T = target!, W = eye.width, H = eye.height, lost = T.lostFor; var best: Box?, far = false, bestScore = 0.45; let company = boxes.count > 1 || t - T.company < 6
        let reach = T.size * (0.9 + 1.6 * min(lost, 2)) + 0.12 * max(W, H) * min(lost, 2)
        for b in boxes {
            let x = b.mx, y = b.my, s = max(b.w * W, b.h * H), dist = hypot((x - T.x) * W, (y - T.y) * H); if dist > reach { continue }
            let size = min(s, T.size) / max(s, T.size); if size < (lost < 0.4 ? 0.5 : 0.35) { continue }
            let other = others.first { o in o.n > 3 && t - o.beside < 2 && hypot((x - o.x) * W, (y - o.y) * H) < 0.6 * max(o.size, s) && min(s, o.size) / max(s, o.size) > 0.5 }
            let bh = colours(eye, b); b.hist = bh; let col = max(colourSim(T.hist, bh), 0.95 * colourSim(T.first, bh), lost < 1 ? 0.92 * colourSim(T.now, bh) : 0) / T.usual
            // same place, same size, clearly a person, nobody else near, and hardly different from a moment ago: the light changed, not the person
            let same = lost < 0.25 && dist < 0.25 * T.size && size > 0.8 && b.score > 0.45 && t - T.crossed > 1 && colourSim(T.now, bh) > 0.55
            if let other, lost > 0 || dist > 0.5 * T.size, colourSim(other.hist, bh) > 0.95 * max(colourSim(T.hist, bh), colourSim(T.first, bh)) { continue }
            let jump = dist > 0.4 * T.size || size < 0.65, need = lost > Self.lostAfter ? 0.82 : lost > 0.15 || jump ? (company ? 0.72 : 0.55) : 0.45
            if (col < need && !same) || (lost > Self.lostAfter && b.score < 0.4) { continue }
            let wCol = boxes.count > 1 ? 0.55 : min(0.6, 0.3 + 0.3 * lost)
            let score = wCol * min(1, col) + (1 - wCol) * (0.55 * (1 - dist / reach) + 0.25 * size + 0.2 * min(1, b.score / 0.5))
            if score > bestScore { bestScore = score; best = b; far = false }
        }
        _ = far; maybe = nil; return best
    }
    /// After two people cross: does someone close by match the rider we were given clearly better, several times in a row?
    private func recheck(_ eye: Eye, _ boxes: [Box], _ m: Box?, _ t: Double) -> Box? {
        let T = target!, W = eye.width, H = eye.height; guard t - T.crossed <= 3, let m else { T.votes = 0; return m }
        var best: Box?, bl = colourSim(T.first, hist(eye, m)) + 0.12
        for b in boxes { let s = max(b.w * W, b.h * H), l = colourSim(T.first, hist(eye, b)); if b !== m && b.score > 0.3 && l > bl && s > 0.4 * T.size && hypot((b.mx - T.x) * W, (b.my - T.y) * H) < 3 * max(s, T.size) { bl = l; best = b } }
        T.votes = best != nil ? T.votes + 1 : max(0, T.votes - 1); if T.votes < 3 { return m }
        guard let best else { return m }
        T.votes = 0; T.hist = T.first; T.vx = 0; T.vy = 0; others = []; T.x = best.mx; T.y = best.my; T.w = best.w; T.h = best.h; T.size = max(T.w * W, T.h * H); return best
    }
    private func watchOthers(_ eye: Eye, _ boxes: [Box], _ m: Box?, _ t: Double, _ dt: Double) {   // remember where everyone else is
        let T = target!, W = eye.width, H = eye.height, sure = (m?.score ?? 0) > 0.3; if others.contains(where: { $0.n > 3 && t - $0.beside < 2 }) { T.company = t }
        for o in others { o.x += o.vx * dt; o.y += o.vy * dt }
        for b in boxes {
            if b === m || b.score < 0.2 || (m != nil && overlap(b, m!) > 0.15) { continue }
            let x = b.mx, y = b.my, size = max(b.w * W, b.h * H), bh = hist(eye, b)
            if let o = others.first(where: { o in o.t < t && hypot((x - o.x) * W, (y - o.y) * H) < 0.7 * max(o.size, size) && (m != nil || colourSim(o.hist, bh) > colourSim(T.hist, bh)) }) {
                let a = min(1, dt / 0.2); o.vx = clamp(o.vx + (x - o.x) / dt * a, -1.5, 1.5); o.vy = clamp(o.vy + (y - o.y) / dt * a, -1.5, 1.5); o.x = x; o.y = y; o.size = size; o.t = t; o.hist = bh; if sure { o.n += 1; o.beside = t }
            } else if sure { let o = Other(x: x, y: y, size: size, t: t, beside: t, n: 1, hist: bh); o.vx = T.vx; o.vy = T.vy; others.append(o) }   // while the rider is missing, a new face might be the rider
        }
        others = Array(others.filter { t - $0.t < 1.5 }.suffix(12))
    }
    private func lock(_ b: Box, _ eye: Eye) {
        target = Target(x: b.mx, y: b.my, w: b.w, h: b.h, size: max(b.w * eye.width, b.h * eye.height), hist: colours(eye, b)); maybe = nil; others = []
    }

    /// Call once per camera frame; t in seconds
    func frame(_ eye: Eye, _ t: Double) -> Event {
        let W = eye.width, H = eye.height, dt = last.map { clamp(t - $0, 0.001, 0.5) } ?? 0.033; last = t; turn += 1
        let short = min(W, H), wide = W >= H
        if want != nil { return acquire(eye, short) }
        guard let T = target else {              // nobody chosen: whole picture, then each half enlarged, so small people show up too
            let k = turn % 3, sq = k == 0 ? nil : Square(cx: wide ? (k == 1 ? 0 : W) : W / 2, cy: wide ? H / 2 : (k == 1 ? 0 : H), side: short)
            let fresh = scan(eye, sq).filter { $0.score >= 0.35 }; fresh.forEach { $0.t = t }
            seen = fresh + seen.filter { o in t - o.t < max(0.35, dt * 4) && !fresh.contains { overlap($0, o) > 0.5 } }
            sights = sights.filter { t - $0.t < 1.2 } + fresh; return .none
        }
        var event = Event.none; pan.live = steering; tilt.live = steering
        let real = usePose && pose?.live(t) == true ? pose : nil, lean = real.map { cos($0.el * .pi / 180) } ?? 1
        pan.real = real.map { p in RealSide(at: { p.at($0, tilt: false) }, rate: { p.rate(tilt: false) }) }; tilt.real = real.map { p in RealSide(at: { p.at($0, tilt: true) }, rate: { p.rate(tilt: true) }) }
        // where in the picture will they be now? Two guesses: from how they moved in the picture, and from their real direction minus the camera's turning
        let perPx = hfov / max(W, H), g1 = (T.x + T.vx * dt, T.y + T.vy * dt), ex = pan.expect(t, dt), ey = tilt.expect(t, dt)
        let g2: (Double, Double)? = ex.map { (0.5 + $0 * lean / perPx / W, ey.map { 0.5 - $0 / perPx / H + T.lift } ?? .nan) }
        if steering || real != nil, let g2, T.miss[1] < T.miss[0] { T.x = clamp(g2.0, 0, 1); T.y = clamp(useTilt && !g2.1.isNaN ? g2.1 : g1.1, 0, 1) } else { T.x = clamp(g1.0, 0, 1); T.y = clamp(g1.1, 0, 1) }
        T.guess = [g1, g2]
        var sq: Square? = Square(cx: T.x * W, cy: T.y * H, side: max(T.size * ((t - T.crossed < 3 ? 4.5 : 3.2) + 4 * min(T.lostFor, 1)), short * 0.2))
        if T.lostFor > Self.lostAfter && turn % 2 == 1 { if turn % 4 == 1 { sq = nil } else { sq!.side = short } }
        let boxes = whole(scan(eye, sq)), m = recheck(eye, boxes, pick(eye, boxes, t), t)
        if let m, boxes.contains(where: { $0 !== m && $0.score > 0.25 && overlap($0, m) > 0.05 }) { T.crossed = t }
        watchOthers(eye, boxes, m, t, dt)
        seen = boxes.filter { $0.score >= 0.35 }
        if let m {
            let was = T.lostFor, x = m.mx, y = m.my, k = was > 0.3 ? 1.0 : 0.7
            if was < 0.3 { for i in 0..<2 { let d = T.guess[i].map { hypot(($0.0 - x) * W, ($0.1 - y) * H) / T.size } ?? .nan; T.miss[i] += ((d.isNaN ? 1 : min(d, 1)) - T.miss[i]) * 0.15 } }
            if was > 0.3 { T.vx = 0; T.vy = 0 } else { let a = min(1, dt / 0.15) * 0.56; T.vx = clamp(T.vx + (x - T.x) / dt * a, -1.5, 1.5); T.vy = clamp(T.vy + (y - T.y) / dt * a, -1.5, 1.5) }
            T.x += (x - T.x) * k; T.y += (y - T.y) * k; T.lostFor = 0
            let a = 0.4 * min(1, m.score / 0.35); T.w += (m.w - T.w) * a; T.h += (m.h - T.h) * a; T.size = max(T.w * W, T.h * H)
            let mh = hist(eye, m), sim = colourSim(T.hist, mh); T.usual += (clamp(sim, 0.5, 0.95) - T.usual) * 0.05
            if sim > 0.7 * T.usual && !boxes.contains(where: { $0 !== m && $0.score > max(0.35, m.score * 0.8) && overlap($0, m) > 0.15 }) { T.hist = zip(T.hist, mh).map { Float(Double($0) * 0.95 + Double($1) * 0.05) } }
            let f = 1 - exp(-dt / 0.12); T.now = zip(T.now, mh).map { Float(Double($0) + (Double($1) - Double($0)) * f) }
            if was > Self.lostAfter { event = .found }
            out.yaw = pan.update((T.x - 0.5) * W * perPx / lean, t, dt, gain)
            let mid = min(T.y, T.y - T.h / 2 + 0.42); T.lift = T.y - mid   // someone close fills the picture: keep the head in it rather than the middle of the body
            out.pitch = useTilt ? tilt.update((0.5 - mid) * H * perPx, t, dt, gain * 0.7) : 0
        } else {
            let was = T.lostFor; T.lostFor += dt; T.vx *= 0.8; T.vy *= 0.8
            if T.lostFor < Self.coastFor { if was < Self.lostAfter && T.lostFor >= Self.lostAfter { event = .lost }; out.yaw = pan.coast(t, dt); out.pitch = useTilt ? tilt.coast(t, dt) : 0 }
            else { if was < Self.coastFor { pan.reset(); tilt.reset() }; out = (0, 0) }
            if T.lostFor > Self.giveUp { stop(); return .gone }
        }
        return event
    }
    private func acquire(_ eye: Eye, _ short: Double) -> Event {   // the person was tapped: look there closer and closer
        guard var q = want else { return .none }; let W = eye.width, H = eye.height, zoom = [1, 0.45, 0.22][q.tries % 3], cx = q.x * W, cy = q.y * H; var best: Box?, bs = 0.0
        for b in scan(eye, Square(cx: cx, cy: cy, side: short * zoom)) {
            let pad = (q.tries < 3 ? 0.03 : 0.12) * short, inside = cx > b.x * W - pad && cx < (b.x + b.w) * W + pad && cy > b.y * H - pad && cy < (b.y + b.h) * H + pad
            let s = b.score - 0.6 * hypot(b.mx * W - cx, b.my * H - cy) / short; if inside && b.score >= 0.18 && s > bs { bs = s; best = b }
        }
        if let best, best.score > 0.35 || q.tries > 2 { want = nil; lock(best, eye); return .locked }
        q.tries += 1; want = q; if q.tries > 11 { want = nil; return .nobody }
        return .none
    }
}
