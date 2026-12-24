import Foundation
import Observation
import FamilyControls
import UserNotifications

/// Central `@Observable` state container coordinating UI views, Screen Time, notifications,
/// and live refreshes from the shared App Group `SharedStore`.
@Observable
@MainActor
final class AppState {
    // Dependencies
    let store: SharedStore
    let screenTimeManager: ScreenTimeManager
    let notificationManager: NotificationManager

    // Persisted analytics
    var todayStats: DailyUsageStats = .empty()
    var weeklyStats: [DailyUsageStats] = []
    var todayEvents: [ReelInteractionEvent] = []
    var recentEvents: [ReelInteractionEvent] = []

    // App & permission state
    var onboardingCompleted: Bool = false
    var screenTimeAuthorized: Bool = false
    var notificationStatus: UNAuthorizationStatus = .notDetermined
    var activitySelection: FamilyActivitySelection = FamilyActivitySelection()
    var broadcastState: BroadcastSessionState = .idle
    var lastBroadcastError: String?
    var ipcSnapshot: DarwinIPCSnapshot = .empty

    // Preferences
    var autoShieldEnabled: Bool = false
    var dailyLimitMinutes: Int = AppConstants.defaultDailyLimitMinutes
    var shieldCurrentlyApplied: Bool = false
    var calibration: CaptureCalibrationSettings = CaptureCalibrationSettings()

    // UI feedback
    var statusBannerMessage: String?
    var lastErrorMessage: String?

    private var ipcObserverToken: Int32?

    init(
        store: SharedStore = .shared,
        screenTimeManager: ScreenTimeManager? = nil,
        notificationManager: NotificationManager? = nil
    ) {
        self.store = store
        self.screenTimeManager = screenTimeManager ?? ScreenTimeManager(store: store)
        self.notificationManager = notificationManager ?? NotificationManager()

        ipcObserverToken = DarwinIPCBridge.observeUpdates(on: .main) { [weak self] in
            Task { @MainActor in
                self?.refreshAll()
            }
        }

        refreshAll()
    }

    var syncModeDescription: String {
        store.isUsingAppGroupContainer ? "App Group (Full)" : "Darwin IPC (Free Sideload)"
    }

    // MARK: - Refresh

    func refreshAll() {
        let snapshot = store.isUsingAppGroupContainer
            ? DarwinIPCBridge.readSnapshot()
            : store.syncFromDarwinIPC()
        ipcSnapshot = snapshot

        let todayID = AppConstants.dayIdentifier()
        todayStats = store.loadDailyStats(for: todayID)
        weeklyStats = store.loadRecentDailyStats(days: 7)
        todayEvents = store.loadEvents(for: todayID).sorted { $0.timestamp > $1.timestamp }
        recentEvents = store.loadRecentEvents(days: 7)

        onboardingCompleted = store.isOnboardingCompleted
        screenTimeAuthorized = screenTimeManager.isAuthorized
        activitySelection = screenTimeManager.loadSelection()
        broadcastState = Self.effectiveBroadcastState(store: store, ipc: snapshot)
        lastBroadcastError = store.lastBroadcastError

        autoShieldEnabled = store.autoShieldEnabled
        dailyLimitMinutes = store.dailyLimitMinutes
        shieldCurrentlyApplied = store.shieldCurrentlyApplied
        calibration = store.calibrationSettings

        Task {
            await refreshNotificationStatus()
        }
    }

    private static func effectiveBroadcastState(store: SharedStore, ipc: DarwinIPCSnapshot) -> BroadcastSessionState {
        let ipcFresh = ipc.heartbeatEpoch > 0 &&
            (Date().timeIntervalSince1970 - ipc.heartbeatEpoch) <= AppConstants.broadcastHeartbeatStaleSeconds
        if ipcFresh && (ipc.broadcastState == .active || ipc.broadcastState == .starting || ipc.broadcastState == .paused) {
            return ipc.broadcastState
        }
        return store.currentBroadcastState
    }

    func refreshNotificationStatus() async {
        notificationStatus = await notificationManager.currentAuthorizationStatus()
    }

    var supportsScreenTime: Bool {
        screenTimeManager.isSupported
    }

    var hasSelectedApps: Bool {
        !activitySelection.applicationTokens.isEmpty
            || !activitySelection.categoryTokens.isEmpty
            || !activitySelection.webDomainTokens.isEmpty
    }

    var selectedAppCountDescription: String {
        guard supportsScreenTime else { return "Unavailable (Free Sideload)" }
        let apps = activitySelection.applicationTokens.count
        let cats = activitySelection.categoryTokens.count
        let domains = activitySelection.webDomainTokens.count
        var parts: [String] = []
        if apps > 0 { parts.append("\(apps) app\(apps == 1 ? "" : "s")") }
        if cats > 0 { parts.append("\(cats) categor\(cats == 1 ? "y" : "ies")") }
        if domains > 0 { parts.append("\(domains) site\(domains == 1 ? "" : "s")") }
        return parts.isEmpty ? "None selected" : parts.joined(separator: ", ")
    }

    var progressTowardLimit: Double {
        guard dailyLimitMinutes > 0 else { return 0 }
        return min(Double(todayStats.totalMinutes) / Double(dailyLimitMinutes), 1.0)
    }

