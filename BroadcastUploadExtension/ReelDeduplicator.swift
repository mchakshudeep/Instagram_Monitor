import Foundation

/// Parsed signals extracted from a single sampled video frame.
struct FrameObservation: Sendable {
    let timestamp: Date
    let creatorHandle: String
    let captionSnippet: String
    let isLiked: Bool
}

/// Output action produced by `ReelDeduplicator` when a frame is processed.
enum DeduplicationAction: Sendable {
    case none
    case newReel(ReelInteractionEvent)
    case updatedReel(ReelInteractionEvent)
}

/// Deduplicates sampled frames into distinct Reels using a 2-consecutive-frame
/// confirmation rule to prevent double-counting or mid-scroll transient blur.
final class ReelDeduplicator {
    private struct PendingCandidate {
        var signature: String
        var handle: String
        var caption: String
        var confirmCount: Int
        var isLiked: Bool
        var firstSeenAt: Date
    }

    private var activeSignature: String?
    private var activeEvent: ReelInteractionEvent?
    private var pending: PendingCandidate?

    /// Token Jaccard similarity threshold above which two frames are treated as the same Reel.
    private let similarityThreshold: Double

    init(similarityThreshold: Double = 0.55) {
        self.similarityThreshold = similarityThreshold
    }

    func reset() {
        activeSignature = nil
        activeEvent = nil
        pending = nil
    }

    func ingest(_ observation: FrameObservation) -> DeduplicationAction {
        let normalizedHandle = Self.normalizeHandle(observation.creatorHandle)
        let normalizedCaption = Self.normalizeCaption(observation.captionSnippet)
        guard !normalizedHandle.isEmpty || normalizedCaption.count >= 6 else {
            return .none
        }

        let signature = Self.signature(handle: normalizedHandle, caption: normalizedCaption)

        // Compare against currently active Reel.
        if let activeSig = activeSignature,
           let current = activeEvent,
           Self.isSameReel(
               sigA: activeSig,
               handleA: current.creatorHandle,
               captionA: current.captionSnippet,
               sigB: signature,
               handleB: normalizedHandle,
               captionB: normalizedCaption,
               threshold: similarityThreshold
           ) {
            pending = nil

            var updated = current
            var didChange = false

            if observation.isLiked && !updated.isLiked {
                updated.isLiked = true
                didChange = true
            }
            if normalizedCaption.count > updated.captionSnippet.count + 8 && normalizedCaption.count <= 160 {
                updated.captionSnippet = normalizedCaption
                let recategorized = ContentCategorizer.classify(
                    caption: updated.captionSnippet,
                    creatorHandle: updated.creatorHandle
                )
                if updated.inferredCategory == "Other" && recategorized != "Other" {
                    updated.inferredCategory = recategorized
                }
                didChange = true
            }

            if didChange {
                activeEvent = updated
                return .updatedReel(updated)
            }
            return .none
        }

        // Different from active Reel: apply 2-consecutive-frame confirmation.
        if var candidate = pending,
           Self.isSameReel(
               sigA: candidate.signature,
               handleA: candidate.handle,
               captionA: candidate.caption,
               sigB: signature,
               handleB: normalizedHandle,
               captionB: normalizedCaption,
               threshold: similarityThreshold
           ) {
            candidate.confirmCount += 1
            candidate.isLiked = candidate.isLiked || observation.isLiked
            if normalizedCaption.count > candidate.caption.count {
                candidate.caption = normalizedCaption
            }
            if candidate.handle.isEmpty && !normalizedHandle.isEmpty {
                candidate.handle = normalizedHandle
            }

            if candidate.confirmCount >= 2 {
                let category = ContentCategorizer.classify(
                    caption: candidate.caption,
                    creatorHandle: candidate.handle
                )
                let newEvent = ReelInteractionEvent(
                    id: UUID(),
                    timestamp: candidate.firstSeenAt,
                    creatorHandle: candidate.handle.isEmpty ? "unknown" : candidate.handle,
                    captionSnippet: candidate.caption.isEmpty ? "Reel detected" : candidate.caption,
                    isLiked: candidate.isLiked,
                    inferredCategory: category
                )
                activeSignature = Self.signature(handle: candidate.handle, caption: candidate.caption)
                activeEvent = newEvent
                pending = nil
                return .newReel(newEvent)
            } else {
                pending = candidate
                return .none
            }
        }

        // Start tracking a new pending candidate.
        pending = PendingCandidate(
            signature: signature,
            handle: normalizedHandle,
            caption: normalizedCaption,
            confirmCount: 1,
            isLiked: observation.isLiked,
            firstSeenAt: observation.timestamp
        )
        return .none
    }

    // MARK: - Normalization & Similarity

    static func normalizeHandle(_ raw: String) -> String {
        let trimmed = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "@", with: "")
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._"))
        let cleaned = trimmed.unicodeScalars.filter { allowed.contains($0) }
        return String(String.UnicodeScalarView(cleaned))
    }

    static func normalizeCaption(_ raw: String) -> String {
        let collapsed = raw
            .replacingOccurrences(of: "\n", with: " ")
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        if collapsed.count > 140 {
            let idx = collapsed.index(collapsed.startIndex, offsetBy: 140)
            return String(collapsed[..<idx]).trimmingCharacters(in: .whitespaces)
        }
        return collapsed
    }

    private static func signature(handle: String, caption: String) -> String {
        let prefix = String(caption.lowercased().prefix(48))
        return "\(handle)|\(prefix)"
    }

    private static func tokenSet(from text: String) -> Set<String> {
        Set(
            text.lowercased()
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { $0.count >= 2 }
        )
    }

    private static func isSameReel(
        sigA: String,
        handleA: String,
        captionA: String,
        sigB: String,
        handleB: String,
        captionB: String,
        threshold: Double
    ) -> Bool {
        if sigA == sigB { return true }

        // If both handles are non-empty and different, treat as a different Reel.
        if !handleA.isEmpty && !handleB.isEmpty && handleA != handleB {
            return false
        }

        // Exact handle match with compatible caption prefix.
        if !handleA.isEmpty && handleA == handleB {
            let tokensA = tokenSet(from: captionA)
            let tokensB = tokenSet(from: captionB)
            if tokensA.isEmpty || tokensB.isEmpty { return true }
            let overlap = Double(tokensA.intersection(tokensB).count)
            let minCount = Double(min(tokensA.count, tokensB.count))
            return (overlap / minCount) >= 0.40
        }

        // Fallback to Jaccard token similarity across caption text.
        let tokensA = tokenSet(from: captionA)
        let tokensB = tokenSet(from: captionB)
        guard !tokensA.isEmpty, !tokensB.isEmpty else { return false }
        let unionCount = tokensA.union(tokensB).count
        guard unionCount > 0 else { return false }
        let jaccard = Double(tokensA.intersection(tokensB).count) / Double(unionCount)
        return jaccard >= threshold
    }
}
