import AppKit
import SwiftUI

/// Configures the host `NSWindow` for native macOS window behavior, enforces
/// exact camera-aspect-ratio resizing (accounting for the fixed bottom bar so
/// there are never black letterbox/pillarbox bars), and hooks AppKit lifecycle
/// notifications that SwiftUI's `onAppear`/`onDisappear` do not reliably
/// deliver for top-level `Window` scenes.
struct WindowCloseObserver: NSViewRepresentable {
    let aspectRatio: CGFloat
    let bottomBarHeight: CGFloat
    var minContentWidth: CGFloat = 480
    var onOpen: (() -> Void)? = nil
    var onMiniaturize: (() -> Void)? = nil
    var onDeminiaturize: (() -> Void)? = nil
    let onClose: () -> Void

    final class Coordinator {
        var observers: [NSObjectProtocol] = []
        weak var observedWindow: NSWindow?
        var delegateProxy: WindowAspectRatioDelegate?
        var lastAppliedAspectRatio: CGFloat?

        func clearObservers() {
            for observer in observers {
                NotificationCenter.default.removeObserver(observer)
            }
            observers.removeAll()
            if let window = observedWindow,
               let proxy = delegateProxy,
               window.delegate === proxy {
                window.delegate = proxy.originalDelegate
            }
            delegateProxy = nil
            observedWindow = nil
            lastAppliedAspectRatio = nil
        }

        deinit {
            clearObservers()
        }
    }

    /// Forwarding `NSWindowDelegate` proxy that locks resizing to exact camera
    /// aspect ratio (`cameraHeight = contentWidth / aspectRatio`) while
    /// preserving SwiftUI's original window delegate behavior.
    final class WindowAspectRatioDelegate: NSObject, NSWindowDelegate {
        private enum ResizeAxis {
            case horizontal
            case vertical
            case corner
        }

        weak var originalDelegate: NSWindowDelegate?
        var aspectRatio: CGFloat
        var bottomBarHeight: CGFloat
        var minContentWidth: CGFloat
        private var activeResizeAxis: ResizeAxis?
        private var isAdjustingFrame = false

        init(
            originalDelegate: NSWindowDelegate?,
            aspectRatio: CGFloat,
            bottomBarHeight: CGFloat,
            minContentWidth: CGFloat
        ) {
            self.originalDelegate = originalDelegate
            self.aspectRatio = aspectRatio
            self.bottomBarHeight = bottomBarHeight
            self.minContentWidth = minContentWidth
            super.init()
        }

        override func responds(to aSelector: Selector!) -> Bool {
            if super.responds(to: aSelector) {
                return true
            }
            return originalDelegate?.responds(to: aSelector) ?? false
        }

        override func forwardingTarget(for aSelector: Selector!) -> Any? {
            if let originalDelegate, originalDelegate.responds(to: aSelector) {
                return originalDelegate
            }
            return super.forwardingTarget(for: aSelector)
        }

        func windowWillStartLiveResize(_ notification: Notification) {
            activeResizeAxis = nil
            originalDelegate?.windowWillStartLiveResize?(notification)
        }

        func windowDidEndLiveResize(_ notification: Notification) {
            activeResizeAxis = nil
            originalDelegate?.windowDidEndLiveResize?(notification)
        }

        func windowWillUseStandardFrame(_ window: NSWindow, defaultFrame newFrame: NSRect) -> NSRect {
            guard aspectRatio > 0 else { return newFrame }
            return fittedFrame(for: window, inside: newFrame)
        }

        func windowDidResize(_ notification: Notification) {
            originalDelegate?.windowDidResize?(notification)

            guard !isAdjustingFrame,
                  aspectRatio > 0,
                  let window = notification.object as? NSWindow,
                  !window.inLiveResize,
                  !window.styleMask.contains(.fullScreen) else {
                return
            }

            let currentContentW = window.contentLayoutRect.width
            let currentContentH = window.contentLayoutRect.height
            let expectedContentH = round(max(minContentWidth, currentContentW) / aspectRatio) + bottomBarHeight
            guard abs(currentContentH - expectedContentH) > 2 else { return }

            let targetFrame = fittedFrame(for: window, inside: window.frame)
            guard abs(targetFrame.width - window.frame.width) > 1 ||
                  abs(targetFrame.height - window.frame.height) > 1 else {
                return
            }

            isAdjustingFrame = true
            DispatchQueue.main.async { [weak self, weak window] in
                defer { self?.isAdjustingFrame = false }
                guard let window, !window.inLiveResize, !window.styleMask.contains(.fullScreen) else { return }
                window.setFrame(targetFrame, display: true, animate: false)
            }
        }

