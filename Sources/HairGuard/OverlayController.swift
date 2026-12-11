import AppKit
import QuartzCore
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
        let timer = Timer(timeInterval: 1.0 / 20.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for view in self.views {
                view.advanceFrame()
            }
            CATransaction.commit()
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

/// Shared pre-rendered textures for the Geiger radiation overlay.
/// Packs all animation frames into static sRGB BGRA texture atlases once on
/// first use so `CALayer.contents` is assigned once and never swapped per frame
/// (per-frame animation only updates GPU UV `contentsRect`, avoiding repeated
/// CoreAnimation image copies and CPU color-space conversions).
private final class RadiationTextureBank {
    static let shared = RadiationTextureBank()

    static let tileSize: CGFloat = 384
    static let atlasCols: Int = 3
    static let atlasRows: Int = 2
    static let frameCount: Int = atlasCols * atlasRows

    private static let tilePixels: Int = 384
    private static let vignettePixels: Int = 256

    let vignetteImage: CGImage?
    let baseAtlas: CGImage?
    let denseAtlas: CGImage?

    static func contentsRect(forFrame index: Int) -> CGRect {
        let clamped = ((index % frameCount) + frameCount) % frameCount
        let col = clamped % atlasCols
        let row = clamped / atlasCols
        let w = 1.0 / CGFloat(atlasCols)
        let h = 1.0 / CGFloat(atlasRows)
        return CGRect(x: CGFloat(col) * w, y: CGFloat(row) * h, width: w, height: h)
    }

    private init() {
        var rng: UInt64 = 0x52414449_4154494F // "RADIATIO"
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

        vignetteImage = Self.makeVignetteImage(size: Self.vignettePixels, colorSpace: colorSpace)
        baseAtlas = Self.makeGrainAtlas(
            tileSize: Self.tilePixels,
            cols: Self.atlasCols,
            rows: Self.atlasRows,
            particleCount: 165,
            hotChance: 0.12,
            brightChance: 0.42,
            streakChance: 0.04,
            colorSpace: colorSpace,
            rng: &rng
        )
        denseAtlas = Self.makeGrainAtlas(
            tileSize: Self.tilePixels,
            cols: Self.atlasCols,
            rows: Self.atlasRows,
            particleCount: 410,
            hotChance: 0.24,
            brightChance: 0.46,
            streakChance: 0.09,
            colorSpace: colorSpace,
            rng: &rng
        )
    }

    /// Creates a native BGRA8888 premultiplied bitmap context matching
    /// CoreAnimation's preferred GPU texture format on macOS.
    private static func makeBitmapContext(width: Int, height: Int, colorSpace: CGColorSpace) -> CGContext? {
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        return CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        )
    }

    private static func makeVignetteImage(size: Int, colorSpace: CGColorSpace) -> CGImage? {
        guard let ctx = makeBitmapContext(width: size, height: size, colorSpace: colorSpace) else {
            return nil
        }

        let colors = [
            CGColor(colorSpace: colorSpace, components: [0.10, 0.85, 0.22, 0.05])!,
            CGColor(colorSpace: colorSpace, components: [0.06, 0.72, 0.16, 0.30])!,
        ] as CFArray
        if let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0.25, 1.0]) {
            let center = CGPoint(x: CGFloat(size) * 0.5, y: CGFloat(size) * 0.5)
            let radius = hypot(CGFloat(size), CGFloat(size)) * 0.55
            ctx.drawRadialGradient(
                gradient,
                startCenter: center,
                startRadius: 0,
                endCenter: center,
                endRadius: radius,
                options: [.drawsAfterEndLocation]
            )
        }
        return ctx.makeImage()
    }

    private static func makeGrainAtlas(
        tileSize: Int,
        cols: Int,
        rows: Int,
        particleCount: Int,
        hotChance: Double,
        brightChance: Double,
        streakChance: Double,
        colorSpace: CGColorSpace,
        rng: inout UInt64
    ) -> CGImage? {
        guard let ctx = makeBitmapContext(
            width: tileSize * cols,
            height: tileSize * rows,
            colorSpace: colorSpace
        ) else {
            return nil
        }

        let dimColor = CGColor(colorSpace: colorSpace, components: [0.12, 0.78, 0.22, 0.62])!
        let brightColor = CGColor(colorSpace: colorSpace, components: [0.28, 1.0, 0.34, 0.88])!
        let hotColor = CGColor(colorSpace: colorSpace, components: [0.78, 1.0, 0.74, 0.96])!

        let dim = CGFloat(tileSize)
        var dimRects: [CGRect] = []
        var brightRects: [CGRect] = []
        var hotRects: [CGRect] = []
        dimRects.reserveCapacity(particleCount / 2)
        brightRects.reserveCapacity(particleCount / 2)
        hotRects.reserveCapacity(particleCount / 4)

        let brightThreshold = hotChance + brightChance
        for row in 0..<rows {
            for col in 0..<cols {
                dimRects.removeAll(keepingCapacity: true)
                brightRects.removeAll(keepingCapacity: true)
                hotRects.removeAll(keepingCapacity: true)

                for _ in 0..<particleCount {
                    let x = CGFloat(nextUnit(&rng)) * dim
                    let y = CGFloat(nextUnit(&rng)) * dim
                    let kind = nextUnit(&rng)
                    let sizeRoll = nextUnit(&rng)

                    let w: CGFloat
                    let h: CGFloat
                    if sizeRoll < streakChance {
                        w = CGFloat(4.0 + 5.0 * nextUnit(&rng))
                        h = CGFloat(1.5 + 1.5 * nextUnit(&rng))
                    } else if sizeRoll < 0.72 {
                        let s = CGFloat(1.5 + 1.5 * nextUnit(&rng))
                        w = s
                        h = s
                    } else {
                        let s = CGFloat(2.5 + 2.5 * nextUnit(&rng))
                        w = s
                        h = s
                    }

                    let rect = CGRect(x: x, y: y, width: w, height: h)
                    if kind < hotChance {
                        hotRects.append(rect)
                    } else if kind < brightThreshold {
                        brightRects.append(rect)
                    } else {
                        dimRects.append(rect)
                    }
                }

                let originX = CGFloat(col * tileSize)
                let originY = CGFloat(row * tileSize)
                ctx.saveGState()
                ctx.clip(to: CGRect(x: originX, y: originY, width: dim, height: dim))
                ctx.translateBy(x: originX, y: originY)

                if !dimRects.isEmpty {
                    ctx.setFillColor(dimColor)
                    ctx.fill(dimRects)
                }
                if !brightRects.isEmpty {
                    ctx.setFillColor(brightColor)
                    ctx.fill(brightRects)
                }
                if !hotRects.isEmpty {
                    ctx.setFillColor(hotColor)
                    ctx.fill(hotRects)
                }
                ctx.restoreGState()
            }
        }
        return ctx.makeImage()
    }

    @inline(__always)
    private static func nextUnit(_ state: inout UInt64) -> Double {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        let bits = (z ^ (z >> 31)) >> 11
        return Double(bits) / Double(1 << 53)
    }
}

