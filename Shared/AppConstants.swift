import Foundation

/// Central constants shared across the main app and both extensions.
/// Keep this file free of heavy framework imports so every target can link it cleanly.
public enum AppConstants {
    /// Shared App Group container identifier configured in all three targets' entitlements.
    public static let appGroupID = "group.com.personal.instapulse"

    /// Bundle identifiers used for inter-target coordination (e.g., RPSystemBroadcastPickerView).
    public static let mainAppBundleID = "com.personal.instapulse"
    public static let activityMonitorBundleID = "com.personal.instapulse.ActivityMonitorExtension"
    public static let broadcastExtensionBundleID = "com.personal.instapulse.BroadcastUploadExtension"

    /// Storage layout inside the App Group container.
    public static let storeDirectoryName = "InstaPulseStore"
    public static let eventsDirectoryName = "events"
    public static let dailyStatsFileName = "daily_stats.json"
    public static let lockFileName = "store.lock"

    /// Default daily Screen Time limit in minutes (1 hour).
    public static let defaultDailyLimitMinutes = 60

    /// True only when compiled with `-DFAMILY_CONTROLS_ENABLED` (paid Apple Developer account
    /// with approved `com.apple.developer.family-controls` entitlement).
    public static var isFamilyControlsCompiledIn: Bool {
        #if FAMILY_CONTROLS_ENABLED
        return true
        #else
        return false
        #endif
    }

    /// Retention limits to keep disk and extension memory footprints bounded.
    public static let maxStoredDays = 60
    public static let maxEventsPerDay = 600

    /// Frame capture throttling & vision parameters (tuned for the ~50 MB broadcast extension cap).
    public static let frameSamplingIntervalSeconds: TimeInterval = 0.8
    public static let defaultRedHeartRatioThreshold: Double = 0.25
    public static let defaultHeartBoxVerticalOffset: Double = 0.0
    public static let broadcastHeartbeatStaleSeconds: TimeInterval = 10.0

    /// Notification identifiers.
    public static let oneHourAlertNotificationID = "com.personal.instapulse.one-hour-alert"
    public static let testNotificationID = "com.personal.instapulse.test-notification"

    /// UserDefaults keys stored in `UserDefaults(suiteName: appGroupID)`.
    public enum DefaultsKey {
        public static let onboardingCompleted = "onboardingCompleted"
        public static let selectedActivitySelectionData = "selectedFamilyActivitySelectionData"
        public static let autoShieldEnabled = "autoShieldEnabled"
        public static let dailyLimitMinutes = "dailyLimitMinutes"
        public static let shieldCurrentlyApplied = "shieldCurrentlyApplied"
        public static let oneHourAlertSentDate = "oneHourAlertSentDate"
        public static let lastBroadcastState = "lastBroadcastState"
        public static let lastBroadcastHeartbeat = "lastBroadcastHeartbeat"
        public static let lastBroadcastError = "lastBroadcastError"
        public static let heartRedRatioThreshold = "heartRedRatioThreshold"
        public static let heartBoxVerticalOffset = "heartBoxVerticalOffset"
        public static let lastReelsDetectedAt = "lastReelsDetectedAt"
    }

    /// Date key helper producing "YYYY-MM-DD" in the user's local calendar.
    public static func dayIdentifier(for date: Date = Date(), calendar: Calendar = .current) -> String {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        let year = components.year ?? 1970
        let month = components.month ?? 1
        let day = components.day ?? 1
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    /// Parses a "YYYY-MM-DD" day identifier back into a local start-of-day `Date`.
    public static func date(fromDayIdentifier id: String, calendar: Calendar = .current) -> Date? {
        let parts = id.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]) else {
            return nil
        }
        return calendar.date(from: DateComponents(year: year, month: month, day: day))
    }

    /// Returns the last `count` day identifiers ordered oldest → newest (ending with today).
    public static func recentDayIdentifiers(count: Int, endingAt date: Date = Date(), calendar: Calendar = .current) -> [String] {
        guard count > 0 else { return [] }
        return (0..<count).reversed().compactMap { offset in
            guard let dayDate = calendar.date(byAdding: .day, value: -offset, to: date) else {
                return nil
            }
            return dayIdentifier(for: dayDate, calendar: calendar)
        }
    }

    /// Formats minutes into a concise display string such as "1h 24m", "45m", or "0m".
    public static func formatDuration(minutes: Int) -> String {
        let clamped = max(0, minutes)
        let hours = clamped / 60
        let remainingMinutes = clamped % 60
        if hours == 0 {
            return "\(remainingMinutes)m"
        } else if remainingMinutes == 0 {
            return "\(hours)h"
        } else {
            return "\(hours)h \(remainingMinutes)m"
        }
    }
}
