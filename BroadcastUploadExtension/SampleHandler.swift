import Foundation
import ReplayKit
import CoreMedia
import CoreVideo
import ImageIO
import UserNotifications

/// ReplayKit Broadcast Upload Extension entry point.
/// Enforces a strict 0.8s frame throttle (~1.25 FPS) and drop-if-busy guard so memory
/// stays comfortably below the ~50 MB iOS broadcast extension limit.
///
/// Writes full `ReelInteractionEvent` records to the shared App Group when available,
/// AND always publishes live counters/categories/session-time/diagnostics via `DarwinIPCBridge`
/// so free Apple ID sideloads (without App Groups) still update the Dashboard accurately.
final class SampleHandler: RPBroadcastSampleHandler {
    private let store = SharedStore.shared
    private let analysisQueue = DispatchQueue(
        label: "com.personal.instapulse.broadcast.analysis",
        qos: .utility
    )
    private let stateLock = NSLock()

    private let analyzer = FrameAnalyzer()
    private let deduplicator = ReelDeduplicator()

    private var lastProcessedTimestamp: TimeInterval = 0
    private var isProcessingFrame = false
    private var lastCalibrationRefresh: TimeInterval = 0
    private var cachedCalibration = CaptureCalibrationSettings()
    private var lastHeartbeatWrite: TimeInterval = 0
    private var sessionLastTickEpoch: TimeInterval = 0
    private var activeReelCategories: [UUID: String] = [:]
    private var activeReelLiked: Set<UUID> = []
    private var ipcSnapshot: DarwinIPCSnapshot = .empty
    private var dailyLimitAlertPostedDay: UInt32 = 0

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        let nowUptime = ProcessInfo.processInfo.systemUptime
        let nowEpoch = Date().timeIntervalSince1970
        let todayKey = DarwinIPCBridge.numericDayKey()

        stateLock.lock()
        lastProcessedTimestamp = 0
        isProcessingFrame = false
        cachedCalibration = store.calibrationSettings
        lastCalibrationRefresh = nowUptime
        lastHeartbeatWrite = nowUptime
        sessionLastTickEpoch = nowEpoch
        stateLock.unlock()

        analysisQueue.sync {
            deduplicator.reset()
            activeReelCategories.removeAll()
            activeReelLiked.removeAll()

            // Preserve today's cumulative IPC counters across multiple Live Tracking sessions.
            let existing = DarwinIPCBridge.readSnapshot()
            if existing.dayKey == todayKey {
                ipcSnapshot = existing
            } else {
                ipcSnapshot = .empty
                ipcSnapshot.dayKey = todayKey
            }
            ipcSnapshot.broadcastState = .active
            ipcSnapshot.heartbeatEpoch = nowEpoch
            DarwinIPCBridge.publish(ipcSnapshot)
        }

