import Foundation
import DeviceActivity
import ManagedSettings
import FamilyControls
import UserNotifications

/// Passive background monitor invoked by iOS Screen Time when the daily Instagram
/// schedule starts, ends, or crosses registered cumulative duration thresholds.
final class DeviceActivityMonitorExtension: DeviceActivityMonitor {
    private let store = SharedStore.shared

    #if FAMILY_CONTROLS_ENABLED
    private lazy var managedSettings = ManagedSettingsStore(
        named: ManagedSettingsStore.Name(ScreenTimeIdentifiers.shieldStoreNameRaw)
    )
    #endif

    override func intervalDidStart(for activity: DeviceActivityName) {
        super.intervalDidStart(for: activity)
        guard activity == ScreenTimeIdentifiers.dailyActivity else { return }

        let todayID = AppConstants.dayIdentifier()
        store.resetDailyAlertFlagIfNewDay(dayID: todayID)

        // Automatically lift yesterday's shield when the new daily window begins.
        if store.shieldCurrentlyApplied {
            #if FAMILY_CONTROLS_ENABLED
            managedSettings.clearAllSettings()
            #endif
            store.shieldCurrentlyApplied = false
        }
    }

    override func intervalDidEnd(for activity: DeviceActivityName) {
        super.intervalDidEnd(for: activity)
        guard activity == ScreenTimeIdentifiers.dailyActivity else { return }

        if store.shieldCurrentlyApplied {
            #if FAMILY_CONTROLS_ENABLED
            managedSettings.clearAllSettings()
            #endif
            store.shieldCurrentlyApplied = false
        }
    }

    override func eventDidReachThreshold(_ event: DeviceActivityEvent.Name, activity: DeviceActivityName) {
        super.eventDidReachThreshold(event, activity: activity)
        guard activity == ScreenTimeIdentifiers.dailyActivity else { return }

        let todayID = AppConstants.dayIdentifier()
        let limitMinutes = store.dailyLimitMinutes

        if event == ScreenTimeIdentifiers.limitEvent {
            store.recordUsageMilestone(minutes: limitMinutes, for: todayID)
            handleLimitReached(limitMinutes: limitMinutes, dayID: todayID)
            return
        }

        if let milestoneMinutes = ScreenTimeIdentifiers.minutes(from: event) {
            store.recordUsageMilestone(minutes: milestoneMinutes, for: todayID)
            if milestoneMinutes >= limitMinutes {
                handleLimitReached(limitMinutes: limitMinutes, dayID: todayID)
            }
        }
    }

    // MARK: - Limit Enforcement & Local Notification

    private func handleLimitReached(limitMinutes: Int, dayID: String) {
        guard !store.hasSentOneHourAlert(for: dayID) else {
            // Re-ensure shield if user enabled auto-shield after alert was already sent.
            if store.autoShieldEnabled && !store.shieldCurrentlyApplied {
                applyShieldIfConfigured()
            }
            return
        }

        store.markOneHourAlertSent(for: dayID)
        postLimitNotification(limitMinutes: limitMinutes)

        if store.autoShieldEnabled {
            applyShieldIfConfigured()
        }
    }

    private func postLimitNotification(limitMinutes: Int) {
        let content = UNMutableNotificationContent()
        if limitMinutes == 60 {
            content.title = "1-Hour Instagram Limit Reached"
            content.body = "Instagram Alert: You have completed 1 hour on Instagram today."
        } else {
            let formatted = AppConstants.formatDuration(minutes: limitMinutes)
            content.title = "\(formatted) Instagram Limit Reached"
            content.body = "Instagram Alert: You have completed \(formatted) on Instagram today."
        }
        content.sound = .default
        content.interruptionLevel = .timeSensitive

        let request = UNNotificationRequest(
            identifier: AppConstants.oneHourAlertNotificationID,
            content: content,
            trigger: nil // Immediate delivery
        )

        UNUserNotificationCenter.current().add(request) { _ in
            // Extension lifecycle is short-lived; failure to post usually means notification permission was denied.
        }
    }

    private func applyShieldIfConfigured() {
        #if FAMILY_CONTROLS_ENABLED
        let selection = ScreenTimeSelectionStore.loadSelection(from: store)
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
}
