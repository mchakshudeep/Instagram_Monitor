import SwiftUI
import FamilyControls

struct SettingsView: View {
    @Bindable var appState: AppState
    @State private var isShowingPicker = false
    @State private var draftSelection = FamilyActivitySelection()
    @State private var confirmResetToday = false
    @State private var confirmResetAll = false
    @State private var exportFileURL: URL?

    private let limitOptions = [30, 45, 60, 90, 120]

    var body: some View {
        NavigationStack {
            Form {
                screenTimeSection
                alertsAndShieldSection
                calibrationSection
                dataSection
                aboutSection
            }
            .navigationTitle("Settings")
            #if FAMILY_CONTROLS_ENABLED
            .familyActivityPicker(isPresented: $isShowingPicker, selection: $draftSelection)
            .onChange(of: draftSelection) { _, newSelection in
                appState.saveSelectionAndReschedule(newSelection)
            }
            #endif
            .confirmationDialog("Clear Today's Stats?", isPresented: $confirmResetToday, titleVisibility: .visible) {
                Button("Reset Today", role: .destructive) {
                    appState.resetTodayData()
                }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog("Delete All Local Data?", isPresented: $confirmResetAll, titleVisibility: .visible) {
                Button("Delete Everything", role: .destructive) {
                    appState.resetAllData()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This removes all saved daily stats and Reels interaction logs from the App Group container.")
            }
        }
    }

    private var screenTimeSection: some View {
        Section {
            if appState.supportsScreenTime {
                HStack {
                    Text("Authorization")
                    Spacer()
                    Text(appState.screenTimeAuthorized ? "Approved" : "Not Approved")
                        .foregroundStyle(appState.screenTimeAuthorized ? .green : .orange)
                }

                if !appState.screenTimeAuthorized {
                    Button("Request Screen Time Access") {
                        Task { await appState.requestScreenTimePermission() }
                    }
                }

                Button {
                    draftSelection = appState.activitySelection
                    isShowingPicker = true
                } label: {
                    HStack {
                        Text("Monitored Apps")
                            .foregroundStyle(.primary)
                        Spacer()
                        Text(appState.selectedAppCountDescription)
                            .foregroundStyle(.secondary)
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }
                .disabled(!appState.screenTimeAuthorized)

                Button("Re-sync Daily Schedule") {
                    appState.resyncSchedule()
                }
                .disabled(!appState.screenTimeAuthorized || !appState.hasSelectedApps)
            } else {
                LabeledContent("Status", value: "Free Sideload Mode")
                    .foregroundStyle(.secondary)
                Text("Passive Screen Time APIs require Apple's paid Family Controls entitlement. Rebuild the workflow with `enable_family_controls=true` if you later enroll in the Apple Developer Program.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Screen Time Monitoring")
        }
    }

    private var alertsAndShieldSection: some View {
        Section {
            Picker("Daily Limit", selection: Binding(
                get: { appState.dailyLimitMinutes },
                set: { appState.setDailyLimitMinutes($0) }
            )) {
                ForEach(limitOptions, id: \.self) { mins in
                    Text(AppConstants.formatDuration(minutes: mins)).tag(mins)
                }
            }

            Toggle(isOn: Binding(
                get: { appState.autoShieldEnabled },
                set: { appState.setAutoShieldEnabled($0) }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Auto-Shield After Limit")
                    Text("Lock selected app via ManagedSettings when the limit is hit.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(!appState.supportsScreenTime)

            if appState.shieldCurrentlyApplied {
                Button("Remove Active Shield Now", role: .destructive) {
                    appState.clearShieldNow()
                }
            }

            Button("Send Test Notification") {
                Task { await appState.sendTestNotification() }
            }
        } header: {
            Text("Alerts & Shield")
        } footer: {
            Text("The shield lifts automatically when the next day's 00:00 schedule begins, or immediately when turned off here.")
        }
    }

    private var calibrationSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Red Heart Threshold")
                    Spacer()
                    Text("\(Int(appState.calibration.redRatioThreshold * 100))%")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Slider(
                    value: Binding(
                        get: { appState.calibration.redRatioThreshold },
                        set: { value in
                            var next = appState.calibration
                            next.redRatioThreshold = value
                            appState.updateCalibration(next)
                        }
                    ),
                    in: 0.12...0.50,
                    step: 0.01
                )
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Heart Icon Vertical Offset")
                    Spacer()
                    Text(String(format: "%+.0f%%", appState.calibration.heartBoxVerticalOffset * 100))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Slider(
                    value: Binding(
                        get: { appState.calibration.heartBoxVerticalOffset },
                        set: { value in
                            var next = appState.calibration
                            next.heartBoxVerticalOffset = value
                            appState.updateCalibration(next)
                        }
                    ),
                    in: -0.10...0.10,
                    step: 0.01
                )
            }

            Button("Reset Calibration Defaults") {
                appState.updateCalibration(CaptureCalibrationSettings())
            }
        } header: {
            Text("Live Capture Calibration")
        } footer: {
            Text("Fine-tune if Instagram shifts the Reels Like (heart) icon position on your iPhone screen size.")
        }
    }

    private var dataSection: some View {
        Section("Local Data") {
            Button("Load 7-Day Sample Data") {
                appState.seedSampleData()
            }

            Button {
                exportFileURL = writeExportTempFile()
            } label: {
                Label("Prepare JSON Export", systemImage: "doc.badge.arrow.up")
            }

            if let exportFileURL {
                ShareLink(
                    item: exportFileURL,
                    subject: Text("InstaPulse Export"),
                    message: Text("On-device InstaPulse analytics JSON export")
                ) {
                    Label("Share InstaPulse-Export.json", systemImage: "square.and.arrow.up")
                }
            }

            Button("Reset Today's Stats", role: .destructive) {
                confirmResetToday = true
            }

            Button("Delete All Local Data", role: .destructive) {
                confirmResetAll = true
            }
        }
    }

    private var aboutSection: some View {
        Group {
            Section("Live Capture Diagnostics") {
                LabeledContent("Sync Mode", value: appState.syncModeDescription)
                LabeledContent("Frames Sampled", value: "\(appState.ipcSnapshot.framesSampled)")
                LabeledContent("OCR Hits", value: "\(appState.ipcSnapshot.ocrHits)")
                LabeledContent("Last Heart Red %", value: "\(appState.ipcSnapshot.lastHeartRedPercent)%")
                LabeledContent("Tracked Session Today", value: formatSeconds(appState.ipcSnapshot.activeSeconds))
                LabeledContent("Last Update") {
                    if appState.ipcSnapshot.heartbeatEpoch > 0 {
                        Text(Date(timeIntervalSince1970: appState.ipcSnapshot.heartbeatEpoch), style: .time)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Never")
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section("About") {
                LabeledContent("App Group", value: SharedStore.resolvedAppGroupID())
                    .font(.caption)
                LabeledContent("Container Status", value: appState.store.isUsingAppGroupContainer ? "Shared" : "Fallback (IPC)")
                LabeledContent("Sample Interval", value: "\(AppConstants.frameSamplingIntervalSeconds)s")
            }
        }
    }

    private func formatSeconds(_ totalSeconds: Int) -> String {
        let clamped = max(0, totalSeconds)
        let mins = clamped / 60
        let secs = clamped % 60
        return String(format: "%dm %02ds", mins, secs)
    }

    private func writeExportTempFile() -> URL? {
        let json = appState.exportJSONString()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("InstaPulse-Export.json")
        do {
            try json.write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            appState.lastErrorMessage = "Export failed: \(error.localizedDescription)"
            return nil
        }
    }
}
