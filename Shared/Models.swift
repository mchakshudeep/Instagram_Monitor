import Foundation

/// Aggregated daily Instagram usage and Reels interaction summary stored in the shared App Group.
public struct DailyUsageStats: Codable, Identifiable, Equatable, Sendable {
    public var id: String // "YYYY-MM-DD"
    public var totalMinutes: Int
    public var oneHourAlertSent: Bool
    public var reelsScrolled: Int
    public var likedCount: Int
    public var categoryCounts: [String: Int] // e.g., ["Tech & AI": 14, "Comedy & Memes": 22]

    public init(
        id: String = AppConstants.dayIdentifier(),
        totalMinutes: Int = 0,
        oneHourAlertSent: Bool = false,
        reelsScrolled: Int = 0,
        likedCount: Int = 0,
        categoryCounts: [String: Int] = [:]
    ) {
        self.id = id
        self.totalMinutes = totalMinutes
        self.oneHourAlertSent = oneHourAlertSent
        self.reelsScrolled = reelsScrolled
        self.likedCount = likedCount
        self.categoryCounts = categoryCounts
    }

    public static func empty(for dayID: String = AppConstants.dayIdentifier()) -> DailyUsageStats {
        DailyUsageStats(id: dayID)
    }

    /// Top content categories sorted descending by interaction count.
    public var sortedCategories: [(category: String, count: Int)] {
        categoryCounts
            .map { (category: $0.key, count: $0.value) }
            .sorted { lhs, rhs in
                if lhs.count != rhs.count { return lhs.count > rhs.count }
                return lhs.category < rhs.category
            }
    }

    /// Formatted duration string (e.g., "1h 24m").
    public var formattedDuration: String {
        AppConstants.formatDuration(minutes: totalMinutes)
    }
}

/// A single Reel detected during an active ReplayKit capture session.
public struct ReelInteractionEvent: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var timestamp: Date
    public var creatorHandle: String
    public var captionSnippet: String
    public var isLiked: Bool
    public var inferredCategory: String

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        creatorHandle: String,
        captionSnippet: String,
        isLiked: Bool = false,
        inferredCategory: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.creatorHandle = creatorHandle
        self.captionSnippet = captionSnippet
        self.isLiked = isLiked
        self.inferredCategory = inferredCategory
    }

    /// Normalized creator handle guaranteed to start with "@" when non-empty.
    public var displayHandle: String {
        let trimmed = creatorHandle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "@unknown" }
        return trimmed.hasPrefix("@") ? trimmed : "@\(trimmed)"
    }
}

/// Lifecycle state reported by the BroadcastUploadExtension into the shared App Group defaults.
public enum BroadcastSessionState: String, Codable, Sendable {
    case idle
    case starting
    case active
    case paused
    case finished
    case failed
}

/// Exportable snapshot of InstaPulse local data.
public struct InstaPulseExportSnapshot: Codable, Sendable {
    public var exportedAt: Date
    public var dailyStats: [DailyUsageStats]
    public var eventsByDay: [String: [ReelInteractionEvent]]

    public init(
        exportedAt: Date = Date(),
        dailyStats: [DailyUsageStats],
        eventsByDay: [String: [ReelInteractionEvent]]
    ) {
        self.exportedAt = exportedAt
        self.dailyStats = dailyStats
        self.eventsByDay = eventsByDay
    }
}

/// User-adjustable calibration settings for the BroadcastUploadExtension heart icon check.
public struct CaptureCalibrationSettings: Codable, Equatable, Sendable {
    /// Minimum ratio (0.10...0.60) of high-saturation red pixels inside the Like heart box.
    public var redRatioThreshold: Double
    /// Vertical offset (-0.12...0.12) in normalized screen height to adjust for device screen ratios.
    public var heartBoxVerticalOffset: Double

    public init(
        redRatioThreshold: Double = AppConstants.defaultRedHeartRatioThreshold,
        heartBoxVerticalOffset: Double = AppConstants.defaultHeartBoxVerticalOffset
    ) {
        self.redRatioThreshold = min(max(redRatioThreshold, 0.10), 0.60)
        self.heartBoxVerticalOffset = min(max(heartBoxVerticalOffset, -0.12), 0.12)
    }
}
