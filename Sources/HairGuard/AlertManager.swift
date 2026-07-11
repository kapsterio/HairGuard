import AppKit
import UserNotifications

/// Fans a detected zone-transition out to the three feedback channels the
/// user asked for: sound, on-screen flash, and a system notification.
/// Gentle ("approaching") and strong ("pulling") alerts use the same
/// channels at different intensities.
final class AlertManager {
    static let shared = AlertManager()

    private var lastNotificationAt = Date.distantPast
    private let minNotificationGap: TimeInterval = 2.0

    func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func fireApproachAlert() {
        NSSound(named: "Pop")?.play()
        OverlayController.shared.flash(color: .systemYellow, intensity: .soft)
        notify(title: "手靠近头发了", body: "留意一下，是不是又要抓头发了？", sound: false)
    }

    func firePullAlert() {
        NSSound(named: "Sosumi")?.play()
        OverlayController.shared.flash(color: .systemRed, intensity: .strong)
        notify(title: "正在抓头发", body: "放下手，深呼吸一下～", sound: true)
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
