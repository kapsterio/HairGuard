import Foundation

enum Sensitivity: String, CaseIterable, Identifiable {
    case low, medium, high

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .low: return "低（反应慢，误报少）"
        case .medium: return "中（推荐）"
        case .high: return "高（反应快，误报可能增多）"
        }
    }
}

struct DetectionSettings {
    var pullHoldTime: TimeInterval
    var pullAlertRepeatInterval: TimeInterval
    var zoneExitGrace: TimeInterval

    static func preset(_ level: Sensitivity) -> DetectionSettings {
        switch level {
        case .low:
            return DetectionSettings(
                pullHoldTime: 0.7,
                pullAlertRepeatInterval: 4.0,
                zoneExitGrace: 0.25
            )
        case .medium:
            return DetectionSettings(
                pullHoldTime: 0.45,
                pullAlertRepeatInterval: 3.0,
                zoneExitGrace: 0.3
            )
        case .high:
            return DetectionSettings(
                pullHoldTime: 0.3,
                pullAlertRepeatInterval: 2.0,
                zoneExitGrace: 0.35
            )
        }
    }
}
