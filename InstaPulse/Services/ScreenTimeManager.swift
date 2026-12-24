import Foundation
import FamilyControls
import DeviceActivity
import ManagedSettings

/// Manages `FamilyControls` authorization, daily `DeviceActivitySchedule` registration,
/// and `ManagedSettings` shield application/clearing.
@MainActor
final class ScreenTimeManager {
    #if FAMILY_CONTROLS_ENABLED
    private let activityCenter = DeviceActivityCenter()
    private let managedSettings = ManagedSettingsStore(
        named: ManagedSettingsStore.Name(ScreenTimeIdentifiers.shieldStoreNameRaw)
    )
    #endif
    private let store: SharedStore

    init(store: SharedStore = .shared) {
        self.store = store
    }

    var isSupported: Bool {
        AppConstants.isFamilyControlsCompiledIn
    }

    var authorizationStatus: AuthorizationStatus {
        #if FAMILY_CONTROLS_ENABLED
        return AuthorizationCenter.shared.authorizationStatus
        #else
        return .notDetermined
        #endif
    }

    var isAuthorized: Bool {
        #if FAMILY_CONTROLS_ENABLED
        return authorizationStatus == .approved
        #else
        return false
        #endif
    }

    func requestAuthorization() async throws {
        #if FAMILY_CONTROLS_ENABLED
        try await AuthorizationCenter.shared.requestAuthorization(for: .individual)
        #else
        throw ScreenTimeError.entitlementUnavailable
        #endif
    }

    func loadSelection() -> FamilyActivitySelection {
        ScreenTimeSelectionStore.loadSelection(from: store)
    }

    func saveSelection(_ selection: FamilyActivitySelection) {
        ScreenTimeSelectionStore.saveSelection(selection, to: store)
    }

    var hasSelectedApps: Bool {
        ScreenTimeSelectionStore.hasSelection(in: store)
    }

    /// Registers a repeating daily schedule (00:00–23:59) with cumulative threshold events
    /// for both milestone duration estimates and the user's configured daily limit.
    func startDailyMonitoring(
        selection: FamilyActivitySelection? = nil,
        limitMinutes: Int? = nil
    ) throws {
        #if FAMILY_CONTROLS_ENABLED
        let activeSelection = selection ?? loadSelection()
        let hasTarget = !activeSelection.applicationTokens.isEmpty
            || !activeSelection.categoryTokens.isEmpty
            || !activeSelection.webDomainTokens.isEmpty

        guard hasTarget else {
            throw ScreenTimeError.noAppSelected
        }

        let targetLimit = max(15, limitMinutes ?? store.dailyLimitMinutes)
        store.dailyLimitMinutes = targetLimit

        let schedule = DeviceActivitySchedule(
            intervalStart: DateComponents(hour: 0, minute: 0),
            intervalEnd: DateComponents(hour: 23, minute: 59),
            repeats: true
        )

        var events: [DeviceActivityEvent.Name: DeviceActivityEvent] = [:]

        // Primary threshold event for the user's configured limit (default 60 minutes).
        events[ScreenTimeIdentifiers.limitEvent] = DeviceActivityEvent(
            applications: activeSelection.applicationTokens,
            categories: activeSelection.categoryTokens,
            webDomains: activeSelection.webDomainTokens,
            threshold: DateComponents(minute: targetLimit)
        )

        // Discrete milestone events for passive background duration tracking.
        for minutes in ScreenTimeIdentifiers.milestoneMinutes {
            events[ScreenTimeIdentifiers.milestoneEventName(for: minutes)] = DeviceActivityEvent(
                applications: activeSelection.applicationTokens,
                categories: activeSelection.categoryTokens,
                webDomains: activeSelection.webDomainTokens,
                threshold: DateComponents(minute: minutes)
            )
        }

        activityCenter.stopMonitoring([ScreenTimeIdentifiers.dailyActivity])
        try activityCenter.startMonitoring(
            ScreenTimeIdentifiers.dailyActivity,
            during: schedule,
            events: events
        )
        #else
        if let limitMinutes {
            store.dailyLimitMinutes = max(15, limitMinutes)
        }
        throw ScreenTimeError.entitlementUnavailable
        #endif
    }

    func stopMonitoring() {
        #if FAMILY_CONTROLS_ENABLED
        activityCenter.stopMonitoring([ScreenTimeIdentifiers.dailyActivity])
        #endif
    }

    func clearShield() {
        #if FAMILY_CONTROLS_ENABLED
        managedSettings.clearAllSettings()
        #endif
        store.shieldCurrentlyApplied = false
    }

    func applyShieldNow() {
        #if FAMILY_CONTROLS_ENABLED
        let selection = loadSelection()
        let hasApps = !selection.applicationTokens.isEmpty
        let hasCategories = !selection.categoryTokens.isEmpty
        let hasDomains = !selection.webDomainTokens.isEmpty
        guard hasApps || hasCategories || hasDomains else { return }

        managedSettings.shield.applications = hasApps ? selection.applicationTokens : nil
        managedSettings.shield.applicationCategories = hasCategories ? .specific(selection.categoryTokens) : nil
        managedSettings.shield.webDomains = hasDomains ? selection.webDomainTokens : nil
        store.shieldCurrentlyApplied = true
        #endif
    }

    enum ScreenTimeError: LocalizedError {
        case noAppSelected
        case entitlementUnavailable

        var errorDescription: String? {
            switch self {
            case .noAppSelected:
                return "Please select Instagram (or at least one app) using the Screen Time picker first."
            case .entitlementUnavailable:
                return "Screen Time monitoring requires Apple's Family Controls entitlement (paid Developer account). Active Reels tracking and local analytics remain fully available."
            }
        }
    }
}
