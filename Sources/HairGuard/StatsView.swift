import Charts
import SwiftUI

private struct DailyCount: Identifiable {
    let id = UUID()
    let day: Date
    let pulls: Int
    let approaches: Int
}

struct StatsView: View {
    @State private var daily: [DailyCount] = []
    @State private var todayPulls = 0
    @State private var todayApproaches = 0
    @State private var todayMinutes = 0.0

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("今日概览").font(.headline)
            HStack(spacing: 24) {
                StatTile(title: "拔毛次数", value: "\(todayPulls)")
                StatTile(title: "提前预警次数", value: "\(todayApproaches)")
                StatTile(title: "累计时长", value: String(format: "%.1f 分钟", todayMinutes))
            }

            Text("最近 14 天趋势").font(.headline)
            Chart(daily) { item in
                BarMark(x: .value("日期", item.day, unit: .day), y: .value("拔毛次数", item.pulls))
                    .foregroundStyle(.red)
                BarMark(x: .value("日期", item.day, unit: .day), y: .value("预警次数", item.approaches))
                    .foregroundStyle(.yellow.opacity(0.6))
            }
            .frame(height: 220)

            Spacer()
        }
        .padding(20)
        .frame(minWidth: 520, minHeight: 380)
        .onAppear(perform: reload)
    }

    private func reload() {
        let events = EventLogger.shared.loadAll()
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())

        let todaysEvents = events.filter { calendar.isDate($0.timestamp, inSameDayAs: today) }
        todayPulls = todaysEvents.filter { $0.type == "pull" }.count
        todayApproaches = todaysEvents.filter { $0.type == "approach" }.count
        todayMinutes = todaysEvents.filter { $0.type == "pull" }.reduce(0.0) { $0 + $1.durationSec } / 60.0

        var buckets: [Date: (pulls: Int, approaches: Int)] = [:]
        for offset in stride(from: 13, through: 0, by: -1) {
            if let day = calendar.date(byAdding: .day, value: -offset, to: today) {
                buckets[day] = (0, 0)
            }
        }
        for event in events {
            let day = calendar.startOfDay(for: event.timestamp)
            guard buckets[day] != nil else { continue }
            if event.type == "pull" {
                buckets[day]!.pulls += 1
            } else {
                buckets[day]!.approaches += 1
            }
        }
        daily = buckets.keys.sorted().map { day in
            let bucket = buckets[day]!
            return DailyCount(day: day, pulls: bucket.pulls, approaches: bucket.approaches)
        }
    }
}

private struct StatTile: View {
    let title: String
    let value: String

    var body: some View {
        VStack(alignment: .leading) {
            Text(value).font(.system(size: 24, weight: .bold))
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
        .frame(minWidth: 90, alignment: .leading)
    }
}
