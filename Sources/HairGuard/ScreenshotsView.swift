import AppKit
import ImageIO
import SwiftUI

/// Browses saved pull screenshots grouped by day (newest day/item first),
/// with a live-updating list via `PullScreenshotService`'s `@Published`
/// array. Clicking a thumbnail opens the full image in the system's default
/// viewer (Preview); a "选择" mode in the window toolbar supports
/// multi-selecting thumbnails for batch deletion, alongside per-item delete
/// via hover button / context menu.
struct ScreenshotsView: View {
    @ObservedObject private var store = PullScreenshotService.shared
    @State private var isSelecting = false
    @State private var selectedURLs: Set<URL> = []
    @State private var pendingDeletion: PendingDeletion?

    private struct PendingDeletion: Identifiable {
        let id = UUID()
        let items: [PullScreenshot]
        let message: String
    }

    private var calendar: Calendar { Calendar.current }
    private let columns = [GridItem(.adaptive(minimum: 136, maximum: 168), spacing: 14)]

    private var groupedByDay: [(day: Date, items: [PullScreenshot])] {
        let groups = Dictionary(grouping: store.screenshots) { calendar.startOfDay(for: $0.date) }
        return groups.keys.sorted(by: >).map { day in
            (day: day, items: (groups[day] ?? []).sorted { $0.date > $1.date })
        }
    }

    var body: some View {
        Group {
            if store.screenshots.isEmpty {
                ContentUnavailableView(
                    "暂无截图",
                    systemImage: "photo.on.rectangle.angled",
                    description: Text("检测到抓头发时会自动保存")
                )
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        actionBar
                        content
                    }
                    .padding(20)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .confirmationDialog(
            pendingDeletion?.message ?? "",
            isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }),
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) {
                guard let items = pendingDeletion?.items else { return }
                store.delete(items)
                selectedURLs.subtract(items.map(\.url))
                if selectedURLs.isEmpty { isSelecting = false }
            }
            Button("取消", role: .cancel) {}
        }
    }

    private var actionBar: some View {
        HStack(spacing: 10) {
            if isSelecting {
                Text("已选 \(selectedURLs.count) 张")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer()
                Button(selectedURLs.count == store.screenshots.count ? "取消全选" : "全选") {
                    if selectedURLs.count == store.screenshots.count {
                        selectedURLs.removeAll()
                    } else {
                        selectedURLs = Set(store.screenshots.map(\.url))
                    }
                }
                Button("删除所选", role: .destructive) {
                    let items = store.screenshots.filter { selectedURLs.contains($0.url) }
                    guard !items.isEmpty else { return }
                    pendingDeletion = PendingDeletion(
                        items: items,
                        message: "确定删除这 \(items.count) 张截图吗？此操作无法撤销。"
                    )
                }
                .disabled(selectedURLs.isEmpty)
                Button("完成") {
                    isSelecting = false
                    selectedURLs.removeAll()
                }
            } else {
                Spacer()
                Button("选择") {
                    isSelecting = true
                }
            }
        }
        .controlSize(.small)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 22) {
            ForEach(groupedByDay, id: \.day) { group in
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(dayLabel(group.day))
                            .font(.headline)
                        Text("\(group.items.count) 张")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    LazyVGrid(columns: columns, spacing: 14) {
                        ForEach(group.items) { item in
                            ScreenshotThumbnail(
                                item: item,
                                isSelecting: isSelecting,
                                isSelected: selectedURLs.contains(item.url),
                                onTap: { handleTap(item) },
                                onDelete: {
                                    pendingDeletion = PendingDeletion(
                                        items: [item],
                                        message: "确定删除这张截图吗？此操作无法撤销。"
                                    )
                                }
                            )
                        }
                    }
                }
            }
        }
    }

    private func handleTap(_ item: PullScreenshot) {
        if isSelecting {
            if selectedURLs.contains(item.url) {
                selectedURLs.remove(item.url)
            } else {
                selectedURLs.insert(item.url)
            }
        } else {
            NSWorkspace.shared.open(item.url)
        }
    }

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy年M月d日"
        return formatter
    }()

    private func dayLabel(_ day: Date) -> String {
        if calendar.isDateInToday(day) { return "今天" }
        if calendar.isDateInYesterday(day) { return "昨天" }
        return Self.dayFormatter.string(from: day)
    }
}

