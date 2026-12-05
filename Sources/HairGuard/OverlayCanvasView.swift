import CoreGraphics
import SwiftUI

/// Draws detection markers (segmented hair mask + hand skeleton) on top of
/// the live preview. Kept as a separate layer that doesn't touch the live
/// preview layer itself.
///
/// Vision reports normalized hand points with a bottom-left origin (y up);
/// `videoDimensions` plus this view's own bounds are enough to compute the
/// same aspect-fit rect `.resizeAspect` uses, so markers line up with the
/// preview layer without needing anything from AVFoundation's preview-layer
/// coordinate-conversion APIs.
struct OverlayCanvasView: View {
    let videoDimensions: CGSize?
    let geometry: FrameGeometry?
    let state: GuardState

    var body: some View {
        Canvas { context, size in
            guard let geometry, let videoDimensions else { return }
            let bounds = CGRect(origin: .zero, size: size)
            let fitted = Self.aspectFitRect(imageSize: videoDimensions, in: bounds)
            Self.drawOverlay(&context, geometry: geometry, state: state, in: fitted)
        }
        .allowsHitTesting(false)
    }

    private static func aspectFitRect(imageSize: CGSize, in bounds: CGRect) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0, bounds.width > 0, bounds.height > 0 else { return bounds }
        let imageAspect = imageSize.width / imageSize.height
        let boundsAspect = bounds.width / bounds.height
        if imageAspect > boundsAspect {
            let height = bounds.width / imageAspect
            return CGRect(x: bounds.minX, y: bounds.minY + (bounds.height - height) / 2, width: bounds.width, height: height)
        } else {
            let width = bounds.height * imageAspect
            return CGRect(x: bounds.minX + (bounds.width - width) / 2, y: bounds.minY, width: width, height: bounds.height)
        }
    }

    private static func mapPoint(_ point: CGPoint, in fitted: CGRect) -> CGPoint {
        CGPoint(x: fitted.minX + point.x * fitted.width, y: fitted.minY + (1 - point.y) * fitted.height)
    }

    private static func drawOverlay(_ context: inout GraphicsContext, geometry: FrameGeometry, state: GuardState, in fitted: CGRect) {
        if let hairMask = geometry.hairMask,
           let maskCG = hairMask.makeOverlayImage(isPulling: state == .pulling) {
            context.draw(Image(decorative: maskCG, scale: 1), in: fitted)
        }

        for hand in geometry.hands {
            for chain in hand.fingerChains {
                guard !chain.isEmpty else { continue }
                let points = ([hand.wrist] + chain).map { mapPoint($0, in: fitted) }
                var path = Path()
                path.move(to: points[0])
                for p in points.dropFirst() { path.addLine(to: p) }
                context.stroke(path, with: .color(.green.opacity(0.85)), lineWidth: 2)

                for (index, joint) in chain.enumerated() {
                    let isTip = index == chain.count - 1
                    let color: Color = isTip ? tipColor(joint, hairMask: geometry.hairMask) : .green
                    addDot(&context, at: mapPoint(joint, in: fitted), radius: isTip ? 6 : 3, color: color)
                }
            }
            addDot(&context, at: mapPoint(hand.wrist, in: fitted), radius: 6, color: .blue)
        }
    }

    /// Fingertip color reflects whether that finger is currently touching the
    /// segmented hair region, so it's visible at a glance which finger
    /// triggered an alert.
    private static func tipColor(_ point: CGPoint, hairMask: HairMask?) -> Color {
        guard let hairMask else { return .green }
        return hairMask.isInHairZone(point) ? .red : .green
    }

    private static func addDot(_ context: inout GraphicsContext, at point: CGPoint, radius: CGFloat, color: Color) {
        let rect = CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)
        context.fill(Path(ellipseIn: rect), with: .color(color.opacity(0.9)))
    }
}