        /// Computes the largest frame with exact camera aspect ratio (+ fixed
        /// bottom bar + window chrome) that fits centered inside `bounds`.
        private func fittedFrame(for window: NSWindow, inside bounds: NSRect) -> NSRect {
            let chromeWidth = window.frame.width - window.contentLayoutRect.width
            let chromeHeight = window.frame.height - window.contentLayoutRect.height

            let maxContentW = max(minContentWidth, bounds.width - chromeWidth)
            let minCamH = round(minContentWidth / aspectRatio)
            let maxCamH = max(minCamH, bounds.height - chromeHeight - bottomBarHeight)

            let fittedCamW: CGFloat
            let fittedCamH: CGFloat
            if maxContentW / maxCamH > aspectRatio {
                fittedCamH = floor(maxCamH)
                fittedCamW = max(minContentWidth, round(fittedCamH * aspectRatio))
            } else {
                fittedCamW = max(minContentWidth, floor(maxContentW))
                fittedCamH = round(fittedCamW / aspectRatio)
            }

            let targetW = fittedCamW + chromeWidth
            let targetH = fittedCamH + bottomBarHeight + chromeHeight
            let originX = round(bounds.minX + (bounds.width - targetW) / 2)
            let originY = round(bounds.minY + (bounds.height - targetH) / 2)
            return NSRect(x: originX, y: originY, width: targetW, height: targetH)
        }

        func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
            guard aspectRatio > 0 else { return frameSize }

            let chromeWidth = sender.frame.width - sender.contentLayoutRect.width
            let chromeHeight = sender.frame.height - sender.contentLayoutRect.height

            let proposedContentW = frameSize.width - chromeWidth
            let proposedContentH = frameSize.height - chromeHeight

            let currentContentW = sender.contentLayoutRect.width
            let currentContentH = sender.contentLayoutRect.height

            let dw = abs(proposedContentW - currentContentW)
            let dh = abs(proposedContentH - currentContentH)

            if activeResizeAxis == nil, dw >= 1 || dh >= 1 {
                if dh < 0.5 {
                    activeResizeAxis = .horizontal
                } else if dw < 0.5 {
                    activeResizeAxis = .vertical
                } else {
                    activeResizeAxis = .corner
                }
            }

            let minCamH = round(minContentWidth / aspectRatio)
            let newContentW: CGFloat
            let newContentH: CGFloat

            switch activeResizeAxis ?? .corner {
            case .horizontal:
                newContentW = max(minContentWidth, round(proposedContentW))
                newContentH = round(newContentW / aspectRatio) + bottomBarHeight

            case .vertical:
                let camH = max(minCamH, round(proposedContentH - bottomBarHeight))
                newContentW = max(minContentWidth, round(camH * aspectRatio))
                newContentH = round(newContentW / aspectRatio) + bottomBarHeight

            case .corner:
                // Project (proposedCamW, proposedCamH) orthogonally onto the
                // aspect-ratio ray (a, 1) so diagonal dragging at any angle
                // (including 45°) is smooth and monotonic with zero jitter.
                let a = aspectRatio
                let proposedCamW = proposedContentW
                let proposedCamH = proposedContentH - bottomBarHeight
                let projectedCamH = (proposedCamW * a + proposedCamH) / (a * a + 1)
                let camH = max(minCamH, round(projectedCamH))
                newContentW = max(minContentWidth, round(camH * a))
                newContentH = round(newContentW / a) + bottomBarHeight
            }

