import Foundation

enum Sensitivity: String, CaseIterable, Identifiable {
    case low, medium, high

    var id: String { rawValue }

    var shortName: String {
        switch self {
        case .low: return L10n.string("sensitivity.low.short")
        case .medium: return L10n.string("sensitivity.medium.short")
        case .high: return L10n.string("sensitivity.high.short")
        }
    }

    var displayName: String {
        switch self {
        case .low: return L10n.string("sensitivity.low.full")
        case .medium: return L10n.string("sensitivity.medium.full")
        case .high: return L10n.string("sensitivity.high.full")
        }
    }
}

enum AlertMode: String, CaseIterable, Identifiable {
    case gentle
    case geiger

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .gentle: return L10n.string("alertMode.gentle")
        case .geiger: return L10n.string("alertMode.geiger")
        }
    }
}

struct DetectionSettings: Equatable {
    var pullHoldTime: TimeInterval
    var pullAlertRepeatInterval: TimeInterval
    var zoneExitGrace: TimeInterval
    /// Probability threshold (0...255) above which a segmentation pixel counts as hair.
    var hairPixelThreshold: UInt8
    /// Neighborhood radius (in 256x256 mask pixels) sampled around each fingertip.
    var hairHitRadius: Int
    /// Minimum stride-2 hair samples in that disk to count as touching hair.
    var hairMinNeighborhoodHits: Int

    static func preset(_ level: Sensitivity) -> DetectionSettings {
        switch level {
        case .low:
            return DetectionSettings(
                pullHoldTime: 0.7,
                pullAlertRepeatInterval: 4.0,
                zoneExitGrace: 0.25,
                hairPixelThreshold: 145,
                hairHitRadius: 6,
                hairMinNeighborhoodHits: 6
            )
        case .medium:
            return DetectionSettings(
                pullHoldTime: 0.45,
                pullAlertRepeatInterval: 3.0,
                zoneExitGrace: 0.3,
                hairPixelThreshold: 115,
                hairHitRadius: 8,
                hairMinNeighborhoodHits: 4
            )
        case .high:
            return DetectionSettings(
                pullHoldTime: 0.3,
                pullAlertRepeatInterval: 2.0,
                zoneExitGrace: 0.35,
                hairPixelThreshold: 90,
                hairHitRadius: 10,
                hairMinNeighborhoodHits: 3
            )
        }
    }
}