private struct ScreenshotThumbnail: View {
    let item: PullScreenshot
    let isSelecting: Bool
    let isSelected: Bool
    let onTap: () -> Void
    let onDelete: () -> Void

    @State private var image: NSImage?
    @State private var isHovering = false

    /// Target pixel size for the decoded thumbnail (2x the 140pt display
    /// width, so it stays crisp on Retina without decoding the full-res
    /// screenshot).
    private static let thumbnailMaxPixelSize: CGFloat = 280

    var body: some View {
        Button(action: onTap) {
            VStack(spacing: 6) {
                ZStack(alignment: .topTrailing) {
                    Group {
                        if let image {
                            Image(nsImage: image)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                        } else {
                            Rectangle().fill(.quaternary)
                        }
                    }
                    .aspectRatio(4.0 / 3.0, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(
                                isSelected ? Color.accentColor : Color(nsColor: .separatorColor),
                                lineWidth: isSelected ? 2.5 : 1
                            )
                    )

                    if isSelecting {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, isSelected ? Color.accentColor : .black.opacity(0.4))
                            .font(.title3)
                            .padding(6)
                    } else if isHovering {
                        Button(action: onDelete) {
                            Image(systemName: "trash.circle.fill")
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, .black.opacity(0.55))
                                .font(.title3)
                        }
                        .buttonStyle(.plain)
                        .padding(6)
                    }
                }
                Text(timeLabel(item.date))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
        .help(isSelecting ? "点击选中/取消选中" : "点击在预览中打开")
        .onHover { isHovering = $0 }
        .contextMenu {
            Button("在预览中打开") { NSWorkspace.shared.open(item.url) }
            Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
            Divider()
            Button("删除", role: .destructive, action: onDelete)
        }
        .task(id: item.url) {
            let url = item.url
            if let cached = ThumbnailCache.shared.image(for: url) {
                image = cached
                return
            }
            let maxPixelSize = Self.thumbnailMaxPixelSize
            let cgThumbnail = await Task.detached(priority: .utility) {
                ThumbnailCache.shared.loadThumbnail(url: url, maxPixelSize: maxPixelSize)
            }.value
            guard !Task.isCancelled, let cgThumbnail else { return }
            let loaded = NSImage(cgImage: cgThumbnail, size: NSSize(width: cgThumbnail.width, height: cgThumbnail.height))
            ThumbnailCache.shared.store(loaded, for: url)
            image = loaded
        }
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    private func timeLabel(_ date: Date) -> String {
        Self.timeFormatter.string(from: date)
    }
}

/// Decodes screenshots as downsampled thumbnails via ImageIO instead of
/// loading the full-resolution PNG (which is what makes scrolling the
/// grid janky once there are many screenshots), and caches the results
/// so re-entering the viewport after scrolling past doesn't redecode.
private final class ThumbnailCache {
    static let shared = ThumbnailCache()

    private let cache: NSCache<NSURL, NSImage> = {
        let cache = NSCache<NSURL, NSImage>()
        cache.countLimit = 500
        return cache
    }()

    func image(for url: URL) -> NSImage? {
        cache.object(forKey: url as NSURL)
    }

    func store(_ image: NSImage, for url: URL) {
        cache.setObject(image, forKey: url as NSURL)
    }

    /// `CGImage` is genuinely `Sendable`, unlike `NSImage`, so this is safe
    /// to run on a detached background task; the caller wraps the result
    /// back into an `NSImage` on the main actor.
    nonisolated func loadThumbnail(url: URL, maxPixelSize: CGFloat) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
