import Foundation
import notify

/// Zero-entitlement cross-process state bridge between `BroadcastUploadExtension`
/// and `InstaPulse` using Darwin `notify` 64-bit state slots (`notify_set_state` / `notify_get_state`).
///
/// Works on free Apple ID sideloads (Sideloadly / AltStore) even when `com.apple.security.application-groups`
/// is stripped or unavailable. Full `@handle` + caption logs still require an active App Group container.
public struct DarwinIPCSnapshot: Equatable, Sendable {
    public var dayKey: UInt32
    public var broadcastState: BroadcastSessionState
    public var reelsScrolled: Int
    public var likedCount: Int
    public var activeSeconds: Int
    public var heartbeatEpoch: TimeInterval
    public var framesSampled: Int
    public var ocrHits: Int
    public var lastHeartRedPercent: Int
    public var categoryCounts: [String: Int]

    public static let empty = DarwinIPCSnapshot(
        dayKey: 0,
        broadcastState: .idle,
        reelsScrolled: 0,
        likedCount: 0,
        activeSeconds: 0,
        heartbeatEpoch: 0,
        framesSampled: 0,
        ocrHits: 0,
        lastHeartRedPercent: 0,
        categoryCounts: [:]
    )
}

public enum DarwinIPCBridge {
    private static let dayAndStateKey = "com.personal.instapulse.ipc.day_state"
    private static let countersKey = "com.personal.instapulse.ipc.counters"
    private static let heartbeatKey = "com.personal.instapulse.ipc.heartbeat"
    private static let diagnosticsKey = "com.personal.instapulse.ipc.diagnostics"
    private static let catsAKey = "com.personal.instapulse.ipc.cats_a"
    private static let catsBKey = "com.personal.instapulse.ipc.cats_b"
    private static let updatedNotification = "com.personal.instapulse.ipc.updated"

    private static let lock = NSLock()
    private static var tokens: [String: Int32] = [:]

    // MARK: - Day & State Encoding

    public static func numericDayKey(for date: Date = Date(), calendar: Calendar = .current) -> UInt32 {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        let y = max(0, c.year ?? 1970)
        let m = max(0, c.month ?? 1)
        let d = max(0, c.day ?? 1)
        return UInt32(y * 10_000 + m * 100 + d)
    }

    private static func stateCode(for state: BroadcastSessionState) -> UInt32 {
        switch state {
        case .idle: return 0
        case .starting: return 1
        case .active: return 2
        case .paused: return 3
        case .finished: return 4
        case .failed: return 5
        }
    }

    private static func broadcastState(from code: UInt32) -> BroadcastSessionState {
        switch code {
        case 1: return .starting
        case 2: return .active
        case 3: return .paused
        case 4: return .finished
        case 5: return .failed
        default: return .idle
        }
    }

    // MARK: - Low-level notify(3) Access

    private static func token(for name: String) -> Int32? {
        lock.lock()
        defer { lock.unlock() }
        if let existing = tokens[name] {
            return existing
        }
        var newToken: Int32 = 0
        let status = notify_register_check(name, &newToken)
        guard status == NOTIFY_STATUS_OK else { return nil }
        tokens[name] = newToken
        return newToken
    }

    private static func setState(_ value: UInt64, for name: String) {
        guard let tok = token(for: name) else { return }
        _ = notify_set_state(tok, value)
    }

    private static func getState(for name: String) -> UInt64 {
        guard let tok = token(for: name) else { return 0 }
        var value: UInt64 = 0
        let status = notify_get_state(tok, &value)
        return status == NOTIFY_STATUS_OK ? value : 0
    }

    // MARK: - Packing Helpers

    private static func packCounters(reels: Int, likes: Int, seconds: Int) -> UInt64 {
        let r = UInt64(min(max(reels, 0), 0xFFFFF))
        let l = UInt64(min(max(likes, 0), 0xFFFFF))
        let s = UInt64(min(max(seconds, 0), 0xFFFFF))
        return r | (l << 20) | (s << 40)
    }

    private static func unpackCounters(_ packed: UInt64) -> (reels: Int, likes: Int, seconds: Int) {
        let r = Int(packed & 0xFFFFF)
        let l = Int((packed >> 20) & 0xFFFFF)
        let s = Int((packed >> 40) & 0xFFFFF)
        return (r, l, s)
    }

    private static func packDiagnostics(frames: Int, ocrHits: Int, heartRedPct: Int) -> UInt64 {
        let f = UInt64(min(max(frames, 0), 0xFFFFFF))
        let o = UInt64(min(max(ocrHits, 0), 0xFFFFFF))
        let h = UInt64(min(max(heartRedPct, 0), 100))
        return f | (o << 24) | (h << 48)
    }

