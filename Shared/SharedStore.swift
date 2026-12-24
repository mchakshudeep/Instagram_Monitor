import Foundation
import Darwin

/// Cross-process, thread-safe local persistence layer stored inside the shared App Group container.
/// Uses a POSIX `flock` advisory lock around fast atomic JSON read-modify-write operations so
/// `InstaPulse`, `ActivityMonitorExtension`, and `BroadcastUploadExtension` never corrupt files.
///
/// Events are partitioned per day (`events/YYYY-MM-DD.json`) so the BroadcastUploadExtension
/// stays well within iOS's ~50 MB extension memory budget.
public final class SharedStore: @unchecked Sendable {
    public static let shared = SharedStore()

    private let fileManager: FileManager
    private let appGroupID: String
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private let inProcessLock = NSLock()

    public let defaults: UserDefaults?

    public static func resolvedAppGroupID() -> String {
        if let groups = Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String],
           let first = groups.first, !first.isEmpty {
            return first
        }
        return AppConstants.appGroupID
    }

    public init(appGroupID: String = SharedStore.resolvedAppGroupID(), fileManager: FileManager = .default) {
        self.appGroupID = appGroupID
        self.fileManager = fileManager
        self.defaults = UserDefaults(suiteName: appGroupID)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        self.encoder = encoder

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self.decoder = decoder
    }

    // MARK: - Paths

    /// Resolves the App Group container directory, falling back to Application Support if
    /// misconfigured (useful for SwiftUI Previews before entitlements are provisioned).
    public var containerDirectoryURL: URL? {
        if let groupURL = fileManager.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) {
            return groupURL.appendingPathComponent(AppConstants.storeDirectoryName, isDirectory: true)
        }
        guard let fallback = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        return fallback.appendingPathComponent(AppConstants.storeDirectoryName, isDirectory: true)
    }

    public var isUsingAppGroupContainer: Bool {
        fileManager.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) != nil
    }

    private func ensureDirectoriesExist() -> URL? {
        guard let root = containerDirectoryURL else { return nil }
        let eventsDir = root.appendingPathComponent(AppConstants.eventsDirectoryName, isDirectory: true)
        do {
            try fileManager.createDirectory(at: eventsDir, withIntermediateDirectories: true)
            return root
        } catch {
            return nil
        }
    }

    private func statsFileURL(in root: URL) -> URL {
        root.appendingPathComponent(AppConstants.dailyStatsFileName)
    }

    private func eventsFileURL(in root: URL, for dayID: String) -> URL {
        root
            .appendingPathComponent(AppConstants.eventsDirectoryName, isDirectory: true)
            .appendingPathComponent("\(dayID).json")
    }

    private func lockFileURL(in root: URL) -> URL {
        root.appendingPathComponent(AppConstants.lockFileName)
    }

    // MARK: - Cross-Process File Locking

    private func withFileLock<T>(_ block: (URL) -> T) -> T? {
        inProcessLock.lock()
        defer { inProcessLock.unlock() }

        guard let root = ensureDirectoriesExist() else { return nil }
        let lockURL = lockFileURL(in: root)
        let fd = open(lockURL.path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard fd >= 0 else {
            return block(root)
        }
        defer {
            flock(fd, LOCK_UN)
            close(fd)
        }
        flock(fd, LOCK_EX)
        return block(root)
    }

    // MARK: - Low-level Read/Write (call only while holding lock)

    private func readAllStatsLocked(in root: URL) -> [String: DailyUsageStats] {
        let url = statsFileURL(in: root)
        guard fileManager.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let decoded = try? decoder.decode([String: DailyUsageStats].self, from: data) else {
            return [:]
        }
        return decoded
    }

    private func writeAllStatsLocked(_ stats: [String: DailyUsageStats], in root: URL) {
        var pruned = stats
        if pruned.count > AppConstants.maxStoredDays {
            let keepKeys = Set(pruned.keys.sorted(by: >).prefix(AppConstants.maxStoredDays))
            pruned = pruned.filter { keepKeys.contains($0.key) }
        }
        guard let data = try? encoder.encode(pruned) else { return }
        try? data.write(to: statsFileURL(in: root), options: [.atomic])
    }

    private func readEventsLocked(for dayID: String, in root: URL) -> [ReelInteractionEvent] {
        let url = eventsFileURL(in: root, for: dayID)
        guard fileManager.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let decoded = try? decoder.decode([ReelInteractionEvent].self, from: data) else {
            return []
        }
        return decoded
    }

    private func writeEventsLocked(_ events: [ReelInteractionEvent], for dayID: String, in root: URL) {
        let capped: [ReelInteractionEvent]
        if events.count > AppConstants.maxEventsPerDay {
            capped = Array(events.suffix(AppConstants.maxEventsPerDay))
        } else {
            capped = events
        }
        guard let data = try? encoder.encode(capped) else { return }
        try? data.write(to: eventsFileURL(in: root, for: dayID), options: [.atomic])
    }

    // MARK: - Daily Stats Operations

    public func loadDailyStats(for dayID: String = AppConstants.dayIdentifier()) -> DailyUsageStats {
        withFileLock { root in
            readAllStatsLocked(in: root)[dayID] ?? .empty(for: dayID)
        } ?? .empty(for: dayID)
    }

    public func loadRecentDailyStats(days: Int = 7, endingAt date: Date = Date()) -> [DailyUsageStats] {
        let dayIDs = AppConstants.recentDayIdentifiers(count: days, endingAt: date)
        let map: [String: DailyUsageStats] = withFileLock { root in
            readAllStatsLocked(in: root)
        } ?? [:]
        return dayIDs.map { map[$0] ?? .empty(for: $0) }
    }

    @discardableResult
    public func mutateDailyStats(
        for dayID: String = AppConstants.dayIdentifier(),
        _ transform: (inout DailyUsageStats) -> Void
    ) -> DailyUsageStats {
        withFileLock { root in
            var all = readAllStatsLocked(in: root)
            var stats = all[dayID] ?? .empty(for: dayID)
            transform(&stats)
            all[dayID] = stats
            writeAllStatsLocked(all, in: root)
            return stats
        } ?? .empty(for: dayID)
    }

    /// Updates cumulative passive usage minutes monotonically for the given day.
    @discardableResult
    public func recordUsageMilestone(minutes: Int, for dayID: String = AppConstants.dayIdentifier()) -> DailyUsageStats {
        mutateDailyStats(for: dayID) { stats in
            stats.totalMinutes = max(stats.totalMinutes, minutes)
        }
    }

    /// Marks the 1-hour alert as sent for today in both the JSON store and App Group defaults.
    public func hasSentOneHourAlert(for dayID: String = AppConstants.dayIdentifier()) -> Bool {
        if defaults?.string(forKey: AppConstants.DefaultsKey.oneHourAlertSentDate) == dayID {
            return true
        }
        return loadDailyStats(for: dayID).oneHourAlertSent
    }

    public func markOneHourAlertSent(for dayID: String = AppConstants.dayIdentifier()) {
        defaults?.set(dayID, forKey: AppConstants.DefaultsKey.oneHourAlertSentDate)
        mutateDailyStats(for: dayID) { stats in
            stats.oneHourAlertSent = true
        }
    }

    public func resetDailyAlertFlagIfNewDay(dayID: String = AppConstants.dayIdentifier()) {
        if defaults?.string(forKey: AppConstants.DefaultsKey.oneHourAlertSentDate) != dayID {
            defaults?.removeObject(forKey: AppConstants.DefaultsKey.oneHourAlertSentDate)
        }
        _ = mutateDailyStats(for: dayID) { stats in
            // Ensure today's record exists without overwriting any existing progress.
            stats.id = dayID
        }
    }

    // MARK: - Reel Event Operations

    public func loadEvents(for dayID: String = AppConstants.dayIdentifier()) -> [ReelInteractionEvent] {
        withFileLock { root in
            readEventsLocked(for: dayID, in: root)
        } ?? []
    }

    public func loadRecentEvents(days: Int = 7, endingAt date: Date = Date()) -> [ReelInteractionEvent] {
        let dayIDs = AppConstants.recentDayIdentifiers(count: days, endingAt: date)
        return withFileLock { root in
            dayIDs.flatMap { readEventsLocked(for: $0, in: root) }
                .sorted { $0.timestamp > $1.timestamp }
        } ?? []
    }

    /// Persists a newly detected Reel event and updates `reelsScrolled`, `likedCount`, and `categoryCounts`.
    public func recordNewReelEvent(_ event: ReelInteractionEvent) {
        let dayID = AppConstants.dayIdentifier(for: event.timestamp)
        _ = withFileLock { root in
            var events = readEventsLocked(for: dayID, in: root)
            events.append(event)
            writeEventsLocked(events, for: dayID, in: root)

            var allStats = readAllStatsLocked(in: root)
            var stats = allStats[dayID] ?? .empty(for: dayID)
            stats.reelsScrolled += 1
            if event.isLiked {
                stats.likedCount += 1
            }
            stats.categoryCounts[event.inferredCategory, default: 0] += 1
            allStats[dayID] = stats
            writeAllStatsLocked(allStats, in: root)
        }
    }

    /// Updates an existing Reel event (e.g., marking it liked, improving its caption, or recategorizing)
    /// and keeps `DailyUsageStats` counters consistent.
    public func updateReelEvent(id: UUID, on dayID: String = AppConstants.dayIdentifier(), _ transform: (inout ReelInteractionEvent) -> Void) {
        _ = withFileLock { root in
            var events = readEventsLocked(for: dayID, in: root)
            guard let index = events.firstIndex(where: { $0.id == id }) else { return }

            let previous = events[index]
            var updated = previous
            transform(&updated)
            events[index] = updated
            writeEventsLocked(events, for: dayID, in: root)

            var allStats = readAllStatsLocked(in: root)
            var stats = allStats[dayID] ?? .empty(for: dayID)
            if !previous.isLiked && updated.isLiked {
                stats.likedCount += 1
            } else if previous.isLiked && !updated.isLiked {
                stats.likedCount = max(0, stats.likedCount - 1)
            }
            if previous.inferredCategory != updated.inferredCategory {
                let prevCount = max(0, (stats.categoryCounts[previous.inferredCategory] ?? 1) - 1)
                if prevCount == 0 {
                    stats.categoryCounts.removeValue(forKey: previous.inferredCategory)
                } else {
                    stats.categoryCounts[previous.inferredCategory] = prevCount
                }
                stats.categoryCounts[updated.inferredCategory, default: 0] += 1
            }
            allStats[dayID] = stats
            writeAllStatsLocked(allStats, in: root)
        }
    }

    /// Deletes a single Reel event and adjusts the corresponding day's counters.
    public func deleteReelEvent(id: UUID, on dayID: String = AppConstants.dayIdentifier()) {
        _ = withFileLock { root in
            var events = readEventsLocked(for: dayID, in: root)
            guard let index = events.firstIndex(where: { $0.id == id }) else { return }
            let removed = events.remove(at: index)
            writeEventsLocked(events, for: dayID, in: root)

            var allStats = readAllStatsLocked(in: root)
            var stats = allStats[dayID] ?? .empty(for: dayID)
            stats.reelsScrolled = max(0, stats.reelsScrolled - 1)
            if removed.isLiked {
                stats.likedCount = max(0, stats.likedCount - 1)
            }
            let updatedCategoryCount = max(0, (stats.categoryCounts[removed.inferredCategory] ?? 1) - 1)
            if updatedCategoryCount == 0 {
                stats.categoryCounts.removeValue(forKey: removed.inferredCategory)
            } else {
                stats.categoryCounts[removed.inferredCategory] = updatedCategoryCount
            }
            allStats[dayID] = stats
            writeAllStatsLocked(allStats, in: root)
        }
    }

    // MARK: - Maintenance & Export

    public func resetDay(dayID: String = AppConstants.dayIdentifier()) {
        _ = withFileLock { root in
            var allStats = readAllStatsLocked(in: root)
            allStats[dayID] = .empty(for: dayID)
            writeAllStatsLocked(allStats, in: root)

            let url = eventsFileURL(in: root, for: dayID)
            try? fileManager.removeItem(at: url)
        }
        if defaults?.string(forKey: AppConstants.DefaultsKey.oneHourAlertSentDate) == dayID {
            defaults?.removeObject(forKey: AppConstants.DefaultsKey.oneHourAlertSentDate)
        }
        clearDarwinIPCSyncBaseline()
        DarwinIPCBridge.resetCounters()
    }

    public func resetAllData() {
        _ = withFileLock { root in
            try? fileManager.removeItem(at: statsFileURL(in: root))
            let eventsDir = root.appendingPathComponent(AppConstants.eventsDirectoryName, isDirectory: true)
            if let files = try? fileManager.contentsOfDirectory(at: eventsDir, includingPropertiesForKeys: nil) {
                for file in files {
                    try? fileManager.removeItem(at: file)
                }
            }
        }
        defaults?.removeObject(forKey: AppConstants.DefaultsKey.oneHourAlertSentDate)
        defaults?.removeObject(forKey: AppConstants.DefaultsKey.lastBroadcastState)
        defaults?.removeObject(forKey: AppConstants.DefaultsKey.lastBroadcastHeartbeat)
        defaults?.removeObject(forKey: AppConstants.DefaultsKey.lastBroadcastError)
        clearDarwinIPCSyncBaseline()
        DarwinIPCBridge.resetCounters()
    }

    // MARK: - Darwin IPC Fallback Sync (Free Apple IDs without App Groups)

    private enum IPCBaselineKey {
        static let dayKey = "instapulse.ipcBaseline.dayKey"
        static let reels = "instapulse.ipcBaseline.reels"
        static let likes = "instapulse.ipcBaseline.likes"
        static let seconds = "instapulse.ipcBaseline.seconds"
        static let categories = "instapulse.ipcBaseline.categories"
    }

    private func clearDarwinIPCSyncBaseline() {
        let local = UserDefaults.standard
        local.removeObject(forKey: IPCBaselineKey.dayKey)
        local.removeObject(forKey: IPCBaselineKey.reels)
        local.removeObject(forKey: IPCBaselineKey.likes)
        local.removeObject(forKey: IPCBaselineKey.seconds)
        local.removeObject(forKey: IPCBaselineKey.categories)
    }

    /// Merges counter deltas published by `BroadcastUploadExtension` via `DarwinIPCBridge`
    /// into the main app's local JSON store when App Groups are unavailable.
    @discardableResult
    public func syncFromDarwinIPC() -> DarwinIPCSnapshot {
        let snapshot = DarwinIPCBridge.readSnapshot()
        let todayKey = DarwinIPCBridge.numericDayKey()
        guard snapshot.dayKey == todayKey else {
            return snapshot
        }

        let local = UserDefaults.standard
        let storedDayKey = UInt32(max(0, local.integer(forKey: IPCBaselineKey.dayKey)))
        let isSameDay = storedDayKey == todayKey

        let prevReels = isSameDay ? local.integer(forKey: IPCBaselineKey.reels) : 0
        let prevLikes = isSameDay ? local.integer(forKey: IPCBaselineKey.likes) : 0
        let prevSeconds = isSameDay ? local.integer(forKey: IPCBaselineKey.seconds) : 0
        let prevCats: [String: Int] = {
            guard isSameDay,
                  let data = local.data(forKey: IPCBaselineKey.categories),
                  let decoded = try? JSONDecoder().decode([String: Int].self, from: data) else {
                return [:]
            }
            return decoded
        }()

        // If the device rebooted or counters were reset, treat current snapshot as a fresh baseline.
        let reelsDelta = snapshot.reelsScrolled >= prevReels ? (snapshot.reelsScrolled - prevReels) : snapshot.reelsScrolled
        let likesDelta = snapshot.likedCount >= prevLikes ? (snapshot.likedCount - prevLikes) : snapshot.likedCount
        let secondsDelta = snapshot.activeSeconds >= prevSeconds ? (snapshot.activeSeconds - prevSeconds) : snapshot.activeSeconds

        var catDeltas: [String: Int] = [:]
        for (category, count) in snapshot.categoryCounts {
            let previous = prevCats[category] ?? 0
            let delta = count >= previous ? (count - previous) : count
            if delta > 0 {
                catDeltas[category] = delta
            }
        }

        let hasDelta = reelsDelta > 0 || likesDelta > 0 || secondsDelta > 0 || !catDeltas.isEmpty
        if hasDelta {
            let todayID = AppConstants.dayIdentifier()
            let totalSyncedSeconds = snapshot.activeSeconds
            mutateDailyStats(for: todayID) { stats in
                stats.reelsScrolled += reelsDelta
                stats.likedCount += likesDelta
                let trackedMinutes = totalSyncedSeconds / 60
                if secondsDelta > 0 {
                    // Add newly elapsed session minutes accurately while preserving higher Screen Time totals.
                    let prevMinutes = prevSeconds / 60
                    let currentMinutes = snapshot.activeSeconds / 60
                    if currentMinutes > prevMinutes {
                        stats.totalMinutes += (currentMinutes - prevMinutes)
                    } else if stats.totalMinutes == 0 && trackedMinutes > 0 {
                        stats.totalMinutes = trackedMinutes
                    }
                }
                for (category, delta) in catDeltas {
                    stats.categoryCounts[category, default: 0] += delta
                }
            }
        }

        local.set(Int(todayKey), forKey: IPCBaselineKey.dayKey)
        local.set(snapshot.reelsScrolled, forKey: IPCBaselineKey.reels)
        local.set(snapshot.likedCount, forKey: IPCBaselineKey.likes)
        local.set(snapshot.activeSeconds, forKey: IPCBaselineKey.seconds)
        if let catData = try? JSONEncoder().encode(snapshot.categoryCounts) {
            local.set(catData, forKey: IPCBaselineKey.categories)
        }

        return snapshot
    }

    public func exportSnapshotJSON() -> Data? {
        let snapshot: InstaPulseExportSnapshot? = withFileLock { root in
            let allStats = readAllStatsLocked(in: root)
                .values
                .sorted { $0.id > $1.id }
            let eventsDir = root.appendingPathComponent(AppConstants.eventsDirectoryName, isDirectory: true)
            var eventsByDay: [String: [ReelInteractionEvent]] = [:]
            if let files = try? fileManager.contentsOfDirectory(at: eventsDir, includingPropertiesForKeys: nil) {
                for file in files where file.pathExtension == "json" {
                    let dayID = file.deletingPathExtension().lastPathComponent
                    eventsByDay[dayID] = readEventsLocked(for: dayID, in: root)
                }
            }
            return InstaPulseExportSnapshot(dailyStats: allStats, eventsByDay: eventsByDay)
        }
        guard let snapshot else { return nil }
        let prettyEncoder = JSONEncoder()
        prettyEncoder.dateEncodingStrategy = .iso8601
        prettyEncoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? prettyEncoder.encode(snapshot)
    }

    /// Populates realistic local demo data so the dashboard and charts can be verified immediately.
    public func seedSampleData() {
        let calendar = Calendar.current
        let today = Date()

        let sampleDayConfigs: [(offset: Int, minutes: Int, reels: Int, likes: Int, categories: [String: Int])] = [
            (-6, 42, 34, 6, ["Tech & AI": 11, "Comedy & Memes": 9, "Fitness": 7, "News": 4, "Finance": 3]),
            (-5, 68, 56, 11, ["Comedy & Memes": 20, "Tech & AI": 14, "Food & Travel": 10, "Music": 7, "Other": 5]),
            (-4, 35, 28, 4, ["Fitness": 12, "Tech & AI": 8, "Education": 5, "News": 3]),
            (-3, 74, 63, 13, ["Tech & AI": 22, "Comedy & Memes": 18, "Finance": 11, "News": 8, "Music": 4]),
            (-2, 51, 41, 7, ["Food & Travel": 13, "Comedy & Memes": 11, "Fitness": 9, "Tech & AI": 8]),
            (-1, 62, 49, 9, ["Tech & AI": 16, "News": 12, "Comedy & Memes": 11, "Finance": 6, "Other": 4]),
            (0, 45, 38, 6, ["Tech & AI": 14, "Comedy & Memes": 10, "Fitness": 6, "Finance": 4, "Food & Travel": 4])
        ]

        let sampleReels: [(handle: String, caption: String, category: String, liked: Bool, minsAgo: Int)] = [
            ("@swift_weekly", "SwiftUI Charts trick for smooth animated bars in 20 seconds #iosdev #swift", "Tech & AI", true, 12),
            ("@ai_pulse_daily", "Open-source local LLM running on iPhone neural engine benchmark", "Tech & AI", true, 19),
            ("@formcheck_fit", "3 dumbbell shoulder fixes most lifters miss during overhead press", "Fitness", true, 27),
            ("@dailydevmemes", "When the production bug only happens when the senior dev is watching", "Comedy & Memes", true, 34),
            ("@compound_notes", "Index funds vs dividend ETFs explained with simple math", "Finance", true, 41),
            ("@tokyo_eats_hd", "Late night tonkotsu ramen spot hidden behind Shibuya station", "Food & Travel", true, 55),
            ("@minimal_setup", "Clean desk setup under budget with warm lighting", "Tech & AI", false, 15),
            ("@morning_news_byte", "Quick 45-second recap of today's global market headlines", "News", false, 23),
            ("@laugh_factory_clips", "Trying to explain cloud computing to my grandparents", "Comedy & Memes", false, 31)
        ]

        _ = withFileLock { root in
            var allStats = readAllStatsLocked(in: root)
            for cfg in sampleDayConfigs {
                guard let date = calendar.date(byAdding: .day, value: cfg.offset, to: today) else { continue }
                let dayID = AppConstants.dayIdentifier(for: date, calendar: calendar)
                allStats[dayID] = DailyUsageStats(
                    id: dayID,
                    totalMinutes: cfg.minutes,
                    oneHourAlertSent: cfg.minutes >= 60,
                    reelsScrolled: cfg.reels,
                    likedCount: cfg.likes,
                    categoryCounts: cfg.categories
                )
            }
            writeAllStatsLocked(allStats, in: root)

            let todayID = AppConstants.dayIdentifier(for: today, calendar: calendar)
            let seededEvents = sampleReels.map { item in
                ReelInteractionEvent(
                    id: UUID(),
                    timestamp: calendar.date(byAdding: .minute, value: -item.minsAgo, to: today) ?? today,
                    creatorHandle: item.handle,
                    captionSnippet: item.caption,
                    isLiked: item.liked,
                    inferredCategory: item.category
                )
            }
            writeEventsLocked(seededEvents, for: todayID, in: root)
        }
    }

    // MARK: - App Group UserDefaults Preferences

    public var isOnboardingCompleted: Bool {
        get { defaults?.bool(forKey: AppConstants.DefaultsKey.onboardingCompleted) ?? false }
        set { defaults?.set(newValue, forKey: AppConstants.DefaultsKey.onboardingCompleted) }
    }

    public var autoShieldEnabled: Bool {
        get { defaults?.bool(forKey: AppConstants.DefaultsKey.autoShieldEnabled) ?? false }
        set { defaults?.set(newValue, forKey: AppConstants.DefaultsKey.autoShieldEnabled) }
    }

    public var dailyLimitMinutes: Int {
        get {
            let stored = defaults?.integer(forKey: AppConstants.DefaultsKey.dailyLimitMinutes) ?? 0
            return stored > 0 ? stored : AppConstants.defaultDailyLimitMinutes
        }
        set {
            defaults?.set(max(15, newValue), forKey: AppConstants.DefaultsKey.dailyLimitMinutes)
        }
    }

    public var shieldCurrentlyApplied: Bool {
        get { defaults?.bool(forKey: AppConstants.DefaultsKey.shieldCurrentlyApplied) ?? false }
        set { defaults?.set(newValue, forKey: AppConstants.DefaultsKey.shieldCurrentlyApplied) }
    }

    public var calibrationSettings: CaptureCalibrationSettings {
        get {
            let threshold = defaults?.object(forKey: AppConstants.DefaultsKey.heartRedRatioThreshold) as? Double
                ?? AppConstants.defaultRedHeartRatioThreshold
            let offset = defaults?.object(forKey: AppConstants.DefaultsKey.heartBoxVerticalOffset) as? Double
                ?? AppConstants.defaultHeartBoxVerticalOffset
            return CaptureCalibrationSettings(redRatioThreshold: threshold, heartBoxVerticalOffset: offset)
        }
        set {
            defaults?.set(newValue.redRatioThreshold, forKey: AppConstants.DefaultsKey.heartRedRatioThreshold)
            defaults?.set(newValue.heartBoxVerticalOffset, forKey: AppConstants.DefaultsKey.heartBoxVerticalOffset)
        }
    }

    // MARK: - Broadcast Status Telemetry

    public func updateBroadcastState(_ state: BroadcastSessionState, errorMessage: String? = nil) {
        defaults?.set(state.rawValue, forKey: AppConstants.DefaultsKey.lastBroadcastState)
        defaults?.set(Date().timeIntervalSince1970, forKey: AppConstants.DefaultsKey.lastBroadcastHeartbeat)
        if let errorMessage {
            defaults?.set(errorMessage, forKey: AppConstants.DefaultsKey.lastBroadcastError)
        } else if state == .active || state == .finished {
            defaults?.removeObject(forKey: AppConstants.DefaultsKey.lastBroadcastError)
        }
    }

    public func recordBroadcastHeartbeat() {
        defaults?.set(BroadcastSessionState.active.rawValue, forKey: AppConstants.DefaultsKey.lastBroadcastState)
        defaults?.set(Date().timeIntervalSince1970, forKey: AppConstants.DefaultsKey.lastBroadcastHeartbeat)
    }

    public var currentBroadcastState: BroadcastSessionState {
        guard let raw = defaults?.string(forKey: AppConstants.DefaultsKey.lastBroadcastState),
              let state = BroadcastSessionState(rawValue: raw) else {
            return .idle
        }
        if state == .active || state == .starting {
            let lastBeat = defaults?.double(forKey: AppConstants.DefaultsKey.lastBroadcastHeartbeat) ?? 0
            if lastBeat > 0 && Date().timeIntervalSince1970 - lastBeat > AppConstants.broadcastHeartbeatStaleSeconds {
                return .idle
            }
        }
        return state
    }

    public var lastBroadcastError: String? {
        defaults?.string(forKey: AppConstants.DefaultsKey.lastBroadcastError)
    }
}