/// GPU-composited full-screen radiation overlay.
/// Uses a static radial vignette `CALayer` plus two `CAReplicatorLayer` grain
/// sheets backed by pre-rendered 384×384 texture atlases. `contents` is set
/// once on setup; per-frame updates only adjust `contentsRect`, offset, and
/// flip transforms inside a disabled-action `CATransaction`, eliminating both
/// CoreGraphics redraws and per-frame CoreAnimation image uploads/conversions.
private final class RadiationOverlayView: NSView {
    var intensity: Double = 0.0 {
        didSet {
            if intensity != oldValue {
                applyIntensity()
            }
        }
    }

    private let vignetteLayer = CALayer()
    private let baseVerticalReplicator = CAReplicatorLayer()
    private let baseHorizontalReplicator = CAReplicatorLayer()
    private let baseTileLayer = CALayer()

    private let denseVerticalReplicator = CAReplicatorLayer()
    private let denseHorizontalReplicator = CAReplicatorLayer()
    private let denseTileLayer = CALayer()

    private var rngState: UInt64 = 0x52414449_4154494F
    private var baseFrameIndex: Int = 0
    private var denseFrameIndex: Int = 0

    override var isOpaque: Bool { false }
    override var wantsUpdateLayer: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setupLayers()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupLayers() {
        guard let rootLayer = layer else { return }
        rootLayer.masksToBounds = true
        rootLayer.backgroundColor = nil

        let bank = RadiationTextureBank.shared
        let tile = RadiationTextureBank.tileSize

        // 1. Static radial green vignette (scaled by GPU, opacity driven by intensity)
        vignetteLayer.contents = bank.vignetteImage
        vignetteLayer.contentsGravity = .resize
        vignetteLayer.opacity = 0
        rootLayer.addSublayer(vignetteLayer)

        // 2. Base grain tiled layer (visible from low intensity upward)
        configureTiledReplicator(
            vertical: baseVerticalReplicator,
            horizontal: baseHorizontalReplicator,
            tileLayer: baseTileLayer,
            tileSize: tile,
            initialContents: bank.baseAtlas
        )
        rootLayer.addSublayer(baseVerticalReplicator)

        // 3. Dense grain tiled layer (fades in as pull duration intensifies)
        configureTiledReplicator(
            vertical: denseVerticalReplicator,
            horizontal: denseHorizontalReplicator,
            tileLayer: denseTileLayer,
            tileSize: tile,
            initialContents: bank.denseAtlas
        )
        rootLayer.addSublayer(denseVerticalReplicator)

        updateLayerGeometry()
        applyIntensity()
    }

