import Foundation
import ReplayKit
import CoreMedia
import CoreVideo
import ImageIO

/// ReplayKit Broadcast Upload Extension entry point.
/// Enforces a strict 0.8s frame throttle (~1.25 FPS) and drop-if-busy guard so memory
/// stays comfortably below the ~50 MB iOS broadcast extension limit.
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

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        stateLock.lock()
        lastProcessedTimestamp = 0
        isProcessingFrame = false
        cachedCalibration = store.calibrationSettings
        lastCalibrationRefresh = ProcessInfo.processInfo.systemUptime
        lastHeartbeatWrite = lastCalibrationRefresh
        stateLock.unlock()

        analysisQueue.sync {
            deduplicator.reset()
        }
        store.updateBroadcastState(.active)
    }

    override func broadcastPaused() {
        store.updateBroadcastState(.paused)
    }

    override func broadcastResumed() {
        store.updateBroadcastState(.active)
    }

    override func broadcastFinished() {
        analysisQueue.sync {
            deduplicator.reset()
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

        analysisQueue.sync {
            autoreleasepool {
                if shouldRefreshCalibration {
                    let latest = store.calibrationSettings
                    stateLock.lock()
                    cachedCalibration = latest
                    stateLock.unlock()
                    calibration = latest
                }

                if shouldWriteHeartbeat {
                    store.recordBroadcastHeartbeat()
                }

                CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
                defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

                guard let observation = analyzer.analyze(
                    pixelBuffer: pixelBuffer,
                    orientation: orientation,
                    calibration: calibration,
                    timestamp: Date()
                ) else {
                    return
                }

                let action = deduplicator.ingest(observation)
                switch action {
                case .none:
                    break
                case .newReel(let event):
                    store.recordNewReelEvent(event)
                case .updatedReel(let updated):
                    let dayID = AppConstants.dayIdentifier(for: updated.timestamp)
                    store.updateReelEvent(id: updated.id, on: dayID) { existing in
                        existing.isLiked = updated.isLiked
                        existing.captionSnippet = updated.captionSnippet
                        existing.inferredCategory = updated.inferredCategory
                    }
                }
            }
        }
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
