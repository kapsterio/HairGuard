import AppKit
import SwiftUI

/// Browses saved pull screenshots grouped by day (newest day/item first),
/// with a live-updating list via `PullScreenshotService`'s `@Published`
/// array. Clicking a thumbnail opens the full image in the system's default
/// viewer (Preview) rather than a bespoke in-app viewer.
struct ScreenshotsView: View {
    @ObservedObject private var store = PullScreenshotService.shared

    private var calendar: Calendar { Calendar.current }
    private let columns = [GridItem(.adaptive(minimum: 130, maximum: 160), spacing: 12)]

    private var groupedByDay: [(day: Date, items: [PullScreenshot])] {
        let groups = Dictionary(grouping: store.screenshots) { calendar.startOfDay(for: $0.date) }
        return groups.keys.sorted(by: >).map { day in
            (day: day, items: (groups[day] ?? []).sorted { $0.date > $1.date })
        }
    }

    var body: some View {
        ScrollView {
            if store.screenshots.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text("还没有截图，检测到抓头发时会自动保存一张")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 240)
            } else {
                VStack(alignment: .leading, spacing: 20) {
                    ForEach(groupedByDay, id: \.day) { group in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(dayLabel(group.day)).font(.headline)
                            LazyVGrid(columns: columns, spacing: 12) {
                                ForEach(group.items) { item in
                                    ScreenshotThumbnail(item: item)
                                }
                            }
                        }
                    }
                }
                .padding(20)
            }
        }
        .frame(minWidth: 520, minHeight: 380)
    }

    private func dayLabel(_ day: Date) -> String {
        if calendar.isDateInToday(day) { return "今天" }
        if calendar.isDateInYesterday(day) { return "昨天" }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy年M月d日"
        return formatter.string(from: day)
    }
}

private struct ScreenshotThumbnail: View {
    let item: PullScreenshot
    @State private var image: NSImage?

    var body: some View {
        Button {
            NSWorkspace.shared.open(item.url)
        } label: {
            VStack(spacing: 4) {
                Group {
                    if let image {
                        Image(nsImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                    } else {
                        Rectangle().fill(.quaternary)
                    }
                }
                .frame(width: 140, height: 105)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.separator, lineWidth: 1))

                Text(timeLabel(item.date))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
        .help("点击在预览中打开")
        .task(id: item.url) {
            image = NSImage(contentsOf: item.url)
        }
    }

    private func timeLabel(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: date)
    }
}
