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

    private var todaysEvents: [GuardEvent] {
        store.events.filter { calendar.isDate($0.timestamp, inSameDayAs: today) }
    }

    private var todayPulls: Int { todaysEvents.filter { $0.type == "pull" }.count }
    private var todayMinutes: Double {
        todaysEvents.filter { $0.type == "pull" }.reduce(0.0) { $0 + $1.durationSec } / 60.0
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

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("今日概览").font(.headline)
            HStack(spacing: 24) {
                StatTile(title: "拔毛次数", value: "\(todayPulls)")
                StatTile(title: "累计时长", value: String(format: "%.1f 分钟", todayMinutes))
            }

            Text("最近 14 天趋势").font(.headline)
            Chart(daily) { item in
                BarMark(x: .value("日期", item.day, unit: .day), y: .value("拔毛次数", item.pulls))
                    .foregroundStyle(.red)
            }
            .frame(height: 220)

            Spacer()
        }
        .padding(20)
        .frame(minWidth: 520, minHeight: 380)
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
