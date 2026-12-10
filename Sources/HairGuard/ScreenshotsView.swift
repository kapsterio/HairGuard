import AppKit
import ImageIO
import SwiftUI

/// Browses saved pull screenshots grouped by day (newest day/item first),
/// with a live-updating list via `PullScreenshotService`'s `@Published`
/// array. Clicking a thumbnail opens the full image in the system's default
/// viewer (Preview); a "选择" mode or dragging a marquee box supports
/// multi-selecting thumbnails for batch deletion, alongside per-item delete
/// via hover button / context menu.
struct ScreenshotsView: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var store = PullScreenshotService.shared
    @State private var isSelecting = false
    @State private var selectedURLs: Set<URL> = []
    @State private var pendingDeletion: PendingDeletion?
    @State private var thumbnailFrames: [URL: CGRect] = [:]
    @State private var marqueeRect: CGRect?
    @State private var dragSession: MarqueeDragSession?

    private static let gridCoordinateSpace = "screenshotsGrid"

    private struct PendingDeletion: Identifiable {
        let id = UUID()
        let items: [PullScreenshot]
        let message: String
    }

    private struct MarqueeDragSession {
        enum Mode {
            case replace
            case add
            case toggle
        }

        let wasSelecting: Bool
        let initialSelection: Set<URL>
        let mode: Mode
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
                    L10n.string("screenshots.empty.title"),
                    systemImage: "photo.on.rectangle.angled",
                    description: Text(
                        appState.autoSaveScreenshots
                            ? L10n.string("screenshots.empty.autoSaveOn")
                            : L10n.string("screenshots.empty.autoSaveOff")
                    )
                )
            } else {
                VStack(spacing: 0) {
                    actionBar
                        .padding(.horizontal, 20)
                        .padding(.vertical, 12)
                    Divider().opacity(0.5)
                    GeometryReader { viewport in
                        ScrollView {
                            content
                                .padding(20)
                                .frame(
                                    minWidth: viewport.size.width,
                                    minHeight: viewport.size.height,
                                    alignment: .topLeading
                                )
                                .contentShape(Rectangle())
                                .overlay(alignment: .topLeading) {
                                    if let rect = marqueeRect {
                                        Rectangle()
                                            .fill(Color.accentColor.opacity(0.18))
                                            .overlay(
                                                Rectangle()
                                                    .strokeBorder(Color.accentColor.opacity(0.85), lineWidth: 1)
                                            )
                                            .frame(width: rect.width, height: rect.height)
                                            .offset(x: rect.minX, y: rect.minY)
                                            .allowsHitTesting(false)
                                    }
                                }
                                .coordinateSpace(name: Self.gridCoordinateSpace)
                                .onPreferenceChange(ThumbnailFramesPreferenceKey.self) { frames in
                                    thumbnailFrames = frames
                                }
                                .highPriorityGesture(marqueeGesture)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .confirmationDialog(
            pendingDeletion?.message ?? "",
            isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }),
            titleVisibility: .visible
        ) {
            Button(L10n.string("screenshots.delete"), role: .destructive) {
                guard let items = pendingDeletion?.items else { return }
                store.delete(items)
                selectedURLs.subtract(items.map(\.url))
                if selectedURLs.isEmpty { isSelecting = false }
            }
            Button(L10n.string("screenshots.cancel"), role: .cancel) {}
        }
    }

    private var marqueeGesture: some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .named(Self.gridCoordinateSpace))
            .onChanged { value in
                let session: MarqueeDragSession
                if let existing = dragSession {
                    session = existing
                } else {
                    let modifiers = NSEvent.modifierFlags
                    let mode: MarqueeDragSession.Mode
                    if modifiers.contains(.command) {
                        mode = .toggle
                    } else if modifiers.contains(.shift) {
                        mode = .add
                    } else {
                        mode = .replace
                    }
                    let created = MarqueeDragSession(
                        wasSelecting: isSelecting,
                        initialSelection: isSelecting ? selectedURLs : [],
                        mode: mode
                    )
                    dragSession = created
                    session = created
                    if !isSelecting {
                        isSelecting = true
                    }
                }

                let rect = CGRect(
                    x: min(value.startLocation.x, value.location.x),
                    y: min(value.startLocation.y, value.location.y),
                    width: abs(value.location.x - value.startLocation.x),
                    height: abs(value.location.y - value.startLocation.y)
                )
                marqueeRect = rect

                let hitURLs = Set(
                    thumbnailFrames.compactMap { url, frame in
                        frame.intersects(rect) ? url : nil
                    }
                )
                let updated: Set<URL>
                switch session.mode {
                case .replace:
                    updated = hitURLs
                case .add:
                    updated = session.initialSelection.union(hitURLs)
                case .toggle:
                    updated = session.initialSelection.symmetricDifference(hitURLs)
                }
                if updated != selectedURLs {
                    selectedURLs = updated
                }
            }
            .onEnded { _ in
                if let session = dragSession, !session.wasSelecting, selectedURLs.isEmpty {
                    isSelecting = false
                }
                marqueeRect = nil
                dragSession = nil
            }
    }

    private var actionBar: some View {
        HStack(spacing: 10) {
            if isSelecting {
                Text(L10n.format("screenshots.selectedCount", selectedURLs.count))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer()
                Button(
                    selectedURLs.count == store.screenshots.count
                        ? L10n.string("screenshots.deselectAll")
                        : L10n.string("screenshots.selectAll")
                ) {
                    if selectedURLs.count == store.screenshots.count {
                        selectedURLs.removeAll()
                    } else {
                        selectedURLs = Set(store.screenshots.map(\.url))
                    }
                }
                Button(L10n.string("screenshots.deleteSelected"), role: .destructive) {
                    let items = store.screenshots.filter { selectedURLs.contains($0.url) }
                    guard !items.isEmpty else { return }
                    pendingDeletion = PendingDeletion(
                        items: items,
                        message: L10n.format("screenshots.confirmDeleteMultiple", items.count)
                    )
                }
                .disabled(selectedURLs.isEmpty)
                Button(L10n.string("screenshots.done")) {
                    isSelecting = false
                    selectedURLs.removeAll()
                }
            } else {
                Spacer()
                Button(L10n.string("screenshots.select")) {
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
                        Text(L10n.format("screenshots.groupCount", group.items.count))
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
                                        message: L10n.string("screenshots.confirmDeleteSingle")
                                    )
                                }
                            )
                            .background(
                                GeometryReader { proxy in
                                    Color.clear.preference(
                                        key: ThumbnailFramesPreferenceKey.self,
                                        value: [item.url: proxy.frame(in: .named(Self.gridCoordinateSpace))]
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
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter
    }()

    private func dayLabel(_ day: Date) -> String {
        if calendar.isDateInToday(day) { return L10n.string("screenshots.today") }
        if calendar.isDateInYesterday(day) { return L10n.string("screenshots.yesterday") }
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
        .help(isSelecting ? L10n.string("screenshots.helpSelect") : L10n.string("screenshots.helpOpen"))
        .onHover { isHovering = $0 }
        .contextMenu {
            Button(L10n.string("screenshots.openInPreview")) { NSWorkspace.shared.open(item.url) }
            Button(L10n.string("screenshots.revealInFinder")) { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
            Divider()
            Button(L10n.string("screenshots.delete"), role: .destructive, action: onDelete)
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

private struct ThumbnailFramesPreferenceKey: PreferenceKey {
    static var defaultValue: [URL: CGRect] = [:]

    static func reduce(value: inout [URL: CGRect], nextValue: () -> [URL: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}
