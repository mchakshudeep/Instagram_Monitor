import SwiftUI

@main
struct InstaPulseApp: App {
    @State private var appState = AppState()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView(appState: appState)
                .onChange(of: scenePhase) { _, newPhase in
                    if newPhase == .active {
                        appState.refreshAll()
                    }
                }
        }
    }
}
