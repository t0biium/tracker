import Foundation

/// Where the back camera really points, from the phone's motion sensor: degrees to the right, degrees up.
final class Pose {
    private(set) var list: [(t: Double, az: Double, el: Double)] = []
    private(set) var lean = 0.0                 // degrees the phone is turned counterclockwise from upright, as you look at the screen
    private(set) var plane = 0.0                // small when the camera points steeply up or down: then `lean` means nothing
    /// forward: camera direction, up: the world's "up" seen on the phone (right, top), both unit vectors
    func add(forward f: (x: Double, y: Double, z: Double), up u: (right: Double, top: Double), t: Double) {
        let k = Double.pi / 180, el = asin(clamp(f.z, -1, 1)) / k; var az = atan2(f.x, f.y) / k
        if let p = list.last { az += ((p.az - az) / 360).rounded() * 360; if t <= p.t { return } }
        note(t, az, el)
        plane = hypot(u.right, u.top); lean = atan2(u.right, u.top) / k
    }
    func note(_ t: Double, _ az: Double, _ el: Double) { list.append((t, az, el)); if list.count > 400 { list.removeFirst(list.count - 400) } }
    var el: Double { list.last?.el ?? 0 }
    func live(_ t: Double) -> Bool { guard let p = list.last else { return false }; return list.count > 20 && t - p.t < 0.35 && abs(p.el) < 65 }
    func leanOk(_ t: Double) -> Bool { live(t) && plane > 0.45 }
    func at(_ t: Double, tilt: Bool) -> Double {
        func v(_ i: Int) -> Double { tilt ? list[i].el : list[i].az }
        var i = list.count - 1; if i < 0 { return 0 }
        if t >= list[i].t { return v(i) + min(0.08, t - list[i].t) * rate(tilt: tilt) }
        while i > 0 && list[i - 1].t > t { i -= 1 }
        if i == 0 { return v(0) }
        return v(i - 1) + (v(i) - v(i - 1)) * (t - list[i - 1].t) / max(1e-4, list[i].t - list[i - 1].t)
    }
    func rate(tilt: Bool) -> Double {
        guard let q = list.last else { return 0 }
        var i = list.count - 1; while i > 0 && q.t - list[i].t < 0.08 { i -= 1 }
        return clamp(((tilt ? q.el : q.az) - (tilt ? list[i].el : list[i].az)) / max(0.02, q.t - list[i].t), -300, 300)
    }
}
struct RealSide { let at: (Double) -> Double, rate: () -> Double }

