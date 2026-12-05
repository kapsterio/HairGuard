import AppKit
import CoreImage
import SwiftUI

struct PullScreenshot: Identifiable {
    var id: URL { url }
    let url: URL
    let date: Date
}

/// Saves one annotated screenshot per pull episode — the raw camera frame
/// composited with the same overlay markers drawn in the live preview — as a
/// visual record alongside the JSONL event log. Triggered once when a pull
/// is first confirmed (not on every repeat alert), so a long episode doesn't
/// spam the folder.
///
/// `ObservableObject` (mirroring `EventLogger`) so the "截图" tab updates
/// live as new screenshots are saved, instead of only on next launch.
final class PullScreenshotService: ObservableObject {
    static let shared = PullScreenshotService()

    /// Screenshots older than this are pruned automatically — both at
    /// launch and periodically while the app keeps running, since this is
    /// a menu bar app that can stay open for weeks without a restart.
    private static let retentionInterval: TimeInterval = 14 * 24 * 60 * 60
    private static let pruneCheckInterval: TimeInterval = 6 * 60 * 60

    @Published private(set) var screenshots: [PullScreenshot] = []

    private let directory: URL
    private let ioQueue = DispatchQueue(label: "hairguard.screenshot.io")
    /// Created lazily so Metal/CI resources aren't allocated at launch when no
    /// screenshot has been captured yet.
    private lazy var ciContext = CIContext()
    private let filenameFormatter: DateFormatter
    private var pruneTimer: Timer?

    init() {
        directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("HairGuard", isDirectory: true)
            .appendingPathComponent("Screenshots", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        filenameFormatter = DateFormatter()
        filenameFormatter.dateFormat = "yyyy-MM-dd_HH-mm-ss-SSS"

        screenshots = Self.loadExisting(from: directory)
        pruneExpired()

        pruneTimer = Timer.scheduledTimer(withTimeInterval: Self.pruneCheckInterval, repeats: true) { [weak self] _ in
            self?.pruneExpired()
        }
    }

    private static func loadExisting(from directory: URL) -> [PullScreenshot] {
        guard let urls = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey]) else {
            return []
        }
        return urls
            .filter { $0.pathExtension.lowercased() == "png" }
            .map { url in
                let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date()
                return PullScreenshot(url: url, date: date)
            }
            .sorted { $0.date < $1.date }
    }

    /// `ImageRenderer` is main-actor isolated. Cheap enough to do inline
    /// since this only runs once per pull episode, not per frame.
    @MainActor
    func capture(pixelBuffer: CVPixelBuffer, geometry: FrameGeometry, state: GuardState) {
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        guard let cgImage = ciContext.createCGImage(ciImage, from: ciImage.extent) else { return }
        let imageSize = CGSize(width: cgImage.width, height: cgImage.height)

        let composed = ZStack {
            Image(decorative: cgImage, scale: 1)
                .resizable()
            OverlayCanvasView(
                videoDimensions: imageSize,
                geometry: geometry,
                state: state
            )
        }
        .frame(width: imageSize.width, height: imageSize.height)

        let renderer = ImageRenderer(content: composed)
        renderer.scale = 1
        guard let outputImage = renderer.cgImage else { return }

        let date = Date()
        let url = directory.appendingPathComponent("pull_\(filenameFormatter.string(from: date)).png")

        // Appended immediately (already on the main actor here) rather than
        // after the write completes, mirroring EventLogger's pattern of
        // updating the in-memory list and kicking off the file write as two
        // independent steps instead of chaining a callback across queues.
        screenshots.append(PullScreenshot(url: url, date: date))

        ioQueue.async {
            let rep = NSBitmapImageRep(cgImage: outputImage)
            guard let data = rep.representation(using: .png, properties: [:]) else { return }
            try? data.write(to: url)
        }
    }

    /// Removes from the in-memory (published) list immediately so the UI
    /// updates without waiting on disk I/O; the actual file removal happens
    /// on `ioQueue`, same split as `capture`'s write.
    func delete(_ items: [PullScreenshot]) {
        let urls = Set(items.map(\.url))
        guard !urls.isEmpty else { return }
        screenshots.removeAll { urls.contains($0.url) }
        ioQueue.async {
            for url in urls { try? FileManager.default.removeItem(at: url) }
        }
    }

    /// Deletes screenshots older than `retentionInterval`, reusing the same
    /// remove-from-list + async file-removal split as `delete(_:)`.
    private func pruneExpired() {
        let cutoff = Date().addingTimeInterval(-Self.retentionInterval)
        let expired = screenshots.filter { $0.date < cutoff }
        guard !expired.isEmpty else { return }
        delete(expired)
    }
}
