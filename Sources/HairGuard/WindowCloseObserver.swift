import AppKit
import SwiftUI

/// SwiftUI's `onDisappear` is unreliable for top-level `Window` scenes on
/// macOS — closing the window (red button / Cmd+W) doesn't reliably tear
/// down the view hierarchy the way dismissing a sheet does, so `onDisappear`
/// can simply never fire. This hooks the actual `NSWindow.willCloseNotification`
/// instead, which always fires when the window really closes.
struct WindowCloseObserver: NSViewRepresentable {
    let onClose: () -> Void

    final class Coordinator {
        var observer: NSObjectProtocol?
        deinit {
            if let observer {
                NotificationCenter.default.removeObserver(observer)
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        let coordinator = context.coordinator
        // The view isn't attached to its window yet during makeNSView; defer
        // one runloop turn so `view.window` is populated.
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            if let existing = coordinator.observer {
                NotificationCenter.default.removeObserver(existing)
            }
            coordinator.observer = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: window, queue: .main
            ) { _ in onClose() }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        if let observer = coordinator.observer {
            NotificationCenter.default.removeObserver(observer)
            coordinator.observer = nil
        }
    }
}
