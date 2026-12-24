import Foundation
import CoreVideo
import CoreImage
import Vision
import ImageIO

/// Analyzes downscaled, cropped regions of incoming `CVPixelBuffer` frames using
/// `VNRecognizeTextRequest` (`.fast`) and `HeartColorDetector`.
/// Reuses a single `CIContext` to keep memory usage steady inside the broadcast extension.
/// Rich analysis output including lightweight diagnostics for live tuning.
struct FrameAnalysisResult: Sendable {
    let observation: FrameObservation?
    let hadOCRLines: Bool
    let heartRedPercent: Int
}

final class FrameAnalyzer {
    private let ciContext = CIContext(options: [
        .useSoftwareRenderer: false,
        .cacheIntermediates: false
    ])
    private let heartDetector = HeartColorDetector()

    /// Visual top-left normalized region where Instagram Reels renders `@handle` and caption.
    private static let captionTopLeftROI = CGRect(x: 0.02, y: 0.56, width: 0.78, height: 0.36)

    /// Visual top-left normalized base vertical positions for the right-side Like (heart) icon.
    /// Checking 3 overlapping compact bands handles Instagram layout shifts across iPhone sizes
    /// (including iPhone 17's taller screen) without diluting the red-pixel ratio.
    private static let baseHeartBandYs: [CGFloat] = [0.49, 0.55, 0.61]
    private static let heartBandX: CGFloat = 0.83
    private static let heartBandWidth: CGFloat = 0.14
    private static let heartBandHeight: CGFloat = 0.085

    /// Maximum pixel dimension for the cropped OCR image fed to Vision.
    private static let maxOCRCropDimension: CGFloat = 640.0

    /// UI chrome strings ignored when identifying the creator handle.
    private static let ignoredHandleTokens: Set<String> = [
        "follow", "following", "sponsored", "reels", "reel", "audio",
        "original", "more", "like", "likes", "comment", "share", "send",
        "save", "saved", "instagram", "suggested", "ad", "paid", "partnership",
        "remixes", "remix", "template", "use", "watch", "view", "see", "less"
    ]

    /// Keywords indicating the user is currently viewing InstaPulse rather than Instagram.
    private static let selfAppKeywords: [String] = [
        "instapulse", "start live tracking", "reels scrolled", "liked content log",
        "top content categories", "auto-shield", "daily limit", "using standalone app storage",
        "free sideload"
    ]

    func analyze(
        pixelBuffer: CVPixelBuffer,
        orientation: CGImagePropertyOrientation,
        calibration: CaptureCalibrationSettings,
        timestamp: Date = Date()
    ) -> FrameAnalysisResult {
        let baseImage = CIImage(cvPixelBuffer: pixelBuffer)
        let oriented = orientation == .up ? baseImage : baseImage.oriented(orientation)
        let extent = oriented.extent

        // Instagram Reels is portrait; ignore landscape video / rotate transitions.
        guard extent.height > extent.width, extent.width >= 100 else {
            return FrameAnalysisResult(observation: nil, hadOCRLines: false, heartRedPercent: 0)
        }

        // 1. Sample HSV red-pixel ratio across the 3 compact right-rail bands.
        var bestRedRatio = 0.0
        var heartLiked = false
        for baseY in Self.baseHeartBandYs {
            let adjustedY = min(
                max(baseY + calibration.heartBoxVerticalOffset, 0.35),
                0.80
            )
            let heartROI = CGRect(
                x: Self.heartBandX,
                y: adjustedY,
                width: Self.heartBandWidth,
                height: Self.heartBandHeight
            )
            let result = heartDetector.detectLikedHeart(
                in: oriented,
                context: ciContext,
                topLeftNormalizedROI: heartROI,
                redRatioThreshold: calibration.redRatioThreshold
            )
            if result.redRatio > bestRedRatio {
                bestRedRatio = result.redRatio
            }
            if result.isLiked {
                heartLiked = true
            }
        }
        let redPercent = Int((min(max(bestRedRatio, 0), 1) * 100.0).rounded())

        // 2. Run fast OCR on the bottom-left handle & caption crop.
        guard let ocrLines = recognizeCaptionLines(in: oriented), !ocrLines.isEmpty else {
            return FrameAnalysisResult(observation: nil, hadOCRLines: false, heartRedPercent: redPercent)
        }

        let combinedLower = ocrLines.joined(separator: " ").lowercased()
        if Self.selfAppKeywords.contains(where: { combinedLower.contains($0) }) {
            return FrameAnalysisResult(observation: nil, hadOCRLines: false, heartRedPercent: redPercent)
        }

        let parsed = Self.parseHandleAndCaption(from: ocrLines)
        guard !parsed.handle.isEmpty || parsed.caption.count >= 8 else {
            return FrameAnalysisResult(observation: nil, hadOCRLines: true, heartRedPercent: redPercent)
        }

        let observation = FrameObservation(
            timestamp: timestamp,
            creatorHandle: parsed.handle,
            captionSnippet: parsed.caption,
            isLiked: heartLiked
        )
        return FrameAnalysisResult(
            observation: observation,
            hadOCRLines: true,
            heartRedPercent: redPercent
        )
    }

