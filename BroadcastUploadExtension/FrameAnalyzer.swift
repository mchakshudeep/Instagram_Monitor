import Foundation
import CoreVideo
import CoreImage
import Vision
import ImageIO

/// Analyzes downscaled, cropped regions of incoming `CVPixelBuffer` frames using
/// `VNRecognizeTextRequest` (`.fast`) and `HeartColorDetector`.
/// Reuses a single `CIContext` to keep memory usage steady inside the broadcast extension.
final class FrameAnalyzer {
    private let ciContext = CIContext(options: [
        .useSoftwareRenderer: false,
        .cacheIntermediates: false
    ])
    private let heartDetector = HeartColorDetector()

    /// Visual top-left normalized region where Instagram Reels renders `@handle` and caption.
    private static let captionTopLeftROI = CGRect(x: 0.02, y: 0.58, width: 0.78, height: 0.34)

    /// Visual top-left normalized base region for the right-side Like (heart) icon.
    /// Vertical offset from `CaptureCalibrationSettings` allows per-device fine-tuning.
    private static let baseHeartTopLeftROI = CGRect(x: 0.83, y: 0.51, width: 0.14, height: 0.09)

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
        "top content categories", "auto-shield", "daily limit"
    ]

    func analyze(
        pixelBuffer: CVPixelBuffer,
        orientation: CGImagePropertyOrientation,
        calibration: CaptureCalibrationSettings,
        timestamp: Date = Date()
    ) -> FrameObservation? {
        let baseImage = CIImage(cvPixelBuffer: pixelBuffer)
        let oriented = orientation == .up ? baseImage : baseImage.oriented(orientation)
        let extent = oriented.extent

        // Instagram Reels is portrait; ignore landscape video / rotate transitions.
        guard extent.height > extent.width, extent.width >= 100 else {
            return nil
        }

        // 1. Run fast OCR on the bottom-left handle & caption crop.
        guard let ocrLines = recognizeCaptionLines(in: oriented), !ocrLines.isEmpty else {
            return nil
        }

        let combinedLower = ocrLines.joined(separator: " ").lowercased()
        if Self.selfAppKeywords.contains(where: { combinedLower.contains($0) }) {
            return nil
        }

        let parsed = Self.parseHandleAndCaption(from: ocrLines)
        guard !parsed.handle.isEmpty || parsed.caption.count >= 8 else {
            return nil
        }

        // 2. Sample HSV red-pixel ratio in the Like (heart) icon region.
        let adjustedY = min(
            max(Self.baseHeartTopLeftROI.minY + calibration.heartBoxVerticalOffset, 0.35),
            0.78
        )
        let heartROI = CGRect(
            x: Self.baseHeartTopLeftROI.minX,
            y: adjustedY,
            width: Self.baseHeartTopLeftROI.width,
            height: Self.baseHeartTopLeftROI.height
        )
        let heartResult = heartDetector.detectLikedHeart(
            in: oriented,
            context: ciContext,
            topLeftNormalizedROI: heartROI,
            redRatioThreshold: calibration.redRatioThreshold
        )

        return FrameObservation(
            timestamp: timestamp,
            creatorHandle: parsed.handle,
            captionSnippet: parsed.caption,
            isLiked: heartResult.isLiked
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