/// Steers one motor. Works out which way the rider really is (where they are in the picture + where the camera was pointing at that moment),
/// predicts where they will be once a command takes effect, and turns there. Calm for slow movement, quick for fast.
final class Axis {
    static let pullTime = 0.4                   // seconds to notice that something else is turning the camera
    var delay = 0.25, motor = 0.09, scale = 1.0, live = true, real: RealSide?, see: Double?
    private(set) var x: Double?, pull = 0.0, v = 0.0, a = 0.0, cmd = 0.0, cam = 0.0, turn = 0.0
    private var usedReal = false, now: Double?, sent: [(Double, Double)] = [], path: [(Double, Double)] = []
    func reset() { x = nil; pull = 0; usedReal = real != nil; v = 0; a = 0; cmd = 0; cam = 0; turn = 0; now = nil; sent = []; path = [] }
    private func commandAt(_ t: Double) -> Double { for s in sent.reversed() where s.0 <= t { return s.1 }; return 0 }
    var seeing: Double { see ?? delay * 0.35 }
    private func camAt(_ t: Double) -> Double {
        if let real { return real.at(t) }
        guard let f = path.first else { return 0 }; if t <= f.0 { return f.1 }
        for i in stride(from: path.count - 1, to: 0, by: -1) where path[i - 1].0 <= t { let (a, b) = path[i - 1], (c, d) = path[i]; return b + (d - b) * min(1, (t - a) / max(1e-6, c - a)) }
        return f.1
    }
    private func moveModel(_ t: Double, _ act: Double) {   // a simple model of the gimbal: commands act after a while, the motor follows softly
        guard var n = now else { now = t; path = [(t, 0)]; return }
        let from = n
        while n < t - 1e-6 { let h = min(0.01, t - n); n += h; turn += (commandAt(n - act) * scale - turn) * min(1, h / motor); cam += turn * h; path.append((n, cam)) }
        now = n; while path.count > 2 && path[1].0 < t - 1 { path.removeFirst() }
        if let real { pull += (clamp(real.rate() - turn, -60, 60) - pull) * (1 - exp(-(t - from) / Self.pullTime)) } else { pull = 0 }
    }
    private func push(_ t: Double, _ target: Double, _ dt: Double) -> Double {
        let step = 420 * dt; cmd = clamp(cmd + clamp(target / scale - cmd, -step, step), -Packets.maxSpeed, Packets.maxSpeed)
        sent.append((t, live ? cmd : 0)); if sent.count > 80 { sent.removeFirst() }; return cmd
    }
    /// err: degrees from the middle of the frame; t, dt: seconds
    func update(_ err: Double, _ t: Double, _ dt: Double, _ gain: Double) -> Double {
        if usedReal != (real != nil) { usedReal = real != nil; x = nil }
        let see = seeing, act = max(0.03, delay - see); moveModel(t, act)
        let seen = err + camAt(t - see)
        if let x0 = x {
            let guess = x0 + v * dt + a * dt * dt / 2, off = seen - guess, q = exp(-dt / (0.1 + 0.3 * exp(-abs(v) / 10))), p = 1 - q
            x = guess + (1 - q * q * q) * off
            v = clamp(v + a * dt + 1.5 * p * p * (1 + q) * off / dt, -140, 140)
            a = clamp((a + p * p * p * off / (dt * dt)) * pow(0.93, dt * 15), -260, 260)
        } else { x = seen; v = 0; a = 0 }
        let settle = motor * 0.7, ahead = delay + settle; var c = real?.at(t) ?? cam, u = real?.rate() ?? turn, s = 0.0
        while s < act + settle { u += (commandAt(t + s - act) * scale + pull - u) * min(1, 0.01 / motor); c += u * 0.01; s += 0.01 }
        let left = x! + v * ahead + a * ahead * ahead / 4 - c, dz = (left < 0 ? -1.0 : left > 0 ? 1 : 0) * max(0, abs(left) - 0.8)
        return push(t, 0.9 * gain * dz + v + a * ahead / 2 - pull, dt)
    }
    func expect(_ t: Double, _ dt: Double) -> Double? {     // where the rider should show up in the picture now, degrees from the middle
        guard let x else { return nil }; let see = seeing; moveModel(t, max(0.03, delay - see)); return x + v * dt - camAt(t - see)
    }
    func coast(_ t: Double, _ dt: Double) -> Double {       // rider not visible for a moment: keep turning the way they were going
        moveModel(t, max(0.03, delay - seeing)); v *= exp(-dt / 0.6); a = 0; if let x0 = x { x = x0 + v * dt }
        return push(t, v - pull, dt)
    }
}

struct MotorFit { var lag: Double, motor: Double, scale: Double, miss: Double }
/// The gimbal was told to turn at `speed` for `half` seconds and then back again. Which delay, softness and real speed explain best how it moved?
func fitMotor(_ list: [(t: Double, d: Double)], speed: Double, half: Double) -> MotorFit? {
    let H = 0.005, N = 900; var best: MotorFit?, motor = 0.02
    while motor <= 0.45 {
        var A = [Double](repeating: 0, count: N), v = 0.0, x = 0.0
        for i in 0..<N { let t = Double(i) * H, u = t < half ? speed : t < 2 * half ? -speed : 0; v += (u - v) * min(1, H / motor); x += v * H; A[i] = x }
        var lag = 0.02
        while lag <= 0.6 {
            var ab = 0.0, aa = 0.0, bb = 0.0
            for q in list { let m = q.t < lag ? 0 : A[min(N - 1, Int(roundJS((q.t - lag) / H)))]; ab += m * q.d; aa += m * m; bb += q.d * q.d }
            if aa > 0 { let scale = ab / aa, miss = sqrt(max(0, bb - scale * ab) / Double(list.count)); if best == nil || miss < best!.miss { best = MotorFit(lag: lag, motor: motor, scale: scale, miss: miss) } }
            lag += 0.01
        }
        motor += motor < 0.15 ? 0.01 : 0.03
    }
    return best
}
/// Which of the gimbal's three commands does it best and cleanly? answers: command -> (right, up, lean) in degrees. want: 0 right, 1 up, 2 lean
func whichCommand(_ answers: [String: [Double]], want: Int) -> String? {
    var best: String?, most = 4.0
    for k in answers.keys.sorted() { let v = answers[k]!, own = abs(v[want]), other = v.indices.filter { $0 != want }.map { abs(v[$0]) }.max() ?? 0; if own > most && own > 1.4 * other { most = own; best = k } }
    return best
}
