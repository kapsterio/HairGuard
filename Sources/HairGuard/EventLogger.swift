import Foundation

struct GuardEvent: Codable {
    let timestamp: Date
    let type: String // "pull" (legacy logs may also contain "approach")
    let durationSec: Double
}

/// Appends detection events as JSON Lines to local Application Support
/// storage, and republishes the in-memory list so any SwiftUI view observing
/// it (StatsView) updates live instead of only on next launch. Nothing ever
/// leaves the machine.
final class EventLogger: ObservableObject {
    static let shared = EventLogger()

    @Published private(set) var events: [GuardEvent] = []

    private let fileURL: URL
    private let ioQueue = DispatchQueue(label: "hairguard.eventlogger.io")
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("HairGuard", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appendingPathComponent("events.jsonl")

        encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        if let data = try? Data(contentsOf: fileURL) {
            events = data.split(separator: UInt8(ascii: "\n")).compactMap { try? decoder.decode(GuardEvent.self, from: Data($0)) }
        }
    }

    func log(type: String, duration: TimeInterval) {
        let event = GuardEvent(timestamp: Date(), type: type, durationSec: duration)

        if Thread.isMainThread {
            events.append(event)
        } else {
            DispatchQueue.main.async { [weak self] in self?.events.append(event) }
        }

        ioQueue.async { [fileURL, encoder] in
            guard let data = try? encoder.encode(event), let line = String(data: data, encoding: .utf8) else { return }
            if !FileManager.default.fileExists(atPath: fileURL.path) {
                FileManager.default.createFile(atPath: fileURL.path, contents: nil)
            }
            guard let handle = try? FileHandle(forWritingTo: fileURL) else { return }
            defer { try? handle.close() }
            handle.seekToEndOfFile()
            handle.write((line + "\n").data(using: .utf8)!)
        }
    }
}
