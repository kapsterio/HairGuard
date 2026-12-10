import AppKit
import SwiftUI

enum FlashIntensity {
    case soft
    case strong
}

/// Manages click-through visual alert overlays:
/// - Gentle mode: brief colored border flash over the main screen.
/// - Geiger mode: full-screen green radiation snow/grain across all screens
///   whose density and glow intensify the longer a pull lasts.
final class OverlayController {
    static let shared = OverlayController()

    private var flashWindow: NSWindow?
    private var windows: [OverlayWindow] = []
    private var views: [RadiationOverlayView] = []
    private var frameTimer: Timer?
    private var isActive = false
    private var currentIntensity: Double = 0.0
    private var fadeOutGeneration: UInt64 = 0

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
        flashWindow = overlayWindow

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

    func updateRadiation(intensity: Double) {
        let clamped = max(0.0, min(1.0, intensity))
        DispatchQueue.main.async { [weak self] in
            self?.applyRadiation(intensity: clamped)
        }
    }

    func stopRadiation() {
        DispatchQueue.main.async { [weak self] in
            self?.fadeOutAndStop()
        }
    }

    private func applyRadiation(intensity: Double) {
        currentIntensity = intensity
        fadeOutGeneration &+= 1

        if !isActive || windows.count != NSScreen.screens.count {
            rebuildWindows()
            isActive = true
            for window in windows {
                window.alphaValue = 0
                window.orderFrontRegardless()
            }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.2
                for window in windows {
                    window.animator().alphaValue = 1
                }
            }
            startFrameTimer()
        } else {
            for window in windows where window.alphaValue < 1 {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.15
                    window.animator().alphaValue = 1
                }
            }
        }

        for view in views {
            view.intensity = intensity
        }
    }

    private func fadeOutAndStop() {
        guard isActive else { return }
        isActive = false
        currentIntensity = 0.0
        fadeOutGeneration &+= 1
        let gen = fadeOutGeneration
        let fadingWindows = windows

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.35
            for window in fadingWindows {
                window.animator().alphaValue = 0
            }
        } completionHandler: { [weak self] in
            DispatchQueue.main.async {
                guard let self, self.fadeOutGeneration == gen else { return }
                self.stopFrameTimer()
                for window in fadingWindows {
                    window.orderOut(nil)
                }
                self.windows.removeAll()
                self.views.removeAll()
            }
        }
    }

    private func rebuildWindows() {
        for window in windows {
            window.orderOut(nil)
        }
        windows.removeAll()
        views.removeAll()

        let screens = NSScreen.screens.isEmpty ? (NSScreen.main.map { [$0] } ?? []) : NSScreen.screens
        for screen in screens {
            let overlayWindow = OverlayWindow(contentRect: screen.frame)
            let view = RadiationOverlayView(frame: NSRect(origin: .zero, size: screen.frame.size))
            view.intensity = currentIntensity
            overlayWindow.contentView = view
            windows.append(overlayWindow)
            views.append(view)
        }
    }

    private func startFrameTimer() {
        frameTimer?.invalidate()
        let timer = Timer(timeInterval: 1.0 / 24.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            for view in self.views {
                view.advanceFrame()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        frameTimer = timer
    }

    private func stopFrameTimer() {
        frameTimer?.invalidate()
        frameTimer = nil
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

/// Fast CoreGraphics renderer for full-screen radioactive green snow/grain
/// and subtle edge vignette. Uses batched `CGContext.fill(_:)` calls so it
/// stays lightweight even at peak particle counts.
private final class RadiationOverlayView: NSView {
    var intensity: Double = 0.0
    private var rngState: UInt64 = 0x52414449_4154494F // "RADIATIO"

    override var isOpaque: Bool { false }

    func advanceFrame() {
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let width = bounds.width
        let height = bounds.height
        guard width > 0, height > 0 else { return }

        let t = max(0.0, min(1.0, intensity))
        ctx.clear(bounds)

        // 1. Subtle radioactive green wash + edge vignette that deepens with duration
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let centerAlpha = CGFloat(0.015 * t * t)
        let edgeAlpha = CGFloat(0.05 + 0.24 * pow(t, 1.15))
        let colors = [
            CGColor(colorSpace: colorSpace, components: [0.10, 0.85, 0.22, centerAlpha])!,
            CGColor(colorSpace: colorSpace, components: [0.06, 0.72, 0.16, edgeAlpha])!,
        ] as CFArray
        if let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0.25, 1.0]) {
            let center = CGPoint(x: width * 0.5, y: height * 0.5)
            let radius = hypot(width, height) * 0.55
            ctx.drawRadialGradient(
                gradient,
                startCenter: center,
                startRadius: 0,
                endCenter: center,
                endRadius: radius,
                options: [.drawsAfterEndLocation]
            )
        }

        // 2. Full-screen flickering green radiation snow particles
        // Scale particle count smoothly from ~140 (just started) to ~2400 (max intensity)
        let areaScale = Double((width * height) / (1440.0 * 900.0))
        let clampedArea = max(0.5, min(2.2, areaScale))
        let totalCount = Int((120.0 + 2150.0 * pow(t, 1.25)) * clampedArea)

        var dimRects: [CGRect] = []
        var brightRects: [CGRect] = []
        var hotRects: [CGRect] = []
        dimRects.reserveCapacity(totalCount / 2)
        brightRects.reserveCapacity(totalCount / 2)
        hotRects.reserveCapacity(totalCount / 5)

        let hotThreshold = 0.06 + 0.18 * t
        let brightThreshold = hotThreshold + 0.36 + 0.12 * t
        let streakChance = 0.02 + 0.07 * t

        for _ in 0..<totalCount {
            let x = CGFloat(nextUnit()) * width
            let y = CGFloat(nextUnit()) * height
            let kind = nextUnit()
            let sizeRoll = nextUnit()

            let w: CGFloat
            let h: CGFloat
            if sizeRoll < streakChance {
                // Occasional tiny horizontal radiation/film-burn fleck
                w = CGFloat(4.0 + 5.0 * nextUnit() * (0.5 + 0.5 * t))
                h = CGFloat(1.5 + 1.5 * nextUnit())
            } else if sizeRoll < 0.72 {
                let s = CGFloat(1.5 + 1.5 * nextUnit())
                w = s
                h = s
            } else {
                let s = CGFloat(2.5 + 2.5 * nextUnit() * (0.6 + 0.4 * t))
                w = s
                h = s
            }

            let rect = CGRect(x: x, y: y, width: w, height: h)
            if kind < hotThreshold {
                hotRects.append(rect)
            } else if kind < brightThreshold {
                brightRects.append(rect)
            } else {
                dimRects.append(rect)
            }
        }

        // Dim phosphor green background grain
        if !dimRects.isEmpty {
            ctx.setFillColor(red: 0.12, green: 0.78, blue: 0.22, alpha: CGFloat(0.28 + 0.36 * t))
            ctx.fill(dimRects)
        }
        // Bright toxic green radiation specks
        if !brightRects.isEmpty {
            ctx.setFillColor(red: 0.28, green: 1.0, blue: 0.34, alpha: CGFloat(0.45 + 0.45 * t))
            ctx.fill(brightRects)
        }
        // Hot glowing white-green radiation hits
        if !hotRects.isEmpty {
            ctx.setFillColor(red: 0.78, green: 1.0, blue: 0.74, alpha: CGFloat(0.60 + 0.38 * t))
            ctx.fill(hotRects)
        }
    }

    private func nextUnit() -> Double {
        rngState &+= 0x9E3779B97F4A7C15
        var z = rngState
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        let bits = (z ^ (z >> 31)) >> 11
        return Double(bits) / Double(1 << 53)
    }
}
