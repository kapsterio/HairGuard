import Foundation

/// Watches for the screen lock/unlock system notifications. There's no
/// public AppKit/Foundation API for this specific event — `"com.apple.
/// screenIsLocked"` / `"...screenIsUnlocked"` are undocumented but are the
/// long-standing, widely used mechanism apps rely on for it (posted on the
/// distributed notification center, not the regular one).
final class ScreenLockObserver: NSObject {
    var onLock: (() -> Void)?
    var onUnlock: (() -> Void)?

    private let center = DistributedNotificationCenter.default()

    func start() {
        center.addObserver(self, selector: #selector(handleLock),
                            name: Notification.Name("com.apple.screenIsLocked"), object: nil)
        center.addObserver(self, selector: #selector(handleUnlock),
                            name: Notification.Name("com.apple.screenIsUnlocked"), object: nil)
    }

    @objc private func handleLock() {
        DispatchQueue.main.async { [weak self] in self?.onLock?() }
    }

    @objc private func handleUnlock() {
        DispatchQueue.main.async { [weak self] in self?.onUnlock?() }
    }

    deinit {
        center.removeObserver(self)
    }
}
