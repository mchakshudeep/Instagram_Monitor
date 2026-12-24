import SwiftUI
import ReplayKit
import UIKit

/// SwiftUI wrapper around `RPSystemBroadcastPickerView` pre-targeted to `BroadcastUploadExtension`.
/// Overlaid transparently on top of a custom SwiftUI button label so tapping anywhere opens
/// the native iOS Screen Broadcast sheet cleanly.
struct BroadcastPickerButton: View {
    let isActive: Bool

    var body: some View {
        ZStack {
            HStack(spacing: 10) {
                Image(systemName: isActive ? "stop.circle.fill" : "record.circle.fill")
                    .font(.title3.weight(.semibold))
                    .symbolEffect(.pulse, isActive: isActive)
                Text(isActive ? "Manage Live Tracking" : "Start Live Tracking")
                    .font(.headline)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .frame(height: 50)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(isActive ? Color.red.gradient : Color.accentColor.gradient)
            )
            .allowsHitTesting(false)

            SystemBroadcastPickerRepresentable(preferredExtension: Self.resolvedBroadcastExtensionBundleID)
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .contentShape(Rectangle())
                .accessibilityLabel(isActive ? "Manage Live Tracking" : "Start Live Tracking")
        }
    }

    /// Adapts automatically when Sideloadly/AltStore appends a Team ID suffix to bundle IDs.
    private static var resolvedBroadcastExtensionBundleID: String {
        if let mainID = Bundle.main.bundleIdentifier, !mainID.isEmpty {
            return "\(mainID).BroadcastUploadExtension"
        }
        return AppConstants.broadcastExtensionBundleID
    }
}

private final class FullBoundsBroadcastPickerView: RPSystemBroadcastPickerView {
    override func layoutSubviews() {
        super.layoutSubviews()
        for subview in subviews {
            if let button = subview as? UIButton {
                button.frame = bounds
                button.setImage(nil, for: .normal)
                button.setTitle(nil, for: .normal)
                button.backgroundColor = .clear
            }
        }
    }
}

private struct SystemBroadcastPickerRepresentable: UIViewRepresentable {
    let preferredExtension: String

    func makeUIView(context: Context) -> FullBoundsBroadcastPickerView {
        let picker = FullBoundsBroadcastPickerView(frame: .zero)
        picker.preferredExtension = preferredExtension
        picker.showsMicrophoneButton = false
        picker.backgroundColor = .clear
        return picker
    }

    func updateUIView(_ uiView: FullBoundsBroadcastPickerView, context: Context) {
        uiView.preferredExtension = preferredExtension
        uiView.setNeedsLayout()
    }
}
