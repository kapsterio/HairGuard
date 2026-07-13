import CoreGraphics
import SwiftUI

/// Draws detection markers (face box, threshold zones, hand skeleton) on
/// top of the live preview. Kept as a separate, lightweight vector-only
/// layer — it doesn't touch the video frame itself, so it costs almost
/// nothing to redraw at the analysis rate.
///
/// Vision reports normalized points with a bottom-left origin (y up);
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

    private static func mapRect(_ rect: CGRect, in fitted: CGRect) -> CGRect {
        // rect's top-left in Vision space is (minX, maxY) since y increases upward there.
        let topLeft = mapPoint(CGPoint(x: rect.minX, y: rect.maxY), in: fitted)
        let bottomRight = mapPoint(CGPoint(x: rect.maxX, y: rect.minY), in: fitted)
        return CGRect(x: topLeft.x, y: topLeft.y, width: bottomRight.x - topLeft.x, height: bottomRight.y - topLeft.y)
    }

    /// Traces only the upper half of the threshold ellipse — the half at or
    /// above `center` in Vision's y-up space — plus the flat diameter edge
    /// closing it into a half-moon, matching `HeadGeometry.isAtOrAboveCenter`
    /// so the drawn shape reflects what's actually being checked.
    private static func upperHalfEllipsePath(center: CGPoint, radius: CGSize, in fitted: CGRect) -> Path {
        var path = Path()
        let segments = 48
        for i in 0...segments {
            let t = Double.pi * Double(i) / Double(segments)
            let visionPoint = CGPoint(x: center.x + cos(t) * radius.width, y: center.y + sin(t) * radius.height)
            let screenPoint = mapPoint(visionPoint, in: fitted)
            if i == 0 {
                path.move(to: screenPoint)
            } else {
                path.addLine(to: screenPoint)
            }
        }
        path.closeSubpath()
        return path
    }

    private static func drawOverlay(_ context: inout GraphicsContext, geometry: FrameGeometry, state: GuardState, in fitted: CGRect) {
        if let head = geometry.head {
            // The one shape that corresponds to something Vision actually
            // detected: the face itself.
            context.stroke(Path(mapRect(head.faceBoundingBox, in: fitted)), with: .color(.cyan), lineWidth: 2)

            // Everything below is a judgment threshold, not a detected
            // shape, so it's drawn thin/dashed to read as "zone", not "face".
            let approachPath = upperHalfEllipsePath(center: head.center, radius: head.approachRadius, in: fitted)
            context.stroke(approachPath, with: .color(.yellow), style: StrokeStyle(lineWidth: 1, dash: [6, 4]))

            let hairColor: Color = state == .pulling ? .red : .orange
            let hairPath = upperHalfEllipsePath(center: head.center, radius: head.hairRadius, in: fitted)
            context.stroke(hairPath, with: .color(hairColor), style: StrokeStyle(lineWidth: state == .pulling ? 2.5 : 1.5, dash: [6, 4]))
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
                    let color: Color = isTip ? tipColor(joint, head: geometry.head) : .green
                    addDot(&context, at: mapPoint(joint, in: fitted), radius: isTip ? 6 : 3, color: color)
                }
            }
            addDot(&context, at: mapPoint(hand.wrist, in: fitted), radius: 6, color: .blue)
        }
    }

    /// Fingertip color reflects which threshold zone that specific point is
    /// currently in, so it's visible at a glance which finger triggered an alert.
    private static func tipColor(_ point: CGPoint, head: HeadGeometry?) -> Color {
        guard let head else { return .green }
        if head.isInHairZone(point) { return .red }
        if head.isInApproachZone(point) { return .yellow }
        return .green
    }

    private static func addDot(_ context: inout GraphicsContext, at point: CGPoint, radius: CGFloat, color: Color) {
        let rect = CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)
        context.fill(Path(ellipseIn: rect), with: .color(color.opacity(0.9)))
    }
}
