import AppKit
import SwiftUI

/// SwiftUI's `onDisappear` is unreliable for top-level `Window` scenes on
/// macOS — closing the window (red button / Cmd+W) doesn't reliably tear
/// down the view hierarchy the way dismissing a sheet does, so `onDisappear`
/// can simply never fire. This hooks the actual `NSWindow.willCloseNotification`
/// instead, which always fires when the window really closes.
struct WindowCloseObserver: NSViewRepresentable {
    let onClose: () -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        // The view isn't attached to its window yet during makeNSView; defer
        // one runloop turn so `view.window` is populated.
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: window, queue: .main
            ) { _ in onClose() }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
