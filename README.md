# InstaPulse (iOS)

A personal, privacy-first, on-device iOS utility that tracks Instagram usage and provides granular Reels analytics via user-initiated ReplayKit screen capture + Vision OCR — plus optional passive background Screen Time monitoring when signed with a paid Apple Developer account.

> **100% On-Device:** No cloud backend, no Instagram login/credentials, and no scraping. All metrics stay locally on your device.

## Architecture (3 Targets)

| Target | Type | Responsibility |
| --- | --- | --- |
| `InstaPulse` | Main iOS App (SwiftUI) | Onboarding, `@Observable` dashboard, Swift Charts, Likes/History logs, Settings & calibration. |
| `ActivityMonitorExtension` | `DeviceActivityMonitor` Extension | Passive background monitoring (00:00–23:59), 15m milestone tracking, 1-hour local notification, optional `ManagedSettings` shield (requires paid Family Controls entitlement). |
| `BroadcastUploadExtension` | ReplayKit Upload Extension | Throttled frame capture (0.8s / ~1.25 FPS), `Vision` `.fast` OCR for `@handle`/caption deduplication (2-frame debounce), HSV red-heart Like detection. |

### Directory Structure

```text
├── .github/workflows/build-ios.yml       # Automated unsigned .ipa build on macOS runner
├── project.yml                           # XcodeGen specification (iOS 18.0+, Swift 5.0)
├── InstaPulse.xcodeproj/                 # Generated multi-target Xcode project
├── Shared/
│   ├── AppConstants.swift                # App Group ID, bundle IDs, build flag, throttling
│   ├── Models.swift                      # DailyUsageStats, ReelInteractionEvent, calibration
│   ├── SharedStore.swift                 # flock-coordinated atomic JSON store (per-day events)
│   ├── ContentCategorizer.swift          # Lightweight keyword/handle classifier (no ML model)
│   ├── ScreenTimeIdentifiers.swift       # Linked only in InstaPulse + ActivityMonitorExtension
│   └── ScreenTimeSelectionStore.swift    # FamilyActivitySelection App Group persistence
├── InstaPulse/
│   ├── InstaPulse.free.entitlements      # Default for free Apple ID sideloading (App Group only)
│   ├── InstaPulse.entitlements           # Paid dev build (App Group + Family Controls)
│   ├── InstaPulseApp.swift
│   ├── Services/                         # AppState, ScreenTimeManager, NotificationManager
│   ├── Components/                       # BroadcastPickerView, CategoryBadge, StatCardView
│   └── Views/                            # Onboarding, Dashboard, Likes Log, History, Settings
├── ActivityMonitorExtension/
│   ├── ActivityMonitorExtension.free.entitlements
│   ├── ActivityMonitorExtension.entitlements
│   └── DeviceActivityMonitorExtension.swift
└── BroadcastUploadExtension/
    ├── BroadcastUploadExtension.entitlements
    ├── SampleHandler.swift               # 0.8s throttle + autoreleasepool + heartbeat
    ├── FrameAnalyzer.swift               # Bottom-left crop + VNRecognizeTextRequest (.fast)
    ├── HeartColorDetector.swift          # Fixed 40x40 RGBA8 HSV red-pixel sampler
    └── ReelDeduplicator.swift            # 2-consecutive-frame confirmation & Jaccard dedup
```

## No Mac? Build via GitHub Actions & Sideload from Windows (Free Apple ID)

1. **Download the Built `.ipa`**
   - Open your GitHub repository → **Actions** tab → click the latest **Build Unsigned iOS IPA** run.
   - Under **Artifacts**, download **`InstaPulse-unsigned-ipa`** and unzip it on Windows to get `InstaPulse.ipa`.

2. **Install onto Your iPhone (Sideloadly or AltStore)**
   - **AltStore (Recommended for App Groups):** AltStore automatically rewrites Bundle IDs and App Group IDs so `InstaPulse` and `BroadcastUploadExtension` share captured Reels cleanly on a free Apple ID.
   - **Sideloadly:** Drag `InstaPulse.ipa` into Sideloadly, enter your free Apple ID, and click **Start**. Enable **Developer Mode** on your iPhone (**Settings → Privacy & Security → Developer Mode**) and trust your Apple ID profile (**Settings → General → VPN & Device Management**).
   - Note: `BroadcastPickerView` automatically resolves `$(Bundle.main.bundleIdentifier).BroadcastUploadExtension`, so the **Start Live Tracking** button continues to work even when AltStore/Sideloadly appends a Team ID suffix to your bundle IDs.

3. **Free Apple ID Compatibility Notes**
   - Apple restricts `com.apple.developer.family-controls` (passive Screen Time monitoring & app shields) to **paid Apple Developer accounts** with explicit entitlement approval.
   - By default, GitHub Actions builds with `*.free.entitlements` (without `family-controls`) and without `-DFAMILY_CONTROLS_ENABLED`. The app launches cleanly without crashing, skips restricted Screen Time calls, and keeps **Live Reels tracking, Likes Log, Swift Charts, Local Notifications, Calibration, Sample Data, and JSON Export** working.
   - Free Apple ID sideloads expire every 7 days (refresh via AltServer/Sideloadly).

4. **Paid Apple Developer Build (Optional Later)**
   - Go to **Actions → Build Unsigned iOS IPA → Run workflow** and check **`enable_family_controls`** to build with the full `*.entitlements` and `-DFAMILY_CONTROLS_ENABLED`.
   - Or open `InstaPulse.xcodeproj` on macOS, enable **Family Controls** + **App Groups**, and add `FAMILY_CONTROLS_ENABLED` to **Active Compilation Conditions**.

## Implementation Notes

- **Deployment Target:** Set to **iOS 18.0** in `project.yml` and `InstaPulse.xcodeproj` for reliable compilation on GitHub's `macos-latest` runners (works on iOS 18, 26, and 27).
- **Cross-Process Safety:** `SharedStore` uses a POSIX `flock` advisory lock around atomic JSON writes inside the App Group container (with a standalone Application Support fallback if App Groups are unavailable), and partitions Reel events into `events/YYYY-MM-DD.json` to respect the ~50 MB broadcast extension memory cap.
- **Broadcast Calibration:** Adjust **Red Heart Threshold** and **Heart Icon Vertical Offset** in **Settings → Live Capture Calibration** if Instagram shifts the Reels Like heart position on your iPhone screen size.
- **Preview Immediately:** Open **Settings → Load 7-Day Sample Data** after installing to preview the Dashboard charts, Likes Log, and 7-Day History right away.
