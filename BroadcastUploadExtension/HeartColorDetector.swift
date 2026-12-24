import Foundation
import CoreImage
import CoreGraphics

/// Result of HSV red-pixel sampling inside the Instagram Reels Like (heart) bounding box.
struct HeartSampleResult: Sendable {
    let redRatio: Double
    let outerRedRatio: Double
    let isLiked: Bool
}

/// Lightweight, fixed-buffer HSV color detector for Instagram's filled red Like heart icon.
/// Renders only a tiny 40x40 RGBA8 crop (~6.4 KB) so memory stays flat inside the 50 MB extension cap.
final class HeartColorDetector {
    private static let sampleSize = 40
    private var pixelBuffer = [UInt8](repeating: 0, count: sampleSize * sampleSize * 4)
    private let colorSpace = CGColorSpaceCreateDeviceRGB()

    /// Samples the normalized top-down `roi` region (origin at top-left) inside `orientedImage`.
    func detectLikedHeart(
        in orientedImage: CIImage,
        context: CIContext,
        topLeftNormalizedROI: CGRect,
        redRatioThreshold: Double
    ) -> HeartSampleResult {
        let extent = orientedImage.extent
        guard extent.width > 1, extent.height > 1 else {
            return HeartSampleResult(redRatio: 0, outerRedRatio: 0, isLiked: false)
        }

        // Convert visual top-left normalized rect to Core Image bottom-left pixel rect.
        let cropX = extent.minX + topLeftNormalizedROI.minX * extent.width
        let cropY = extent.minY + (1.0 - topLeftNormalizedROI.maxY) * extent.height
        let cropWidth = max(1.0, topLeftNormalizedROI.width * extent.width)
        let cropHeight = max(1.0, topLeftNormalizedROI.height * extent.height)
        let cropRect = CGRect(x: cropX, y: cropY, width: cropWidth, height: cropHeight)
            .intersection(extent)

        guard cropRect.width >= 4, cropRect.height >= 4 else {
            return HeartSampleResult(redRatio: 0, outerRedRatio: 0, isLiked: false)
        }

        let size = Self.sampleSize
        let scaleX = CGFloat(size) / cropRect.width
        let scaleY = CGFloat(size) / cropRect.height

        let transformed = orientedImage
            .cropped(to: cropRect)
            .transformed(by: CGAffineTransform(translationX: -cropRect.minX, y: -cropRect.minY))
            .transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))

        let targetBounds = CGRect(x: 0, y: 0, width: size, height: size)
        pixelBuffer.withUnsafeMutableBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            context.render(
                transformed,
                toBitmap: baseAddress,
                rowBytes: size * 4,
                bounds: targetBounds,
                format: .RGBA8,
                colorSpace: colorSpace
            )
        }

        var innerTotal = 0
        var innerRed = 0
        var outerTotal = 0
        var outerRed = 0

        let inset = size / 6

        for y in 0..<size {
            for x in 0..<size {
                let offset = (y * size + x) * 4
                let r = Double(pixelBuffer[offset]) / 255.0
                let g = Double(pixelBuffer[offset + 1]) / 255.0
                let b = Double(pixelBuffer[offset + 2]) / 255.0

                let isRed = Self.isHighSaturationRed(r: r, g: g, b: b)
                let isOuterBand = x < inset || x >= size - inset || y < inset || y >= size - inset

                if isOuterBand {
                    outerTotal += 1
                    if isRed { outerRed += 1 }
                } else {
                    innerTotal += 1
                    if isRed { innerRed += 1 }
                }
            }
        }

        let innerRatio = innerTotal > 0 ? Double(innerRed) / Double(innerTotal) : 0
        let outerRatio = outerTotal > 0 ? Double(outerRed) / Double(outerTotal) : 0

        // Guard against full-screen red video frames passing behind an unliked transparent heart.
        let looksLikeSolidRedBackground = outerRatio > 0.70 && innerRatio < outerRatio + 0.08
        let isLiked = innerRatio >= redRatioThreshold && !looksLikeSolidRedBackground

        return HeartSampleResult(
            redRatio: innerRatio,
            outerRedRatio: outerRatio,
            isLiked: isLiked
        )
    }

    /// Converts RGB (0...1) to HSV and matches Instagram's coral-red filled heart
    /// (`H ≈ 0°–15°` or `345°–360°`, `S > 0.6`, `V > 0.4`).
    static func isHighSaturationRed(r: Double, g: Double, b: Double) -> Bool {
        let maxC = max(r, max(g, b))
        let minC = min(r, min(g, b))
        let delta = maxC - minC

        guard maxC > 0.40, delta > 0.001 else { return false }

        let saturation = delta / maxC
        guard saturation > 0.60 else { return false }

        let hue: Double
        if maxC == r {
            var h = ((g - b) / delta).truncatingRemainder(dividingBy: 6.0)
            if h < 0 { h += 6.0 }
            hue = h * 60.0
        } else if maxC == g {
            hue = (((b - r) / delta) + 2.0) * 60.0
        } else {
            hue = (((r - g) / delta) + 4.0) * 60.0
        }

        return hue <= 15.0 || hue >= 345.0
    }
}
