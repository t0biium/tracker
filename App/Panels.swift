import AVKit
import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var m: AppModel
    @Environment(\.dismiss) private var dismiss
    private static let jobs = [("go", "Follow and record on/off"), ("follow", "Follow on/off"), ("record", "Record on/off"), ("vertical", "Vertical on/off"), ("level", "Level the camera"), ("none", "Nothing")]
    var body: some View {
        NavigationStack {
            Form {
                Section("Camera") {
                    Picker("Quality", selection: $m.settings.quality) { ForEach(Quality.allCases) { Text($0.title).tag($0) } }
                    Picker("Lens", selection: $m.settings.lens) { ForEach(Lens.here.isEmpty ? [.wide] : Lens.here) { Text($0.title).tag($0) } }
                    Toggle("Extra digital smoothing", isOn: $m.settings.steady)
                    Toggle("Shade what a vertical cut leaves out", isOn: $m.settings.showCut)
                    Toggle("Save clips to Photos by itself", isOn: $m.settings.autoSave); Toggle("Make vertical versions by itself", isOn: $m.settings.autoVertical)
                    Toggle("Phone light on while recording, for the rider", isOn: $m.settings.light); Toggle("Sounds: start, stop, found, lost", isOn: $m.settings.sounds)
                }
                Section("Following") {
                    HStack { Text("Strength"); Slider(value: $m.settings.gain, in: 0.6...2.4) }
                    Toggle("Follow up and down too", isOn: $m.settings.useTilt); Toggle("Back to the first tilt afterwards", isOn: $m.settings.backToTilt); Toggle("Record while following", isOn: $m.settings.recordWhileFollowing)
                    Toggle("Hands-free: follow whoever stays in the middle", isOn: $m.settings.handsFree)
                }
                Section("Gimbal") {
                    if m.screen.connected {
                        Button("Check directions again") { dismiss(); m.check() }; if m.screen.checked { Button("Level the camera") { dismiss(); m.level() } }
                        if !m.screen.vertical { Button("Set up vertical position (experimental)") { dismiss(); m.vertical(first: true) } }
                        Button("Set up the gimbal's buttons") { dismiss(); m.learn() }; Button("Disconnect gimbal") { dismiss(); m.connect() }
                    } else { Button("Connect gimbal") { dismiss(); m.connect() } }
                }
                Section { Toggle("Volume keys do the same as the record button", isOn: $m.settings.volumeKeys); job("Record button", $m.settings.recordKey); job("Power button, 3 quick presses", $m.settings.tripleKey); Toggle("Zoom slider: next person right / left", isOn: $m.settings.slider); if m.screen.keys { Button("Forget the gimbal's buttons") { m.forgetButtons() } } } header: { Text("Buttons") }
                Section { Button("Copy report for Claude") { m.copyReport(); dismiss() } } footer: { Text("Rider Tracker \(AppModel.version)") }
            }.navigationTitle("Settings").toolbar { Button("Done") { dismiss() } }
        }.preferredColorScheme(.dark)
    }
    private func job(_ t: String, _ b: Binding<String>) -> some View { Picker(t, selection: b) { ForEach(Self.jobs, id: \.0) { Text($0.1).tag($0.0) } } }
}
struct ClipsView: View {
    @EnvironmentObject var m: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var sure = false
    @State private var playing: Clip?
    var body: some View {
        NavigationStack {
            List {
                ForEach(m.clips) { c in
                    ClipRow(c: c, play: { playing = c }, done: { dismiss() }).swipeActions { Button("Delete", role: .destructive) { m.delete([c]) } }
                }
                if m.clips.contains(where: \.saved) { Button("Delete the ones that are in Photos", role: .destructive) { sure = true } }
            }.navigationTitle("Clips").toolbar { Button("Done") { dismiss() } }
                .confirmationDialog("They stay in Photos, but you can't make vertical versions of them here any more.", isPresented: $sure, titleVisibility: .visible) { Button("Delete from this app", role: .destructive) { m.delete(m.clips.filter(\.saved)) } }
                .sheet(item: $playing) { c in VideoPlayer(player: AVPlayer(url: c.url)).ignoresSafeArea() }
        }.preferredColorScheme(.dark)
    }
}
struct ClipRow: View {
    @EnvironmentObject var m: AppModel
    let c: Clip, play: () -> Void, done: () -> Void
    private var about: String { let kind = c.vertical ? "Vertical cut" : c.wide ? "Horizontal" : "Vertical", place = c.saved ? "in Photos" : "not in Photos yet"; return "\(kind), \(Int(c.seconds.rounded())) s, \(Int(c.megabytes)) MB, \(place)" }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: play) { VStack(alignment: .leading) { Text(c.made, format: .dateTime.weekday().hour().minute().second()).font(.headline); Text(about).font(.subheadline).foregroundStyle(.secondary) } }.buttonStyle(.plain)
            HStack {
                if c.wide && !c.hasVertical { Button("Make vertical") { m.makeVertical(c); done() }.disabled(m.converting != nil) }
                if !c.saved { Button("Save to Photos") { Task { await m.save(c) } } }
                ShareLink("Share", item: c.url)
            }.buttonStyle(.bordered)
        }
    }
}