    private static func unpackDiagnostics(_ packed: UInt64) -> (frames: Int, ocrHits: Int, heartRedPct: Int) {
        let f = Int(packed & 0xFFFFFF)
        let o = Int((packed >> 24) & 0xFFFFFF)
        let h = Int((packed >> 48) & 0xFF)
        return (f, o, h)
    }

    private static func packCategoryChunk(counts: [String: Int], startIndex: Int) -> UInt64 {
        var packed: UInt64 = 0
        let all = ContentCategorizer.allCategories
        for slot in 0..<5 {
            let idx = startIndex + slot
            guard idx < all.count else { break }
            let count = UInt64(min(max(counts[all[idx]] ?? 0, 0), 0xFFF))
            packed |= (count << UInt64(slot * 12))
        }
        return packed
    }

    private static func unpackCategoryChunk(_ packed: UInt64, startIndex: Int, into result: inout [String: Int]) {
        let all = ContentCategorizer.allCategories
        for slot in 0..<5 {
            let idx = startIndex + slot
            guard idx < all.count else { break }
            let count = Int((packed >> UInt64(slot * 12)) & 0xFFF)
            if count > 0 {
                result[all[idx]] = count
            }
        }
    }

    // MARK: - Public API

    /// Publishes the extension's current daily counters and diagnostics into Darwin `notify` slots.
    public static func publish(_ snapshot: DarwinIPCSnapshot, notifyListeners: Bool = true) {
        let dayAndState = (UInt64(snapshot.dayKey) << 32) | UInt64(stateCode(for: snapshot.broadcastState))
        setState(dayAndState, for: dayAndStateKey)
        setState(
            packCounters(
                reels: snapshot.reelsScrolled,
                likes: snapshot.likedCount,
                seconds: snapshot.activeSeconds
            ),
            for: countersKey
        )
        setState(UInt64(max(0, snapshot.heartbeatEpoch)), for: heartbeatKey)
        setState(
            packDiagnostics(
                frames: snapshot.framesSampled,
                ocrHits: snapshot.ocrHits,
                heartRedPct: snapshot.lastHeartRedPercent
            ),
            for: diagnosticsKey
        )
        setState(packCategoryChunk(counts: snapshot.categoryCounts, startIndex: 0), for: catsAKey)
        setState(packCategoryChunk(counts: snapshot.categoryCounts, startIndex: 5), for: catsBKey)

        if notifyListeners {
            _ = notify_post(updatedNotification)
        }
    }

    /// Reads the latest snapshot published by `BroadcastUploadExtension`.
    public static func readSnapshot() -> DarwinIPCSnapshot {
        let dayAndState = getState(for: dayAndStateKey)
        let dayKey = UInt32((dayAndState >> 32) & 0xFFFFFFFF)
        let stateRaw = UInt32(dayAndState & 0xFFFFFFFF)
        let state = broadcastState(from: stateRaw)

        let counters = unpackCounters(getState(for: countersKey))
        let heartbeat = TimeInterval(getState(for: heartbeatKey))
        let diag = unpackDiagnostics(getState(for: diagnosticsKey))

        var categories: [String: Int] = [:]
        unpackCategoryChunk(getState(for: catsAKey), startIndex: 0, into: &categories)
        unpackCategoryChunk(getState(for: catsBKey), startIndex: 5, into: &categories)

        return DarwinIPCSnapshot(
            dayKey: dayKey,
            broadcastState: state,
            reelsScrolled: counters.reels,
            likedCount: counters.likes,
            activeSeconds: counters.seconds,
            heartbeatEpoch: heartbeat,
            framesSampled: diag.frames,
            ocrHits: diag.ocrHits,
            lastHeartRedPercent: diag.heartRedPct,
            categoryCounts: categories
        )
    }

    /// Resets the shared IPC counters back to zero for today.
    public static func resetCounters() {
        var empty = DarwinIPCSnapshot.empty
        empty.dayKey = numericDayKey()
        empty.heartbeatEpoch = 0
        publish(empty, notifyListeners: true)
    }

    /// Registers a lightweight live observer in the main app to refresh when the extension publishes.
    public static func observeUpdates(on queue: DispatchQueue = .main, handler: @escaping () -> Void) -> Int32? {
        var token: Int32 = 0
        let status = notify_register_dispatch(updatedNotification, &token, queue) { _ in
            handler()
        }
        return status == NOTIFY_STATUS_OK ? token : nil
    }

    public static func cancelObserver(token: Int32) {
        _ = notify_cancel(token)
    }
}
