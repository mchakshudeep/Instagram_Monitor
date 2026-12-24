import SwiftUI
import Charts

struct DashboardView: View {
    @Bindable var appState: AppState
    @Binding var selectedTab: Int
    @State private var useDonutChart = false

    private var recentLikedPreview: [ReelInteractionEvent] {
        Array(appState.todayEvents.filter(\.isLiked).prefix(3))
    }

    private var isBroadcastActive: Bool {
        appState.broadcastState == .active || appState.broadcastState == .starting
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if !appState.store.isUsingAppGroupContainer {
                        appGroupWarningCard
                    }

                    if let banner = appState.statusBannerMessage {
                        statusToast(banner, isError: false)
                    } else if let error = appState.lastErrorMessage {
                        statusToast(error, isError: true)
                    }

                    liveTrackingCard
                    dailyTimeCard

                    HStack(spacing: 12) {
                        StatCardView(
                            title: "Reels Scrolled",
                            value: "\(appState.todayStats.reelsScrolled)",
                            subtitle: "Active capture today",
                            systemImage: "play.rectangle.on.rectangle.fill",
                            tint: .purple
                        )
                        StatCardView(
                            title: "Liked Reels",
                            value: "\(appState.todayStats.likedCount)",
                            subtitle: likeRateSubtitle,
                            systemImage: "heart.fill",
                            tint: .red
                        )
                    }

                    topCategoriesCard
                    likedPreviewCard
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("InstaPulse")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        appState.refreshAll()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel("Refresh Stats")
                }
            }
            .refreshable {
                appState.refreshAll()
            }
        }
    }

    // MARK: - Cards

    private var liveTrackingCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                HStack(spacing: 8) {
                    Circle()
                        .fill(isBroadcastActive ? Color.red : Color.secondary.opacity(0.4))
                        .frame(width: 10, height: 10)
                    Text(broadcastTitle)
                        .font(.subheadline.weight(.semibold))
                }
                Spacer()
                Text(isBroadcastActive
                     ? "Active • \(appState.ipcSnapshot.framesSampled)f"
                     : "On-Device")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(isBroadcastActive ? .red : .secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background((isBroadcastActive ? Color.red : Color(.tertiarySystemFill)).opacity(isBroadcastActive ? 0.14 : 1.0), in: Capsule())
            }

            Text(isBroadcastActive
                 ? "Switch to Instagram and browse Reels. Keep the iOS red status indicator active to count scrolls, likes, and categories."
                 : "Tap below before browsing Reels to start throttled on-device OCR and heart detection.")
                .font(.caption)
                .foregroundStyle(.secondary)

            BroadcastPickerButton(isActive: isBroadcastActive)
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var dailyTimeCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Daily Instagram Time")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                    Text("Today: \(appState.todayStats.formattedDuration)")
                        .font(.system(.title, design: .rounded, weight: .bold))
                        .contentTransition(.numericText())
                }
                Spacer()
                limitStatusBadge
            }

            ProgressView(value: appState.progressTowardLimit)
                .tint(appState.isLimitReached ? .red : .accentColor)
                .scaleEffect(x: 1, y: 1.5, anchor: .center)

            HStack {
                Text("Goal: \(AppConstants.formatDuration(minutes: appState.dailyLimitMinutes))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if appState.shieldCurrentlyApplied {
                    Label("Shield Active", systemImage: "lock.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.red)
                } else if appState.todayStats.totalMinutes == 0 {
                    Text(appState.supportsScreenTime ? "Tracks in 15m milestones" : "Counts during Live Tracking")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("\(Int(appState.progressTowardLimit * 100))% of daily limit")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var limitStatusBadge: some View {
        let reached = appState.isLimitReached
        return Text(reached ? "Limit Reached" : "On Track")
            .font(.caption.weight(.semibold))
            .foregroundStyle(reached ? .red : .green)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background((reached ? Color.red : Color.green).opacity(0.14), in: Capsule())
    }

    private var topCategoriesCard: some View {
        let categories = appState.todayStats.sortedCategories
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Top Content Categories")
                    .font(.headline)
                Spacer()
                if !categories.isEmpty {
                    Picker("Chart Style", selection: $useDonutChart) {
                        Image(systemName: "chart.bar.fill").tag(false)
                        Image(systemName: "chart.pie.fill").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 84)
                }
            }

            if categories.isEmpty {
                ContentUnavailableView(
                    "No Categories Yet",
                    systemImage: "chart.bar.doc.horizontal",
                    description: Text("Start a Live Tracking session while watching Reels, or load sample data in Settings.")
                )
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            } else if useDonutChart {
                Chart(categories, id: \.category) { item in
                    SectorMark(
                        angle: .value("Count", item.count),
                        innerRadius: .ratio(0.55),
                        angularInset: 1.5
                    )
                    .foregroundStyle(CategoryPalette.color(for: item.category))
                    .cornerRadius(4)
                }
                .frame(height: 200)

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 6) {
                    ForEach(categories, id: \.category) { item in
                        HStack(spacing: 6) {
                            Circle()
                                .fill(CategoryPalette.color(for: item.category))
                                .frame(width: 8, height: 8)
                            Text(item.category)
                                .font(.caption)
                                .lineLimit(1)
                            Spacer()
                            Text("\(item.count)")
                                .font(.caption.monospacedDigit().weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } else {
                Chart(categories, id: \.category) { item in
                    BarMark(
                        x: .value("Reels", item.count),
                        y: .value("Category", item.category)
                    )
                    .foregroundStyle(CategoryPalette.color(for: item.category).gradient)
                    .cornerRadius(6)
                    .annotation(position: .trailing) {
                        Text("\(item.count)")
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                .chartXAxis(.hidden)
                .chartYAxis {
                    AxisMarks(position: .leading) { _ in
                        AxisValueLabel()
                    }
                }
                .frame(height: max(CGFloat(categories.count) * 34, 120))
            }
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var likedPreviewCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Recent Liked Reels")
                    .font(.headline)
                Spacer()
                Button("See All") {
                    selectedTab = 1
                }
                .font(.subheadline.weight(.medium))
            }

            if recentLikedPreview.isEmpty {
                Text("No liked Reels logged today yet. Heart detection runs automatically during Live Tracking.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            } else {
                ForEach(recentLikedPreview) { event in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(event.displayHandle)
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            Text(event.timestamp, style: .time)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Image(systemName: "heart.fill")
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                        Text(event.captionSnippet)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                        CategoryBadge(category: event.inferredCategory)
                    }
                    if event.id != recentLikedPreview.last?.id {
                        Divider()
                    }
                }
            }
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var appGroupWarningCard: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                .foregroundStyle(.blue)
            VStack(alignment: .leading, spacing: 2) {
                Text("Free Sideload Sync Active (Darwin IPC)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                Text("Live Reels counts, likes, categories, and session time sync automatically when Live Tracking is ON. Captions & @handles require App Groups.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func statusToast(_ message: String, isError: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: isError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                .foregroundStyle(isError ? .red : .green)
            Text(message)
                .font(.caption)
            Spacer()
            Button {
                appState.statusBannerMessage = nil
                appState.lastErrorMessage = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background((isError ? Color.red : Color.green).opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - Helpers

    private var broadcastTitle: String {
        switch appState.broadcastState {
        case .active: return "Live Tracking Active"
        case .starting: return "Starting Capture..."
        case .paused: return "Tracking Paused"
        case .failed: return "Capture Error"
        case .finished, .idle: return "Live Tracking Ready"
        }
    }

    private var likeRateSubtitle: String {
        guard appState.todayStats.reelsScrolled > 0 else { return "0% of scrolled" }
        let pct = Int((Double(appState.todayStats.likedCount) / Double(appState.todayStats.reelsScrolled)) * 100)
        return "\(pct)% of scrolled"
    }
}
