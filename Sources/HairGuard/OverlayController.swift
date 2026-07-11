import AppKit
import SwiftUI

enum FlashIntensity {
    case soft
    case strong
}

/// Shows a brief, click-through colored border flash over the main screen
/// as a visual nudge. Runs above normal windows but never intercepts input.
final class OverlayController {
    static let shared = OverlayController()

    private var window: NSWindow?

    func flash(color: NSColor, intensity: FlashIntensity) {
        DispatchQueue.main.async { [weak self] in
            self?.showFlash(color: color, intensity: intensity)
        }
    }

    private func showFlash(color: NSColor, intensity: FlashIntensity) {
        guard let screen = NSScreen.main else { return }

        let borderWidth: CGFloat = intensity == .strong ? 18 : 8
        let opacity: Double = intensity == .strong ? 0.85 : 0.5
        let holdDuration: TimeInterval = intensity == .strong ? 0.5 : 0.3

        let overlayWindow = OverlayWindow(contentRect: screen.frame)
        let view = NSHostingView(
            rootView: OverlayBorderView(color: Color(nsColor: color), borderWidth: borderWidth, opacity: opacity)
        )
        view.frame = screen.frame
        overlayWindow.contentView = view
        overlayWindow.alphaValue = 0
        overlayWindow.orderFrontRegardless()
        window = overlayWindow

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            overlayWindow.animator().alphaValue = 1
        } completionHandler: {
            DispatchQueue.main.asyncAfter(deadline: .now() + holdDuration) {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.35
                    overlayWindow.animator().alphaValue = 0
                } completionHandler: {
                    overlayWindow.orderOut(nil)
                }
            }
        }
    }
}

private final class OverlayWindow: NSWindow {
    convenience init(contentRect: NSRect) {
        self.init(contentRect: contentRect, styleMask: [.borderless], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        ignoresMouseEvents = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        hasShadow = false
    }
}

private struct OverlayBorderView: View {
    let color: Color
    let borderWidth: CGFloat
    let opacity: Double

    var body: some View {
        Rectangle()
            .strokeBorder(color, lineWidth: borderWidth)
            .opacity(opacity)
            .ignoresSafeArea()
    }
}
