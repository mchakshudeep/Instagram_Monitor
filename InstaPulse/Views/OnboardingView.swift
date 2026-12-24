import SwiftUI
import FamilyControls

struct OnboardingView: View {
    @Bindable var appState: AppState
    @State private var currentStep = 0
    @State private var isShowingPicker = false
    @State private var draftSelection = FamilyActivitySelection()

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ProgressView(value: Double(currentStep + 1), total: 3)
                    .padding(.horizontal, 24)
                    .padding(.top, 12)

                TabView(selection: $currentStep) {
                    welcomeStep
                        .tag(0)
                    screenTimeStep
                        .tag(1)
                    notificationsStep
                        .tag(2)
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .animation(.easeInOut(duration: 0.25), value: currentStep)

                if let error = appState.lastErrorMessage {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                        .padding(.bottom, 8)
                }

                footerControls
                    .padding(.horizontal, 24)
                    .padding(.bottom, 20)
            }
            .background(Color(.systemGroupedBackground))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Skip") {
                        appState.completeOnboarding(skipPermissions: true)
                    }
                    .foregroundStyle(.secondary)
                }
            }
            #if FAMILY_CONTROLS_ENABLED
            .familyActivityPicker(isPresented: $isShowingPicker, selection: $draftSelection)
            .onChange(of: draftSelection) { _, newValue in
                appState.saveSelectionAndReschedule(newValue)
            }
            #endif
            .onAppear {
                draftSelection = appState.activitySelection
            }
        }
    }

    // MARK: - Steps

    private var welcomeStep: some View {
        ScrollView {
            VStack(spacing: 24) {
                Spacer(minLength: 20)

                Image(systemName: "waveform.path.ecg.rectangle.fill")
                    .font(.system(size: 64))
                    .foregroundStyle(Color.accentColor.gradient)

                VStack(spacing: 10) {
                    Text("Welcome to InstaPulse")
                        .font(.largeTitle.bold())
                        .multilineTextAlignment(.center)

                    Text("Personal, 100% on-device Instagram usage monitoring and Reels analytics.")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                VStack(alignment: .leading, spacing: 14) {
                    FeatureBullet(
                        icon: "hourglass.bottomhalf.filled",
                        tint: .blue,
                        title: "Silent Daily Monitoring",
                        detail: "Uses Apple Screen Time to track daily usage and alert you at 1 hour—even when the app is closed."
                    )
                    FeatureBullet(
                        icon: "record.circle",
                        tint: .red,
                        title: "Active Reels Analytics",
                        detail: "Optional manual screen broadcast counts Reels scrolled, liked hearts, and top content categories locally."
                    )
                    FeatureBullet(
                        icon: "lock.shield.fill",
                        tint: .green,
                        title: "Zero Cloud, Zero Credentials",
                        detail: "No Instagram login, no scraping, and all data stays inside your device's App Group container."
                    )
                }
                .padding(20)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            .padding(24)
        }
    }

    private var screenTimeStep: some View {
        ScrollView {
            VStack(spacing: 24) {
                Spacer(minLength: 20)

                Image(systemName: "hourglass.circle.fill")
                    .font(.system(size: 56))
                    .foregroundStyle(.blue.gradient)

                VStack(spacing: 8) {
                    Text("Connect Screen Time")
                        .font(.title.bold())
                    Text("Authorize Family Controls and select Instagram so InstaPulse can monitor your daily 1-hour limit silently.")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                VStack(spacing: 12) {
                    if appState.supportsScreenTime {
                        StatusRow(
                            label: "Screen Time Access",
                            status: appState.screenTimeAuthorized ? "Authorized" : "Required",
                            isComplete: appState.screenTimeAuthorized
                        )

                        Button {
                            Task {
                                await appState.requestScreenTimePermission()
                            }
                        } label: {
                            Label(
                                appState.screenTimeAuthorized ? "Screen Time Authorized" : "Authorize Screen Time",
                                systemImage: appState.screenTimeAuthorized ? "checkmark.circle.fill" : "lock.open.fill"
                            )
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .disabled(appState.screenTimeAuthorized)

                        Divider()
                            .padding(.vertical, 4)

                        StatusRow(
                            label: "Selected App",
                            status: appState.selectedAppCountDescription,
                            isComplete: appState.hasSelectedApps
                        )

                        Button {
                            draftSelection = appState.activitySelection
                            isShowingPicker = true
                        } label: {
                            Label("Select Instagram", systemImage: "app.badge.checkmark")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                        .disabled(!appState.screenTimeAuthorized)
                    } else {
                        Label("Free Apple ID Sideload Build", systemImage: "info.circle.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.blue)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        Text("Passive Screen Time monitoring requires Apple's Family Controls entitlement (paid Developer account). You can continue safely—Live Reels tracking, Likes Log, Charts, Notifications, and JSON Export remain active.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(20)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            .padding(24)
        }
    }

    private var notificationsStep: some View {
        ScrollView {
            VStack(spacing: 24) {
                Spacer(minLength: 20)

                Image(systemName: "bell.badge.fill")
                    .font(.system(size: 56))
                    .foregroundStyle(.orange.gradient)

                VStack(spacing: 8) {
                    Text("Enable 1-Hour Alert")
                        .font(.title.bold())
                    Text("Allow local notifications so the background extension can warn you the moment you hit 60 minutes today.")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                VStack(spacing: 12) {
                    StatusRow(
                        label: "Local Notifications",
                        status: notificationLabel,
                        isComplete: appState.notificationStatus == .authorized || appState.notificationStatus == .provisional
                    )

                    Button {
                        Task {
                            await appState.requestNotificationPermission()
                        }
                    } label: {
                        Label(
                            appState.notificationStatus == .authorized ? "Notifications Enabled" : "Allow Notifications",
                            systemImage: appState.notificationStatus == .authorized ? "checkmark.circle.fill" : "bell.fill"
                        )
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(appState.notificationStatus == .authorized)

                    Toggle(isOn: Binding(
                        get: { appState.autoShieldEnabled },
                        set: { appState.setAutoShieldEnabled($0) }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Optional Auto-Shield")
                                .font(.subheadline.weight(.semibold))
                            Text("Temporarily lock Instagram after 1 hour.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.top, 8)
                    .disabled(!appState.supportsScreenTime)
                }
                .padding(20)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            .padding(24)
        }
    }

    private var footerControls: some View {
        HStack(spacing: 12) {
            if currentStep > 0 {
                Button("Back") {
                    currentStep -= 1
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }

            Button {
                if currentStep < 2 {
                    currentStep += 1
                } else {
                    appState.completeOnboarding()
                }
            } label: {
                Text(currentStep < 2 ? "Continue" : "Finish Setup")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
    }

    private var notificationLabel: String {
        switch appState.notificationStatus {
        case .authorized: return "Enabled"
        case .provisional: return "Provisional"
        case .denied: return "Denied in Settings"
        default: return "Not Set"
        }
    }
}

private struct FeatureBullet: View {
    let icon: String
    let tint: Color
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(tint)
                .frame(width: 28)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct StatusRow: View {
    let label: String
    let status: String
    let isComplete: Bool

    var body: some View {
        HStack {
            Text(label)
                .font(.subheadline.weight(.medium))
            Spacer()
            HStack(spacing: 4) {
                Image(systemName: isComplete ? "checkmark.circle.fill" : "circle.dashed")
                    .foregroundStyle(isComplete ? .green : .secondary)
                Text(status)
                    .font(.subheadline)
                    .foregroundStyle(isComplete ? .green : .secondary)
            }
        }
    }
}
