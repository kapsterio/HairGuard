import AppKit
import UserNotifications

/// Fans a detected hair-pulling event out to the three feedback channels:
/// sound, on-screen flash, and a system notification.
final class AlertManager {
    static let shared = AlertManager()

    private var lastNotificationAt = Date.distantPast
    private let minNotificationGap: TimeInterval = 2.0

    func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func firePullAlert() {
        NSSound(named: "Sosumi")?.play()
        OverlayController.shared.flash(color: .systemRed, intensity: .strong)
        notify(
            title: L10n.string("alert.pull.title"),
            body: L10n.string("alert.pull.body"),
            sound: true
        )
    }

    private func notify(title: String, body: String, sound: Bool) {
        let now = Date()
        guard now.timeIntervalSince(lastNotificationAt) >= minNotificationGap else { return }
        lastNotificationAt = now

        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        if sound { content.sound = .default }

        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}
