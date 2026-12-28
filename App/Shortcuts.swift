import AppIntents

/// "Hey Siri, start filming with Rider Tracker": hands-free from the pole, and for the Action button
struct StartFilming: AppIntent {
    static let title: LocalizedStringResource = "Follow and record", description = IntentDescription("Follows the person in the middle and records.")
    static let openAppWhenRun = true
    @MainActor func perform() async throws -> some IntentResult { AppModel.shared?.film(true); return .result() }
}
struct StopFilming: AppIntent {
    static let title: LocalizedStringResource = "Stop filming", description = IntentDescription("Stops following and recording.")
    static let openAppWhenRun = true
    @MainActor func perform() async throws -> some IntentResult { AppModel.shared?.film(false); return .result() }
}
struct FilmShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: StartFilming(), phrases: ["Start filming with \(.applicationName)", "Start \(.applicationName)", "Record with \(.applicationName)"], shortTitle: "Follow and record", systemImageName: "record.circle")
        AppShortcut(intent: StopFilming(), phrases: ["Stop filming with \(.applicationName)", "Stop \(.applicationName)"], shortTitle: "Stop filming", systemImageName: "stop.circle")
    }
}
