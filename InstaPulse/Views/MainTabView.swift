import SwiftUI

struct MainTabView: View {
    @Bindable var appState: AppState
    @State private var selectedTab = 0

    var body: some View {
        TabView(selection: $selectedTab) {
            DashboardView(appState: appState, selectedTab: $selectedTab)
                .tabItem {
                    Label("Dashboard", systemImage: "gauge.with.dots.needle.33percent")
                }
                .tag(0)

            LikedLogView(appState: appState)
                .tabItem {
                    Label("Likes", systemImage: "heart.fill")
                }
                .tag(1)

            HistoryView(appState: appState)
                .tabItem {
                    Label("History", systemImage: "chart.bar.xaxis")
                }
                .tag(2)

            SettingsView(appState: appState)
                .tabItem {
                    Label("Settings", systemImage: "gearshape.fill")
                }
                .tag(3)
        }
    }
}
