import Foundation
import DeviceActivity

/// Screen Time schedule & event identifiers shared ONLY between `InstaPulse`
/// and `ActivityMonitorExtension` (not linked into `BroadcastUploadExtension`).
public enum ScreenTimeIdentifiers {
    public static let dailyActivity = DeviceActivityName("com.personal.instapulse.daily")
    public static let limitEvent = DeviceActivityEvent.Name("com.personal.instapulse.limit")
    public static let shieldStoreNameRaw = "com.personal.instapulse.shield"

    /// Prefix used for milestone events that approximate cumulative daily minutes in the background.
    public static let milestonePrefix = "com.personal.instapulse.milestone."

    /// Discrete cumulative-minute milestones registered with `DeviceActivityCenter`.
    /// Keeping the count small (<= 12) stays well within system monitoring limits.
    public static let milestoneMinutes: [Int] = [15, 30, 45, 60, 75, 90, 120, 150, 180, 210, 240]

    public static func milestoneEventName(for minutes: Int) -> DeviceActivityEvent.Name {
        DeviceActivityEvent.Name("\(milestonePrefix)\(minutes)")
    }

    /// Parses the minute count out of a milestone event name, if applicable.
    public static func minutes(from eventName: DeviceActivityEvent.Name) -> Int? {
        let raw = eventName.rawValue
        guard raw.hasPrefix(milestonePrefix) else { return nil }
        return Int(raw.dropFirst(milestonePrefix.count))
    }
}
