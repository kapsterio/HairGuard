import Charts
import SwiftUI

private struct DailyCount: Identifiable {
    let id: Date
    let day: Date
    let pulls: Int
}

struct StatsView: View {
    @ObservedObject private var store = EventLogger.shared

    private var calendar: Calendar { Calendar.current }
    private var today: Date { calendar.startOfDay(for: Date()) }

    private var todaysPulls: [GuardEvent] {
        store.events.filter {
            $0.type == "pull" && calendar.isDate($0.timestamp, inSameDayAs: today)
        }
    }

    private var todayPullCount: Int { todaysPulls.count }

    private var todayDurationSeconds: Double {
        todaysPulls.reduce(0.0) { $0 + $1.durationSec }
    }

    private var todayDurationText: String {
        if todayDurationSeconds < 60 {
            return L10n.format("stats.durationSeconds", Int(todayDurationSeconds.rounded()))
        }
        return L10n.format("stats.durationMinutes", todayDurationSeconds / 60.0)
    }

    private var daily: [DailyCount] {
        var buckets: [Date: Int] = [:]
        for offset in stride(from: 13, through: 0, by: -1) {
            if let day = calendar.date(byAdding: .day, value: -offset, to: today) {
                buckets[day] = 0
            }
        }
        for event in store.events where event.type == "pull" {
            let day = calendar.startOfDay(for: event.timestamp)
            guard buckets[day] != nil else { continue }
            buckets[day]! += 1
        }
        return buckets.keys.sorted().map { day in
            DailyCount(id: day, day: day, pulls: buckets[day]!)
        }
    }

    private var fourteenDayTotal: Int {
        daily.reduce(0) { $0 + $1.pulls }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    StatCard(
                        title: L10n.string("stats.todayPulls"),
                        value: "\(todayPullCount)",
                        unit: L10n.string("stats.countUnit"),
                        systemImage: "hand.raised",
                        tint: todayPullCount > 0 ? .red : .green
                    )
                    StatCard(
                        title: L10n.string("stats.todayDuration"),
                        value: todayDurationText,
                        unit: nil,
                        systemImage: "clock",
                        tint: .orange
                    )
                    StatCard(
                        title: L10n.string("stats.fourteenDayTotal"),
                        value: "\(fourteenDayTotal)",
                        unit: L10n.string("stats.countUnit"),
                        systemImage: "calendar",
                        tint: .accentColor
                    )
                }

                trendCard
            }
            .padding(20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var trendCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text(L10n.string("stats.trendTitle"))
                    .font(.headline)
                Spacer()
                Text(L10n.string("stats.trendSubtitle"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Chart(daily) { item in
                BarMark(
                    x: .value(L10n.string("stats.chartDate"), item.day, unit: .day),
                    y: .value(L10n.string("stats.chartCount"), item.pulls)
                )
                .foregroundStyle(Color.red.gradient)
                .cornerRadius(4)
            }
            .chartXAxis {
                AxisMarks(values: .stride(by: .day, count: 2)) { value in
                    AxisGridLine()
                    AxisTick()
                    AxisValueLabel(format: .dateTime.month(.defaultDigits).day(.defaultDigits))
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading) {
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                    AxisValueLabel()
                }
            }
            .frame(height: 240)
            .overlay {
                if fourteenDayTotal == 0 {
                    VStack(spacing: 6) {
                        Image(systemName: "checkmark.seal")
                            .font(.title2)
                            .foregroundStyle(.green)
                        Text(L10n.string("stats.emptyTrend"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
        )
    }
}

private struct StatCard: View {
    let title: String
    let value: String
    let unit: String?
    let systemImage: String
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.callout)
                    .foregroundStyle(tint)
                Text(title)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value)
                    .font(.system(size: 26, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                if let unit, !unit.isEmpty {
                    Text(unit)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
        )
    }
}
