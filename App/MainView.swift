import AVFoundation
import AVKit
import SwiftUI

let amber = Color(red: 1, green: 0.69, blue: 0.17)

struct Preview: UIViewRepresentable {
    let session: AVCaptureSession, onKey: () -> Void
    final class V: UIView { override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }; var video: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer } }
    func makeUIView(context: Context) -> V {
        let v = V(); v.backgroundColor = .black; v.video.session = session; v.video.videoGravity = .resizeAspect
        // the volume keys, and Bluetooth remotes that press them, start and stop
        v.addInteraction(AVCaptureEventInteraction { e in if e.phase == .began { onKey() } }); return v
    }
    func updateUIView(_ v: V, context: Context) { if let c = v.video.connection, c.isVideoRotationAngleSupported(90) { c.videoRotationAngle = 90 } }
}

struct MainView: View {
    @EnvironmentObject var m: AppModel
    @State private var panel: Panel?
    @State private var drag = false
    enum Panel: String, Identifiable { case settings, clips; var id: String { rawValue } }
    var body: some View {
        GeometryReader { g in
            let full = g.size, w = min(full.width, full.height * 9 / 16), pic = CGRect(x: (full.width - w) / 2, y: (full.height - w * 16 / 9) / 2, width: w, height: w * 16 / 9), odd = m.screen.quarter % 2 == 0
            ZStack {
                Preview(session: m.camera.session) { m.volumeKey() }
                Marks(s: m.screen, showCut: m.settings.showCut, pic: pic).allowsHitTesting(false)
                Color.clear.contentShape(Rectangle()).gesture(touch(pic))
                Controls(panel: $panel, wide: odd).frame(width: odd ? full.height : full.width, height: odd ? full.width : full.height).rotationEffect(.degrees(angle)).animation(.easeInOut(duration: 0.25), value: m.screen.quarter)
                if m.screen.turning { Color.black.opacity(0.01).contentShape(Rectangle()).onTapGesture { m.touched() } }
            }.frame(width: full.width, height: full.height).overlay { RoundedRectangle(cornerRadius: 50).stroke(edge, lineWidth: 7) }
        }.ignoresSafeArea().background(.black)
            .sheet(item: $panel) { p in if p == .settings { SettingsView() } else { ClipsView() } }
            .confirmationDialog("Is your gimbal one of these?", isPresented: Binding(get: { !m.nearby.isEmpty }, set: { if !$0 { m.nearby = [] } }), titleVisibility: .visible) { ForEach(m.nearby, id: \.id) { d in Button(d.name) { m.open(d.id) } } }
            .alert("Rider Tracker", isPresented: Binding(get: { m.notice != nil }, set: { if !$0 { m.notice = nil } })) { Button("OK") {} } message: { Text(m.notice ?? "") }
    }
    private var angle: Double { switch m.screen.quarter { case 0: 90; case 1: 180; case 2: -90; default: 0 } }
    private var edge: Color { m.recordingSince != nil ? .red : m.screen.target != nil ? (m.screen.lost ? .gray : amber) : .clear }
    private func touch(_ pic: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 0).onChanged { v in
            if m.screen.turning { m.touched(); return }; let d = v.translation; if !drag && hypot(d.width, d.height) > 14 { drag = true }
            if drag { let u = Place.turn(CGVector(dx: d.width, dy: d.height), m.screen.quarter); m.aim(CGSize(width: u.dx, height: u.dy)) }
        }.onEnded { v in if drag { drag = false; m.aimEnd() } else if pic.contains(v.location) { m.tap(Place.upright(CGPoint(x: (v.location.x - pic.minX) / pic.width, y: (v.location.y - pic.minY) / pic.height), m.screen.quarter)) } }
    }
}
/// From the upright picture (what the rider looks like) to the phone's screen, which stays portrait, and back. All 0…1
enum Place {
    static func screen(_ p: CGPoint, _ q: Int) -> CGPoint { switch q { case 0: CGPoint(x: 1 - p.y, y: p.x); case 1: CGPoint(x: 1 - p.x, y: 1 - p.y); case 2: CGPoint(x: p.y, y: 1 - p.x); default: p } }
    static func upright(_ s: CGPoint, _ q: Int) -> CGPoint { switch q { case 0: CGPoint(x: s.y, y: 1 - s.x); case 1: CGPoint(x: 1 - s.x, y: 1 - s.y); case 2: CGPoint(x: 1 - s.y, y: s.x); default: s } }
    static func turn(_ v: CGVector, _ q: Int) -> CGVector { switch q { case 0: CGVector(dx: v.dy, dy: -v.dx); case 1: CGVector(dx: -v.dx, dy: -v.dy); case 2: CGVector(dx: -v.dy, dy: v.dx); default: v } }
}
struct Marks: View {
    let s: Screen, showCut: Bool, pic: CGRect
    private func rect(_ p: Screen.Person) -> CGRect {
        let a = Place.screen(CGPoint(x: p.x, y: p.y), s.quarter), b = Place.screen(CGPoint(x: p.x + p.w, y: p.y + p.h), s.quarter)
        return CGRect(x: pic.minX + min(a.x, b.x) * pic.width, y: pic.minY + min(a.y, b.y) * pic.height, width: abs(a.x - b.x) * pic.width, height: abs(a.y - b.y) * pic.height)
    }
    var body: some View {
        Canvas { c, _ in
            if s.wide && showCut && s.cameraOn { let part = (1 - 81.0 / 256) / 2; for x in [0, 1 - part] { c.fill(Path(rect(.init(x: x, y: 0, w: part, h: 1))), with: .color(.black.opacity(0.4))) } }
            for p in s.people { c.stroke(Path(rect(p)), with: .color(.white.opacity(0.8)), lineWidth: 2) }
            if let t = s.target { c.stroke(Path(rect(t)), with: .color(amber), style: StrokeStyle(lineWidth: 3, dash: s.lost ? [8, 6] : [])) }
            if let l = s.looking { let p = Place.screen(l, s.quarter); c.stroke(Path(ellipseIn: CGRect(x: pic.minX + p.x * pic.width - 26, y: pic.minY + p.y * pic.height - 26, width: 52, height: 52)), with: .color(amber), lineWidth: 3) }
        }
    }
}
struct Big: ButtonStyle {
    var fill = Color(white: 0.16).opacity(0.9), text = Color.white
    func makeBody(configuration c: Configuration) -> some View { c.label.font(.system(size: 19, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7).padding(.horizontal, 18).frame(minHeight: 56).background(fill, in: RoundedRectangle(cornerRadius: 16)).foregroundStyle(text).opacity(c.isPressed ? 0.6 : 1) }
}
struct Controls: View {
    @EnvironmentObject var m: AppModel
    @Binding var panel: MainView.Panel?
    let wide: Bool
    var body: some View {
        let s = m.screen, idle = !s.busy && !s.turning && !s.learning
        VStack(spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(s.message).font(.system(size: 18, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                    TimelineView(.periodic(from: .now, by: 1)) { _ in Text(stats).font(.system(size: 14)).foregroundStyle(.secondary) }
                }.padding(.horizontal, 14).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading).background(Color(white: 0.08).opacity(0.85), in: RoundedRectangle(cornerRadius: 16)).allowsHitTesting(false)
                Button { panel = .settings } label: { Image(systemName: "gearshape.fill").accessibilityLabel("Settings") }.buttonStyle(Big()).disabled(!idle || m.recordingSince != nil)
            }
            Spacer()
            if let c = m.converting { HStack { ProgressView(value: m.progress).tint(amber); Button("Stop") { m.cancelVertical() }.buttonStyle(Big()) }.padding(12).background(Color(white: 0.08).opacity(0.85), in: RoundedRectangle(cornerRadius: 16)).id(c) }
            if idle {
                let row = wide ? AnyLayout(HStackLayout(spacing: 10)) : AnyLayout(VStackLayout(spacing: 10))
                row {
                    HStack(spacing: 10) {
                        if !s.connected { Button("Connect gimbal") { m.connect() }.buttonStyle(Big(fill: amber, text: .black)) }
                        else if !s.checked && !s.following { Button("Check directions") { m.check() }.buttonStyle(Big(fill: amber, text: .black)) }
                        if s.following { Button("Stop following") { m.stop() }.buttonStyle(Big(fill: amber, text: .black)) } else if s.cameraOn { Button("Follow") { m.follow() }.buttonStyle(Big(fill: s.connected && s.checked ? amber : Color(white: 0.16).opacity(0.9), text: s.connected && s.checked ? .black : .white)) }
                    }
                    HStack(spacing: 10) {
                        if s.cameraOn || m.recordingSince != nil { Button(m.recordingSince == nil ? "Record" : "Stop recording") { m.toggleRecording() }.buttonStyle(Big(fill: m.recordingSince == nil ? Color(white: 0.16).opacity(0.9) : .red)) }
                        if s.connected && s.hasRollWay && !s.following && m.recordingSince == nil { Button(s.vertical ? "Horizontal" : "Vertical") { m.vertical() }.buttonStyle(Big()) }
                        if !m.clips.isEmpty && m.recordingSince == nil && !s.following { Button("Clips") { panel = .clips }.buttonStyle(Big()) }
                    }
                }
            }
        }.padding(.horizontal, wide ? 64 : 16).padding(.top, wide ? 20 : 62).padding(.bottom, wide ? 24 : 40)
    }
    private var stats: String {
        let s = m.screen; var l = [m.settings.quality.title]; if let t = m.recordingSince { let n = Int(Date().timeIntervalSince(t)); l.append(String(format: "recording %d:%02d", n / 60, n % 60)) }
        if s.target != nil { l.append("\(Int(s.checks.rounded())) checks/s") }; if let b = s.battery { l.append("gimbal \(b)%") }; if s.mode == "Follow" { l.append("Follow mode") }; return l.joined(separator: " · ")
    }
}