    var isLimitReached: Bool {
        todayStats.totalMinutes >= dailyLimitMinutes
    }

    // MARK: - Onboarding & Permissions

    func requestScreenTimePermission() async {
        lastErrorMessage = nil
        do {
            try await screenTimeManager.requestAuthorization()
            screenTimeAuthorized = screenTimeManager.isAuthorized
        } catch {
            lastErrorMessage = "Screen Time authorization failed: \(error.localizedDescription)"
        }
    }

    func requestNotificationPermission() async {
        lastErrorMessage = nil
        do {
            _ = try await notificationManager.requestAuthorization()
            await refreshNotificationStatus()
        } catch {
            lastErrorMessage = "Notification permission failed: \(error.localizedDescription)"
        }
    }

    func saveSelectionAndReschedule(_ newSelection: FamilyActivitySelection) {
        activitySelection = newSelection
        screenTimeManager.saveSelection(newSelection)
        lastErrorMessage = nil
        guard supportsScreenTime, screenTimeAuthorized, hasSelectedApps else { return }
        do {
            try screenTimeManager.startDailyMonitoring(
                selection: newSelection,
                limitMinutes: dailyLimitMinutes
            )
            statusBannerMessage = "Daily Screen Time schedule updated."
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func completeOnboarding(skipPermissions: Bool = false) {
        if !skipPermissions, supportsScreenTime, screenTimeAuthorized, hasSelectedApps {
            do {
                try screenTimeManager.startDailyMonitoring(
                    selection: activitySelection,
                    limitMinutes: dailyLimitMinutes
                )
            } catch {
                lastErrorMessage = error.localizedDescription
            }
        }
        store.isOnboardingCompleted = true
        onboardingCompleted = true
        refreshAll()
    }

    // MARK: - Settings Actions

    func setAutoShieldEnabled(_ enabled: Bool) {
        autoShieldEnabled = enabled
        store.autoShieldEnabled = enabled
        if !enabled && shieldCurrentlyApplied {
            screenTimeManager.clearShield()
            shieldCurrentlyApplied = false
            statusBannerMessage = "Instagram shield lifted."
        }
    }

    func setDailyLimitMinutes(_ minutes: Int) {
        let clamped = max(15, minutes)
        dailyLimitMinutes = clamped
        store.dailyLimitMinutes = clamped
        guard supportsScreenTime, screenTimeAuthorized, hasSelectedApps else { return }
        do {
            try screenTimeManager.startDailyMonitoring(
                selection: activitySelection,
                limitMinutes: clamped
            )
            statusBannerMessage = "Daily limit updated to \(AppConstants.formatDuration(minutes: clamped))."
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func clearShieldNow() {
        screenTimeManager.clearShield()
        shieldCurrentlyApplied = false
        statusBannerMessage = "Shield removed."
    }

    func updateCalibration(_ newSettings: CaptureCalibrationSettings) {
        calibration = newSettings
        store.calibrationSettings = newSettings
    }

    func sendTestNotification() async {
        lastErrorMessage = nil
        do {
            try await notificationManager.sendTestNotification(limitMinutes: dailyLimitMinutes)
            statusBannerMessage = "Test alert scheduled for 2 seconds from now."
        } catch {
            lastErrorMessage = "Could not send test notification: \(error.localizedDescription)"
        }
    }

    func resyncSchedule() {
        lastErrorMessage = nil
        do {
            try screenTimeManager.startDailyMonitoring(
                selection: activitySelection,
                limitMinutes: dailyLimitMinutes
            )
            statusBannerMessage = "Screen Time schedule re-synced."
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    // MARK: - Events Management

    func toggleLike(for event: ReelInteractionEvent) {
        let dayID = AppConstants.dayIdentifier(for: event.timestamp)
        store.updateReelEvent(id: event.id, on: dayID) { existing in
            existing.isLiked.toggle()
        }
        refreshAll()
    }

    func updateCategory(for event: ReelInteractionEvent, to newCategory: String) {
        let dayID = AppConstants.dayIdentifier(for: event.timestamp)
        store.updateReelEvent(id: event.id, on: dayID) { existing in
            existing.inferredCategory = newCategory
        }
        refreshAll()
    }

    func deleteEvent(_ event: ReelInteractionEvent) {
        let dayID = AppConstants.dayIdentifier(for: event.timestamp)
        store.deleteReelEvent(id: event.id, on: dayID)
        refreshAll()
    }

    // MARK: - Data Management

    func seedSampleData() {
        store.seedSampleData()
        statusBannerMessage = "Loaded 7 days of sample Reels analytics."
        refreshAll()
    }

    func resetTodayData() {
        store.resetDay()
        if shieldCurrentlyApplied {
            screenTimeManager.clearShield()
        }
        statusBannerMessage = "Today's stats cleared."
        refreshAll()
    }

    func resetAllData() {
        store.resetAllData()
        if shieldCurrentlyApplied {
            screenTimeManager.clearShield()
        }
        statusBannerMessage = "All local data cleared."
        refreshAll()
    }

    func exportJSONString() -> String {
        guard let data = store.exportSnapshotJSON(),
              let json = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return json
    }
}
