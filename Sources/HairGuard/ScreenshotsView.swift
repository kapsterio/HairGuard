import AppKit
import ImageIO
import SwiftUI

/// Browses saved pull screenshots grouped by day (newest day/item first),
/// with a live-updating list via `PullScreenshotService`'s `@Published`
/// array. Clicking a thumbnail opens the full image in the system's default
/// viewer (Preview); a "选择" mode supports multi-selecting thumbnails for
/// batch deletion, alongside a per-item delete via hover button / context menu.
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
    private let columns = [GridItem(.adaptive(minimum: 130, maximum: 160), spacing: 12)]

    private var groupedByDay: [(day: Date, items: [PullScreenshot])] {
        let groups = Dictionary(grouping: store.screenshots) { calendar.startOfDay(for: $0.date) }
        return groups.keys.sorted(by: >).map { day in
            (day: day, items: (groups[day] ?? []).sorted { $0.date > $1.date })
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            ScrollView {
                if store.screenshots.isEmpty {
                    emptyState
                } else {
                    content
                }
            }
        }
        .frame(minWidth: 520, minHeight: 380)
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

    private var toolbar: some View {
        HStack {
            if isSelecting {
                Text("已选择 \(selectedURLs.count) 张")
                    .foregroundStyle(.secondary)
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
                    pendingDeletion = PendingDeletion(items: items, message: "确定删除这 \(items.count) 张截图吗？此操作无法撤销。")
                }
                .disabled(selectedURLs.isEmpty)
                Button("完成") {
                    isSelecting = false
                    selectedURLs.removeAll()
                }
            } else {
                Spacer()
                Button("选择") { isSelecting = true }
                    .disabled(store.screenshots.isEmpty)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text("还没有截图，检测到抓头发时会自动保存一张")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 240)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 20) {
            ForEach(groupedByDay, id: \.day) { group in
                VStack(alignment: .leading, spacing: 8) {
                    Text(dayLabel(group.day)).font(.headline)
                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(group.items) { item in
                            ScreenshotThumbnail(
                                item: item,
                                isSelecting: isSelecting,
                                isSelected: selectedURLs.contains(item.url),
                                onTap: { handleTap(item) },
                                onDelete: {
                                    pendingDeletion = PendingDeletion(items: [item], message: "确定删除这张截图吗？此操作无法撤销。")
                                }
                            )
                        }
                    }
                }
            }
        }
        .padding(20)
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
            VStack(spacing: 4) {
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
                    .frame(width: 140, height: 105)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(isSelected ? Color.accentColor : Color(nsColor: .separatorColor), lineWidth: isSelected ? 3 : 1)
                    )

                    if isSelecting {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, isSelected ? Color.accentColor : .black.opacity(0.35))
                            .font(.title3)
                            .padding(4)
                    } else if isHovering {
                        Button(action: onDelete) {
                            Image(systemName: "trash.circle.fill")
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, .black.opacity(0.5))
                                .font(.title3)
                        }
                        .buttonStyle(.plain)
                        .padding(4)
                    }
                }
                Text(timeLabel(item.date))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
        .help(isSelecting ? "点击选中/取消选中" : "点击在预览中打开")
        .onHover { isHovering = $0 }
        .contextMenu {
            Button("在预览中打开") { NSWorkspace.shared.open(item.url) }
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