        store.updateBroadcastState(.active)
    }

    override func broadcastPaused() {
        analysisQueue.sync {
            advanceSessionClock(nowEpoch: Date().timeIntervalSince1970)
            ipcSnapshot.broadcastState = .paused
            ipcSnapshot.heartbeatEpoch = Date().timeIntervalSince1970
            DarwinIPCBridge.publish(ipcSnapshot)
        }
        store.updateBroadcastState(.paused)
    }

    override func broadcastResumed() {
        let nowEpoch = Date().timeIntervalSince1970
        analysisQueue.sync {
            sessionLastTickEpoch = nowEpoch
            ipcSnapshot.broadcastState = .active
            ipcSnapshot.heartbeatEpoch = nowEpoch
            DarwinIPCBridge.publish(ipcSnapshot)
        }
        store.updateBroadcastState(.active)
    }

    override func broadcastFinished() {
        let nowEpoch = Date().timeIntervalSince1970
        analysisQueue.sync {
            advanceSessionClock(nowEpoch: nowEpoch)
            deduplicator.reset()
            activeReelCategories.removeAll()
            activeReelLiked.removeAll()
            ipcSnapshot.broadcastState = .finished
            ipcSnapshot.heartbeatEpoch = nowEpoch
            DarwinIPCBridge.publish(ipcSnapshot)
        }
        store.updateBroadcastState(.finished)
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        guard sampleBufferType == .video else { return }

        let now = ProcessInfo.processInfo.systemUptime

        // Immediately drop incoming frames unless >= 0.8s elapsed and worker is idle.
        stateLock.lock()
        if isProcessingFrame || (now - lastProcessedTimestamp) < AppConstants.frameSamplingIntervalSeconds {
            stateLock.unlock()
            return
        }
        isProcessingFrame = true
        lastProcessedTimestamp = now

        let shouldRefreshCalibration = (now - lastCalibrationRefresh) >= 5.0
        if shouldRefreshCalibration {
            lastCalibrationRefresh = now
        }
        let shouldWriteHeartbeat = (now - lastHeartbeatWrite) >= 3.0
        if shouldWriteHeartbeat {
            lastHeartbeatWrite = now
        }
        var calibration = cachedCalibration
        stateLock.unlock()

        defer { markFrameFinished() }

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            return
        }

        let orientation = Self.orientation(from: sampleBuffer)
        let nowDate = Date()
        let nowEpoch = nowDate.timeIntervalSince1970

        analysisQueue.sync {
            autoreleasepool {
                ensureCurrentDayInIPC(date: nowDate)
                advanceSessionClock(nowEpoch: nowEpoch)

                if shouldRefreshCalibration {
                    let latest = store.calibrationSettings
                    stateLock.lock()
                    cachedCalibration = latest
                    stateLock.unlock()
                    calibration = latest
                }

                CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
                defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

                let analysis = analyzer.analyze(
                    pixelBuffer: pixelBuffer,
                    orientation: orientation,
                    calibration: calibration,
                    timestamp: nowDate
                )

                ipcSnapshot.framesSampled += 1
                if analysis.hadOCRLines {
                    ipcSnapshot.ocrHits += 1
                }
                ipcSnapshot.lastHeartRedPercent = analysis.heartRedPercent
                ipcSnapshot.broadcastState = .active
                ipcSnapshot.heartbeatEpoch = nowEpoch

                var shouldPublishIPC = shouldWriteHeartbeat

                if let observation = analysis.observation {
                    let action = deduplicator.ingest(observation)
                    switch action {
                    case .none:
                        break
                    case .newReel(let event):
                        ipcSnapshot.reelsScrolled += 1
                        if event.isLiked {
                            ipcSnapshot.likedCount += 1
                            activeReelLiked.insert(event.id)
                        }
                        ipcSnapshot.categoryCounts[event.inferredCategory, default: 0] += 1
                        activeReelCategories[event.id] = event.inferredCategory
                        shouldPublishIPC = true

                        if store.isUsingAppGroupContainer {
                            store.recordNewReelEvent(event)
                        }
                    case .updatedReel(let updated):
                        if updated.isLiked && !activeReelLiked.contains(updated.id) {
                            activeReelLiked.insert(updated.id)
                            ipcSnapshot.likedCount += 1
                            shouldPublishIPC = true
                        }
                        if let previousCat = activeReelCategories[updated.id],
                           previousCat != updated.inferredCategory {
                            let prev = max(0, (ipcSnapshot.categoryCounts[previousCat] ?? 1) - 1)
                            if prev == 0 {
                                ipcSnapshot.categoryCounts.removeValue(forKey: previousCat)
                            } else {
                                ipcSnapshot.categoryCounts[previousCat] = prev
                            }
                            ipcSnapshot.categoryCounts[updated.inferredCategory, default: 0] += 1
                            activeReelCategories[updated.id] = updated.inferredCategory
                            shouldPublishIPC = true
                        }

                        if store.isUsingAppGroupContainer {
                            let dayID = AppConstants.dayIdentifier(for: updated.timestamp)
                            store.updateReelEvent(id: updated.id, on: dayID) { existing in
                                existing.isLiked = updated.isLiked
                                existing.captionSnippet = updated.captionSnippet
                                existing.inferredCategory = updated.inferredCategory
                            }
                        }
                    }
                }

                if shouldPublishIPC {
                    DarwinIPCBridge.publish(ipcSnapshot)
                    if store.isUsingAppGroupContainer {
                        store.recordBroadcastHeartbeat()
                    }
                    checkActiveSessionLimitAlert()
                }
            }
        }
    }

    // MARK: - Helpers

    private func ensureCurrentDayInIPC(date: Date) {
        let key = DarwinIPCBridge.numericDayKey(for: date)
        guard ipcSnapshot.dayKey != key else { return }
        ipcSnapshot = .empty
        ipcSnapshot.dayKey = key
        ipcSnapshot.broadcastState = .active
        activeReelCategories.removeAll()
        activeReelLiked.removeAll()
    }

    private func advanceSessionClock(nowEpoch: TimeInterval) {
        guard sessionLastTickEpoch > 0 else {
            sessionLastTickEpoch = nowEpoch
            return
        }
        let delta = nowEpoch - sessionLastTickEpoch
        if delta >= 1.0 && delta <= 15.0 {
            ipcSnapshot.activeSeconds += Int(delta)
            sessionLastTickEpoch += Double(Int(delta))
        } else if delta > 15.0 {
            sessionLastTickEpoch = nowEpoch
        }
    }

    private func checkActiveSessionLimitAlert() {
        let limitMinutes = store.dailyLimitMinutes
        guard limitMinutes > 0 else { return }
        let elapsedMinutes = ipcSnapshot.activeSeconds / 60
        guard elapsedMinutes >= limitMinutes else { return }
        guard dailyLimitAlertPostedDay != ipcSnapshot.dayKey else { return }
        dailyLimitAlertPostedDay = ipcSnapshot.dayKey

        if store.isUsingAppGroupContainer {
            let todayID = AppConstants.dayIdentifier()
            guard !store.hasSentOneHourAlert(for: todayID) else { return }
            store.markOneHourAlertSent(for: todayID)
        }

        let content = UNMutableNotificationContent()
        if limitMinutes == 60 {
            content.title = "1-Hour Instagram Limit Reached"
            content.body = "You have completed 1 hour of tracked Instagram browsing today."
        } else {
            let formatted = AppConstants.formatDuration(minutes: limitMinutes)
            content.title = "\(formatted) Instagram Limit Reached"
            content.body = "You have completed \(formatted) of tracked Instagram browsing today."
        }
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: AppConstants.oneHourAlertNotificationID,
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request) { _ in }
    }

    private func markFrameFinished() {
        stateLock.lock()
        isProcessingFrame = false
        stateLock.unlock()
    }

    private static func orientation(from sampleBuffer: CMSampleBuffer) -> CGImagePropertyOrientation {
        guard let attachment = CMGetAttachment(
            sampleBuffer,
            key: RPVideoSampleOrientationKey as CFString,
            attachmentModeOut: nil
        ) as? NSNumber,
              let orientation = CGImagePropertyOrientation(rawValue: attachment.uint32Value) else {
            return .up
        }
        return orientation
    }
}
