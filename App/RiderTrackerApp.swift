import SwiftUI
@main struct RiderTrackerApp: App {
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup {
            MainView().environmentObject(model).preferredColorScheme(.dark).statusBarHidden().persistentSystemOverlays(.hidden).onAppear { model.begin() }
        }.onChange(of: phase) { _, p in if p == .background { model.background() } else if p == .active { model.active() } }
    }
}
