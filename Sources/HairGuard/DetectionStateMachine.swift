import Foundation

enum GuardState: Equatable {
    case idle
    case approaching
    case pulling
}

/// Consumes a per-frame hand zone classification and turns it into debounced
/// "approaching" / "pulling" states, firing alert callbacks and reporting
/// completed pull episodes for logging.
final class DetectionStateMachine {
    var settings: DetectionSettings

    private(set) var state: GuardState = .idle {
        didSet {
            if state != oldValue { onStateChange?(state) }
        }
    }

    private var approachEnteredAt: Date?
    private var approachLastSeenAt: Date?
    private var lastApproachAlertAt: Date?

    private var hairEnteredAt: Date?
    private var hairLastSeenAt: Date?
    private var lastPullAlertAt: Date?
    private var pullConfirmed = false

    var onApproachAlert: (() -> Void)?
    var onPullAlert: (() -> Void)?
    var onPullEnded: ((TimeInterval) -> Void)?
    var onStateChange: ((GuardState) -> Void)?

    init(settings: DetectionSettings) {
        self.settings = settings
    }

    func reset() {
        state = .idle
        approachEnteredAt = nil
        approachLastSeenAt = nil
        lastApproachAlertAt = nil
        hairEnteredAt = nil
        hairLastSeenAt = nil
        lastPullAlertAt = nil
        pullConfirmed = false
    }

    func update(zone: HandZone, at now: Date = Date()) {
        updateHairTracking(zone: zone, now: now)
        updateApproachTracking(zone: zone, now: now)
        evaluateState(now: now)
    }

    private func updateHairTracking(zone: HandZone, now: Date) {
        if zone == .hair {
            if hairEnteredAt == nil { hairEnteredAt = now }
            hairLastSeenAt = now
            return
        }
        guard let lastSeen = hairLastSeenAt, now.timeIntervalSince(lastSeen) > settings.zoneExitGrace else { return }
        if let start = hairEnteredAt, pullConfirmed {
            onPullEnded?(now.timeIntervalSince(start))
        }
        hairEnteredAt = nil
        hairLastSeenAt = nil
        pullConfirmed = false
    }

    private func updateApproachTracking(zone: HandZone, now: Date) {
        if zone >= .approach {
            if approachEnteredAt == nil { approachEnteredAt = now }
            approachLastSeenAt = now
            return
        }
        guard let lastSeen = approachLastSeenAt, now.timeIntervalSince(lastSeen) > settings.zoneExitGrace else { return }
        approachEnteredAt = nil
        approachLastSeenAt = nil
    }

    private func evaluateState(now: Date) {
        if let hairStart = hairEnteredAt, now.timeIntervalSince(hairStart) >= settings.pullHoldTime {
            state = .pulling
            pullConfirmed = true
            if lastPullAlertAt == nil || now.timeIntervalSince(lastPullAlertAt!) >= settings.pullAlertRepeatInterval {
                lastPullAlertAt = now
                onPullAlert?()
            }
        } else if let approachStart = approachEnteredAt, now.timeIntervalSince(approachStart) >= settings.approachHoldTime {
            state = .approaching
            if lastApproachAlertAt == nil || now.timeIntervalSince(lastApproachAlertAt!) >= settings.approachAlertCooldown {
                lastApproachAlertAt = now
                onApproachAlert?()
            }
        } else {
            state = .idle
        }
    }
}
