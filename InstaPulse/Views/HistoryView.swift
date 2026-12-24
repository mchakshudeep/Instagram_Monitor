import SwiftUI
import Charts

struct HistoryView: View {
    @Bindable var appState: AppState

    private var avgDailyMinutes: Int {
        guard !appState.weeklyStats.isEmpty else { return 0 }
        let total = appState.weeklyStats.reduce(0) { $0 + $1.totalMinutes }
        return total / appState.weeklyStats.count
    }

    private var totalReels: Int {
        appState.weeklyStats.reduce(0) { $0 + $1.reelsScrolled }
    }

    private var totalLikes: Int {
        appState.weeklyStats.reduce(0) { $0 + $1.likedCount }
    }

    private var topWeeklyCategory: String {
        var totals: [String: Int] = [:]
        for day in appState.weeklyStats {
            for (category, count) in day.categoryCounts {
                totals[category, default: 0] += count
            }
        }
        return totals.max(by: { $0.value < $1.value })?.key ?? "—"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                        StatCardView(
                            title: "Avg Time / Day",
                            value: AppConstants.formatDuration(minutes: avgDailyMinutes),
                            subtitle: "Last 7 days",
                            systemImage: "clock.fill",
                            tint: .blue
                        )
                        StatCardView(
                            title: "Reels Scrolled",
                            value: "\(totalReels)",
                            subtitle: "\(totalLikes) liked",
                            systemImage: "play.rectangle.fill",
                            tint: .purple
                        )
                    }

                    HStack {
                        Image(systemName: "trophy.fill")
                            .foregroundStyle(.orange)
                        Text("Top 7-Day Category:")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if topWeeklyCategory != "—" {
                            CategoryBadge(category: topWeeklyCategory)
                        } else {
                            Text("—").foregroundStyle(.secondary)
                        }
                    }
                    .padding(14)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                    timeChartCard
                    reelsChartCard
                    dailyBreakdownCard
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("7-Day History")
            .refreshable {
                appState.refreshAll()
            }
        }
    }

    private var timeChartCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Daily Time Spent (Minutes)")
                .font(.headline)

            Chart {
                ForEach(appState.weeklyStats) { day in
                    BarMark(
                        x: .value("Day", shortWeekday(for: day.id)),
                        y: .value("Minutes", day.totalMinutes)
                    )
                    .foregroundStyle(day.totalMinutes >= appState.dailyLimitMinutes ? Color.red.gradient : Color.blue.gradient)
                    .cornerRadius(6)
                }

                RuleMark(y: .value("Limit", appState.dailyLimitMinutes))
                    .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                    .foregroundStyle(.orange)
                    .annotation(position: .top, alignment: .trailing) {
                        Text("\(appState.dailyLimitMinutes)m limit")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.orange)
                    }
            }
            .frame(height: 190)
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var reelsChartCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Daily Reels Counted")
                .font(.headline)

            Chart(appState.weeklyStats) { day in
                AreaMark(
                    x: .value("Day", shortWeekday(for: day.id)),
                    y: .value("Reels", day.reelsScrolled)
                )
                .foregroundStyle(Color.purple.opacity(0.18).gradient)

                LineMark(
                    x: .value("Day", shortWeekday(for: day.id)),
                    y: .value("Reels", day.reelsScrolled)
                )
                .foregroundStyle(.purple)
                .lineStyle(StrokeStyle(lineWidth: 2.5))
                .interpolationMethod(.catmullRom)

                PointMark(
                    x: .value("Day", shortWeekday(for: day.id)),
                    y: .value("Reels", day.reelsScrolled)
                )
                .foregroundStyle(.purple)
            }
            .frame(height: 170)
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var dailyBreakdownCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Daily Summary")
                .font(.headline)

            ForEach(appState.weeklyStats.reversed()) { day in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(displayDate(for: day.id))
                            .font(.subheadline.weight(.semibold))
                        Text("\(day.reelsScrolled) reels • \(day.likedCount) liked")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(day.formattedDuration)
                        .font(.subheadline.monospacedDigit().weight(.semibold))
                        .foregroundStyle(day.totalMinutes >= appState.dailyLimitMinutes ? .red : .primary)
                }
                if day.id != appState.weeklyStats.first?.id {
                    Divider()
                }
            }
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func shortWeekday(for dayID: String) -> String {
        guard let date = AppConstants.date(fromDayIdentifier: dayID) else { return dayID }
        let formatter = DateFormatter()
        formatter.dateFormat = "EEE"
        return formatter.string(from: date)
    }

    private func displayDate(for dayID: String) -> String {
        if dayID == AppConstants.dayIdentifier() { return "Today" }
        guard let date = AppConstants.date(fromDayIdentifier: dayID) else { return dayID }
        let formatter = DateFormatter()
        formatter.dateFormat = "EEEE, MMM d"
        return formatter.string(from: date)
    }
}