            return NSSize(
                width: newContentW + chromeWidth,
                height: newContentH + chromeHeight
            )
        }
    }

    final class WindowTrackingView: NSView {
        var onWindowAttached: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window {
                onWindowAttached?(window)
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> WindowTrackingView {
        let view = WindowTrackingView(frame: .zero)
        let coordinator = context.coordinator
        view.onWindowAttached = { window in
            attach(to: window, coordinator: coordinator)
        }
        return view
    }

    func updateNSView(_ nsView: WindowTrackingView, context: Context) {
        let coordinator = context.coordinator
        nsView.onWindowAttached = { window in
            attach(to: window, coordinator: coordinator)
        }
        if let window = nsView.window {
            if coordinator.observedWindow !== window {
                attach(to: window, coordinator: coordinator)
            } else {
                updateAspectRatio(on: window, coordinator: coordinator)
            }
        }
    }

    static func dismantleNSView(_ nsView: WindowTrackingView, coordinator: Coordinator) {
        coordinator.clearObservers()
    }

    private func attach(to window: NSWindow, coordinator: Coordinator) {
        configureWindow(window)

        if coordinator.observedWindow === window {
            updateAspectRatio(on: window, coordinator: coordinator)
            return
        }

        coordinator.clearObservers()
        coordinator.observedWindow = window

        let existingDelegate = (window.delegate is WindowAspectRatioDelegate)
            ? (window.delegate as? WindowAspectRatioDelegate)?.originalDelegate
            : window.delegate
        let proxy = WindowAspectRatioDelegate(
            originalDelegate: existingDelegate,
            aspectRatio: aspectRatio,
            bottomBarHeight: bottomBarHeight,
            minContentWidth: minContentWidth
        )
        coordinator.delegateProxy = proxy
        window.delegate = proxy

        updateAspectRatio(on: window, coordinator: coordinator, forceSnap: true)
        DispatchQueue.main.async { [weak window] in
            guard let window else { return }
            self.updateAspectRatio(on: window, coordinator: coordinator, forceSnap: true)
        }

        let nc = NotificationCenter.default

        coordinator.observers.append(
            nc.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak window] _ in
                onClose()
                DispatchQueue.main.async {
                    let hasOtherVisibleMainWindow = NSApp.windows.contains {
                        $0 !== window && $0.isVisible && $0.canBecomeMain
                    }
                    if !hasOtherVisibleMainWindow {
                        NSApp.setActivationPolicy(.accessory)
                    }
                }
            }
        )

        coordinator.observers.append(
            nc.addObserver(forName: NSWindow.didBecomeMainNotification, object: window, queue: .main) { [weak window] _ in
                if let window {
                    configureWindow(window)
                    updateAspectRatio(on: window, coordinator: coordinator)
                }
                if NSApp.activationPolicy() != .regular {
                    NSApp.setActivationPolicy(.regular)
                }
                onOpen?()
            }
        )

        coordinator.observers.append(
            nc.addObserver(forName: NSWindow.didMiniaturizeNotification, object: window, queue: .main) { _ in
                onMiniaturize?()
            }
        )

        coordinator.observers.append(
            nc.addObserver(forName: NSWindow.didDeminiaturizeNotification, object: window, queue: .main) { _ in
                onDeminiaturize?()
            }
        )
    }

    private func updateAspectRatio(
        on window: NSWindow,
        coordinator: Coordinator,
        forceSnap: Bool = false
    ) {
        guard aspectRatio > 0 else { return }

        coordinator.delegateProxy?.aspectRatio = aspectRatio
        coordinator.delegateProxy?.bottomBarHeight = bottomBarHeight
        coordinator.delegateProxy?.minContentWidth = minContentWidth

        let minContentH = round(minContentWidth / aspectRatio) + bottomBarHeight
        window.contentMinSize = NSSize(width: minContentWidth, height: minContentH)

        let aspectChanged: Bool
        if let last = coordinator.lastAppliedAspectRatio {
            aspectChanged = abs(last - aspectRatio) > 0.001
        } else {
            aspectChanged = true
        }

        let currentContentW = window.contentLayoutRect.width
        let currentContentH = window.contentLayoutRect.height
        let expectedContentH = round(max(minContentWidth, currentContentW) / aspectRatio) + bottomBarHeight
        let frameOutOfRatio = abs(currentContentH - expectedContentH) > 2

        if forceSnap || aspectChanged || frameOutOfRatio {
            coordinator.lastAppliedAspectRatio = aspectRatio
            snapWindowFrame(window, to: aspectRatio)
        }
    }

    private func snapWindowFrame(_ window: NSWindow, to aspectRatio: CGFloat) {
        let chromeWidth = window.frame.width - window.contentLayoutRect.width
        let chromeHeight = window.frame.height - window.contentLayoutRect.height

        var targetContentW = max(minContentWidth, window.contentLayoutRect.width)
        var targetContentH = round(targetContentW / aspectRatio) + bottomBarHeight

        if let visibleFrame = (window.screen ?? NSScreen.main)?.visibleFrame {
            let maxContentW = visibleFrame.width * 0.9 - chromeWidth
            let maxContentH = visibleFrame.height * 0.9 - chromeHeight

            if targetContentW > maxContentW {
                targetContentW = max(minContentWidth, floor(maxContentW))
                targetContentH = round(targetContentW / aspectRatio) + bottomBarHeight
            }
            if targetContentH > maxContentH {
                let maxCameraH = max(120, maxContentH - bottomBarHeight)
                targetContentW = max(minContentWidth, round(maxCameraH * aspectRatio))
                targetContentH = round(targetContentW / aspectRatio) + bottomBarHeight
            }
        }

        let newFrameW = targetContentW + chromeWidth
        let newFrameH = targetContentH + chromeHeight
        let oldFrame = window.frame

        guard abs(oldFrame.width - newFrameW) > 1 || abs(oldFrame.height - newFrameH) > 1 else {
            return
        }

        // Keep top-left corner anchored so the window doesn't jump vertically.
        var newOrigin = NSPoint(
            x: oldFrame.origin.x,
            y: oldFrame.maxY - newFrameH
        )
        if let visibleFrame = (window.screen ?? NSScreen.main)?.visibleFrame {
            newOrigin.x = min(max(newOrigin.x, visibleFrame.minX), visibleFrame.maxX - newFrameW)
            newOrigin.y = min(max(newOrigin.y, visibleFrame.minY), visibleFrame.maxY - newFrameH)
        }

        window.setFrame(
            NSRect(origin: newOrigin, size: NSSize(width: newFrameW, height: newFrameH)),
            display: true,
            animate: false
        )
    }

    private func configureWindow(_ window: NSWindow) {
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.collectionBehavior.remove(.transient)
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
    }
}