    private func configureTiledReplicator(
        vertical: CAReplicatorLayer,
        horizontal: CAReplicatorLayer,
        tileLayer: CALayer,
        tileSize: CGFloat,
        initialContents: CGImage?
    ) {
        vertical.anchorPoint = .zero
        vertical.position = .zero
        vertical.instanceTransform = CATransform3DMakeTranslation(0, tileSize, 0)
        vertical.opacity = 0

        horizontal.anchorPoint = .zero
        horizontal.position = .zero
        horizontal.instanceTransform = CATransform3DMakeTranslation(tileSize, 0, 0)

        tileLayer.bounds = CGRect(x: 0, y: 0, width: tileSize, height: tileSize)
        tileLayer.position = CGPoint(x: tileSize * 0.5, y: tileSize * 0.5)
        tileLayer.contents = initialContents
        tileLayer.contentsRect = RadiationTextureBank.contentsRect(forFrame: 0)
        tileLayer.magnificationFilter = .nearest
        tileLayer.minificationFilter = .nearest

        horizontal.addSublayer(tileLayer)
        vertical.addSublayer(horizontal)
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        updateLayerGeometry()
        CATransaction.commit()
    }

    private func updateLayerGeometry() {
        let width = bounds.width
        let height = bounds.height
        guard width > 0, height > 0 else { return }

        vignetteLayer.frame = bounds

        let tile = RadiationTextureBank.tileSize
        // +1 extra column and row so random [-tile, 0] shift always covers full screen.
        let cols = max(2, Int(ceil(width / tile)) + 1)
        let rows = max(2, Int(ceil(height / tile)) + 1)

        baseHorizontalReplicator.instanceCount = cols
        baseVerticalReplicator.instanceCount = rows
        denseHorizontalReplicator.instanceCount = cols
        denseVerticalReplicator.instanceCount = rows
    }

    private func applyIntensity() {
        let t = max(0.0, min(1.0, intensity))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        vignetteLayer.opacity = Float(0.22 + 0.78 * pow(t, 1.15))
        baseVerticalReplicator.opacity = Float(0.45 + 0.55 * t)
        let denseT = max(0.0, (t - 0.12) / 0.88)
        denseVerticalReplicator.opacity = Float(pow(denseT, 1.25))
        CATransaction.commit()
    }

    func advanceFrame() {
        let bank = RadiationTextureBank.shared
        let tile = RadiationTextureBank.tileSize

        if bank.baseAtlas != nil {
            baseFrameIndex = (baseFrameIndex + 1 + Int(nextBits() & 1)) % RadiationTextureBank.frameCount
            baseTileLayer.contentsRect = RadiationTextureBank.contentsRect(forFrame: baseFrameIndex)
            let flipX: CGFloat = (nextBits() & 1) == 0 ? 1.0 : -1.0
            let flipY: CGFloat = (nextBits() & 1) == 0 ? 1.0 : -1.0
            baseTileLayer.transform = CATransform3DMakeScale(flipX, flipY, 1.0)
            baseVerticalReplicator.position = CGPoint(
                x: -CGFloat(nextUnit()) * tile,
                y: -CGFloat(nextUnit()) * tile
            )
        }

        if denseVerticalReplicator.opacity > 0.01, bank.denseAtlas != nil {
            denseFrameIndex = (denseFrameIndex + 1 + Int(nextBits() & 1)) % RadiationTextureBank.frameCount
            denseTileLayer.contentsRect = RadiationTextureBank.contentsRect(forFrame: denseFrameIndex)
            let flipX: CGFloat = (nextBits() & 1) == 0 ? 1.0 : -1.0
            let flipY: CGFloat = (nextBits() & 1) == 0 ? 1.0 : -1.0
            denseTileLayer.transform = CATransform3DMakeScale(flipX, flipY, 1.0)
            denseVerticalReplicator.position = CGPoint(
                x: -CGFloat(nextUnit()) * tile,
                y: -CGFloat(nextUnit()) * tile
            )
        }
    }

    @inline(__always)
    private func nextBits() -> UInt64 {
        rngState &+= 0x9E3779B97F4A7C15
        var z = rngState
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }

    @inline(__always)
    private func nextUnit() -> Double {
        let bits = nextBits() >> 11
        return Double(bits) / Double(1 << 53)
    }
}