    // MARK: - Vision OCR (Bottom-Left Crop)

    private func recognizeCaptionLines(in orientedImage: CIImage) -> [String]? {
        let extent = orientedImage.extent
        let roi = Self.captionTopLeftROI

        // Convert top-left normalized rect to Core Image bottom-left pixel rect.
        let cropX = extent.minX + roi.minX * extent.width
        let cropY = extent.minY + (1.0 - roi.maxY) * extent.height
        let cropWidth = roi.width * extent.width
        let cropHeight = roi.height * extent.height
        let cropRect = CGRect(x: cropX, y: cropY, width: cropWidth, height: cropHeight)
            .intersection(extent)

        guard cropRect.width >= 32, cropRect.height >= 32 else {
            return nil
        }

        var cropped = orientedImage
            .cropped(to: cropRect)
            .transformed(by: CGAffineTransform(translationX: -cropRect.minX, y: -cropRect.minY))

        let maxDim = max(cropped.extent.width, cropped.extent.height)
        if maxDim > Self.maxOCRCropDimension {
            let scale = Self.maxOCRCropDimension / maxDim
            cropped = cropped.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }

        guard let cgImage = ciContext.createCGImage(cropped, from: cropped.extent) else {
            return nil
        }

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        request.usesLanguageCorrection = false
        request.minimumTextHeight = 0.03

        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return nil
        }

        guard let observations = request.results, !observations.isEmpty else {
            return []
        }

        // Vision bounding boxes use bottom-left origin, so higher midY means higher visually.
        let sorted = observations.sorted { $0.boundingBox.midY > $1.boundingBox.midY }
        return sorted.compactMap { obs in
            guard let candidate = obs.topCandidates(1).first, candidate.confidence >= 0.35 else {
                return nil
            }
            let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        }
    }

    // MARK: - Handle & Caption Parsing

    static func parseHandleAndCaption(from lines: [String]) -> (handle: String, caption: String) {
        var detectedHandle = ""
        var captionParts: [String] = []

        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            // Strip trailing UI button text like "Follow" or "• Follow".
            let cleanedLine = stripTrailingFollowButton(from: trimmed)
            let lower = cleanedLine.lowercased()

            if isPureChromeLine(lower) {
                continue
            }

            if detectedHandle.isEmpty, let handle = extractHandleCandidate(from: cleanedLine) {
                detectedHandle = handle
                // Keep any meaningful caption text that sat on the same line after the handle.
                let remainder = cleanedLine
                    .replacingOccurrences(of: "@\(handle)", with: "", options: .caseInsensitive)
                    .replacingOccurrences(of: handle, with: "", options: .caseInsensitive)
                    .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "•·|-")))
                if remainder.count >= 12 && !isPureChromeLine(remainder.lowercased()) {
                    captionParts.append(remainder)
                }
                continue
            }

            captionParts.append(cleanedLine)
        }

        let caption = ReelDeduplicator.normalizeCaption(captionParts.joined(separator: " "))
        return (handle: detectedHandle, caption: caption)
    }

    private static func stripTrailingFollowButton(from line: String) -> String {
        let suffixes = [" • follow", " · follow", "  follow", " • following", " · following"]
        var result = line
        let lower = line.lowercased()
        for suffix in suffixes {
            if lower.hasSuffix(suffix) {
                result = String(result.dropLast(suffix.count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }
        return result
    }

    private static func isPureChromeLine(_ lower: String) -> Bool {
        if ignoredHandleTokens.contains(lower) { return true }
        if lower.hasPrefix("original audio") || lower.hasPrefix("audio •") { return true }
        if lower.hasPrefix("liked by ") || lower.hasPrefix("view all ") { return true }
        if lower == "add a comment..." || lower == "send message" { return true }
        return false
    }

    private static func extractHandleCandidate(from line: String) -> String? {
        // Prefer an explicit @handle token if present.
        if let atRange = line.range(of: "@") {
            let afterAt = line[atRange.upperBound...]
            let token = afterAt.prefix { ch in
                ch.isLetter || ch.isNumber || ch == "." || ch == "_"
            }
            let candidate = ReelDeduplicator.normalizeHandle(String(token))
            if isPlausibleHandle(candidate) {
                return candidate
            }
        }

        // Otherwise check if the entire line is a single Instagram-style handle.
        let parts = line.split(whereSeparator: { $0.isWhitespace })
        if let first = parts.first, parts.count <= 2 {
            let secondIsFollow = parts.count == 2 && (parts[1].lowercased() == "follow" || parts[1].lowercased() == "following")
            if parts.count == 1 || secondIsFollow {
                let candidate = ReelDeduplicator.normalizeHandle(String(first))
                if isPlausibleHandle(candidate) {
                    return candidate
                }
            }
        }

        return nil
    }

    private static func isPlausibleHandle(_ candidate: String) -> Bool {
        guard candidate.count >= 3 && candidate.count <= 30 else { return false }
        guard !ignoredHandleTokens.contains(candidate) else { return false }
        guard candidate.contains(where: { $0.isLetter }) else { return false }
        return true
    }
}
