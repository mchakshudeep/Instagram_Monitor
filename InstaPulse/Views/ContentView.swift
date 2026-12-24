import SwiftUI

struct ContentView: View {
    @Bindable var appState: AppState

    var body: some View {
        if appState.onboardingCompleted {
            MainTabView(appState: appState)
        } else {
            OnboardingView(appState: appState)
        }
    }
}
