import Vision
import CoreGraphics
import QuartzCore
import simd

/// A convex polygon in Vision's normalized image space (origin bottom-left,
/// y up), with vertices in counter-clockwise order.
struct ConvexPolygon {
    let points: [CGPoint]

    func contains(_ p: CGPoint) -> Bool {
        guard points.count >= 3 else { return false }
        for i in 0..<points.count {
            let a = points[i], b = points[(i + 1) % points.count]
            if (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x) < 0 { return false }
        }
        return true
    }
}

/// Estimated head/hair region derived from a detected face.
///
/// Vision's face detection only covers the facial features, so the hair
/// region is estimated by modelling the upper half of the head (above eye
/// level) as a 3D semi-ellipsoid sitting behind the face, rotating it by
/// the face's yaw/pitch/roll and projecting it onto the image (see
/// `HeadModel`). Keeping only the upper hemisphere covers the hairline,
/// crown, temples, and upper back of the head while naturally leaving the
/// face, chin, and lower jaw outside the hair zone.
struct HeadGeometry {
    /// The face box Vision actually detected (or, if `isEstimated`, the last
    /// one it detected) — drawn for reference so it's obvious which shape is
    /// "your face" vs. a judgment threshold.
    let faceBoundingBox: CGRect
    let hair: ConvexPolygon
    let approach: ConvexPolygon
    /// True when Vision lost the face this frame and the last known head pose
    /// is being reused (e.g. a hand covering the face, or a near-profile turn
    /// beyond what face detection handles).
    let isEstimated: Bool

    func isInHairZone(_ point: CGPoint) -> Bool {
        hair.contains(point)
    }

    func isInApproachZone(_ point: CGPoint) -> Bool {
        approach.contains(point)
    }
}

/// One detected hand, as finger joint chains (each ordered from the knuckle
/// nearest the wrist out to the fingertip) so the overlay can draw a
/// skeleton instead of loose dots. A chain can be shorter than 4 points if
/// Vision reported low confidence on some joints.
struct HandSample {
    let wrist: CGPoint
    let thumb: [CGPoint]
    let index: [CGPoint]
    let middle: [CGPoint]
    let ring: [CGPoint]
    let little: [CGPoint]

    var fingerChains: [[CGPoint]] { [thumb, index, middle, ring, little] }
    var fingertips: [CGPoint] { fingerChains.compactMap(\.last) }
}

struct FrameGeometry {
    let head: HeadGeometry?
    let hands: [HandSample]
}

/// Zone a hand can occupy relative to the estimated head/hair region.
/// Ordered so `max(a, b)` picks the more "alert-worthy" zone.
enum HandZone: Int, Comparable {
    case none = 0
    case approach = 1
    case hair = 2

    static func < (lhs: HandZone, rhs: HandZone) -> Bool { lhs.rawValue < rhs.rawValue }
}

func classifyZone(_ frame: FrameGeometry, approachEnabled: Bool = true) -> HandZone {
    guard let head = frame.head else { return .none }
    var best: HandZone = .none
    for hand in frame.hands {
        for point in hand.fingertips + [hand.wrist] {
            if head.isInHairZone(point) {
                best = max(best, .hair)
            } else if approachEnabled && head.isInApproachZone(point) {
                best = max(best, .approach)
            }
        }
    }
    return best
}

// MARK: - 3D head model

/// Upper half of the head modelled as a 3D semi-ellipsoid, in units of the
/// face box size.
///
/// Head frame: origin on the head's vertical axis at eye level; x to the
/// image right (for a frontal face), y up, z out of the face toward the
/// camera. Only the upper hemisphere (`y >= 0`) is modelled.
///
/// These are rough average-head proportions; bulky or long hair may need
/// `halfWidth`/`halfDepth` increased.
enum HeadModel {
    /// Half head breadth (ear to ear, including some hair volume).
    static let halfWidth: CGFloat = 0.66
    /// Crown height above eye level.
    static let crownHeight: CGFloat = 0.76
    /// Half head length front-to-back. Larger than `halfWidth` since heads
    /// are longer than they are wide; this is what pushes the zone out over
    /// the back of the head when it turns.
    static let halfDepth: CGFloat = 0.82
    /// Where Vision's face box center sits on the head: ~0.32 below eye level
    /// (the box top is around the brows, eyes ~0.18 below it) on the front
    /// surface.
    static let faceBoxCenter = SIMD3<Double>(0, -0.32, Double(halfDepth) * 0.85)
    static let approachScale: CGFloat = 1.25

    private static let segments = 24

    /// Point on a horizontal ring of the upper semi-ellipsoid at height `y`,
    /// angle `theta` (theta = +π/2 faces the camera, -π/2 is the back).
    private static func ringPoint(y: CGFloat, theta: CGFloat) -> SIMD3<Double> {
        let t = min(max(y, 0) / crownHeight, 1)
        let r = (1 - t * t).squareRoot()
        return SIMD3(Double(halfWidth * r * cos(theta)), Double(y), Double(halfDepth * r * sin(theta)))
    }

    // Sample points are fixed in the head frame, so they're built once; per
    // frame only a rotation + convex hull of ~200 points is needed.
    static let samples: [SIMD3<Double>] = {
        var points: [SIMD3<Double>] = []
        for step in stride(from: 0, through: 1, by: 0.125) {
            let y = step * crownHeight
            for i in 0..<segments {
                points.append(ringPoint(y: y, theta: CGFloat(i) / CGFloat(segments) * 2 * .pi))
            }
        }
        return points
    }()
}

/// Rotation for a face pose. Signs were checked against Vision's output:
/// positive yaw = face turned toward image +x, positive pitch = looking
/// down, positive roll = head tilted counter-clockwise on screen.
private func headRotation(yaw: Double, pitch: Double, roll: Double) -> simd_double3x3 {
    let rx = simd_double3x3(rows: [
        SIMD3(1, 0, 0),
        SIMD3(0, cos(pitch), -sin(pitch)),
        SIMD3(0, sin(pitch), cos(pitch)),
    ])
    let ry = simd_double3x3(rows: [
        SIMD3(cos(yaw), 0, sin(yaw)),
        SIMD3(0, 1, 0),
        SIMD3(-sin(yaw), 0, cos(yaw)),
    ])
    let rz = simd_double3x3(rows: [
        SIMD3(cos(roll), -sin(roll), 0),
        SIMD3(sin(roll), cos(roll), 0),
        SIMD3(0, 0, 1),
    ])
    return rz * ry * rx
}

/// Andrew's monotone chain; returns vertices counter-clockwise (y up).
private func convexHull(_ input: [CGPoint]) -> [CGPoint] {
    let pts = input.sorted { $0.x == $1.x ? $0.y < $1.y : $0.x < $1.x }
    guard pts.count > 2 else { return pts }
    func cross(_ o: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x)
    }
    var lower: [CGPoint] = [], upper: [CGPoint] = []
    for p in pts {
        while lower.count >= 2 && cross(lower[lower.count - 2], lower[lower.count - 1], p) <= 0 { lower.removeLast() }
        lower.append(p)
    }
    for p in pts.reversed() {
        while upper.count >= 2 && cross(upper[upper.count - 2], upper[upper.count - 1], p) <= 0 { upper.removeLast() }
        upper.append(p)
    }
    return Array(lower.dropLast() + upper.dropLast())
}

// MARK: - Analyzer

final class PoseAnalyzer {
    // Only boundingBox + yaw/pitch/roll are read from the result, all of
    // which the rectangles-only request provides (revision 3).
    private let faceRequest = VNDetectFaceRectanglesRequest()
    private let handRequest: VNDetectHumanHandPoseRequest = {
        let request = VNDetectHumanHandPoseRequest()
        // Hair-pulling is essentially always one-handed; tracking a single
        // hand instead of two measurably cuts inference cost.
        request.maximumHandCount = 1
        return request
    }()

    /// Smoothed face pose, in pixel units (y up). Only touched from the
    /// capture processing queue, like `analyze` itself.
    private struct FacePose {
        var box: CGRect
        var yaw: Double
        var pitch: Double
        var roll: Double
    }

    private var smoothedPose: FacePose?
    private var lastFaceSeenAt: CFTimeInterval = 0

    /// Per-frame blend factor for pose smoothing (~0.3s time constant at 6 fps).
    private let smoothing: Double = 0.5
    /// How long the last head pose is reused after Vision loses the face.
    private let faceHoldDuration: CFTimeInterval = 1.5
    /// Compensates for Vision's square face box shrinking when looking down
    /// (brow-to-chin height foreshortens with pitch). Starts kicking in past
    /// typical slight-downward webcam pitch (~12°, sin ≈ 0.2).
    private let pitchSizeCompensation: CGFloat = 0.55

    func analyze(pixelBuffer: CVPixelBuffer, orientation: CGImagePropertyOrientation) -> FrameGeometry {
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: orientation, options: [:])
        do {
            try handler.perform([faceRequest, handRequest])
        } catch {
            return FrameGeometry(head: nil, hands: [])
        }

        let imageSize = CGSize(width: CVPixelBufferGetWidth(pixelBuffer), height: CVPixelBufferGetHeight(pixelBuffer))
        let head = extractHead(from: faceRequest.results, imageSize: imageSize, now: CACurrentMediaTime())
        let hands = Self.extractHands(from: handRequest.results)
        return FrameGeometry(head: head, hands: hands)
    }

    func reset() {
        smoothedPose = nil
        lastFaceSeenAt = 0
    }

    private func extractHead(from results: [VNFaceObservation]?, imageSize: CGSize, now: CFTimeInterval) -> HeadGeometry? {
        let width = imageSize.width, height = imageSize.height
        guard width > 0, height > 0 else { return nil }

        // Largest face = the person at the computer, not someone behind them.
        let face = results?.max { $0.boundingBox.width * $0.boundingBox.height < $1.boundingBox.width * $1.boundingBox.height }

        if let face {
            let nb = face.boundingBox
            let observed = FacePose(
                box: CGRect(x: nb.minX * width, y: nb.minY * height, width: nb.width * width, height: nb.height * height),
                yaw: face.yaw?.doubleValue ?? 0,
                pitch: face.pitch?.doubleValue ?? 0,
                roll: face.roll?.doubleValue ?? 0
            )
            smoothedPose = blend(smoothedPose, observed)
            lastFaceSeenAt = now
        } else if now - lastFaceSeenAt > faceHoldDuration {
            smoothedPose = nil
        }

        guard let pose = smoothedPose else { return nil }
        return makeGeometry(pose: pose, imageSize: imageSize, isEstimated: face == nil)
    }

    private func blend(_ previous: FacePose?, _ observed: FacePose) -> FacePose {
        guard let previous else { return observed }
        // Snap instead of easing when the face jumped (different person,
        // re-detection after a long gap), so the zone doesn't drift across.
        let jump = hypot(observed.box.midX - previous.box.midX, observed.box.midY - previous.box.midY)
        if jump > max(previous.box.width, previous.box.height) { return observed }

        let k = smoothing
        func mix(_ a: Double, _ b: Double) -> Double { a + (b - a) * k }
        func mixf(_ a: CGFloat, _ b: CGFloat) -> CGFloat { CGFloat(mix(Double(a), Double(b))) }
        return FacePose(
            box: CGRect(
                x: mixf(previous.box.minX, observed.box.minX),
                y: mixf(previous.box.minY, observed.box.minY),
                width: mixf(previous.box.width, observed.box.width),
                height: mixf(previous.box.height, observed.box.height)
            ),
            yaw: mix(previous.yaw, observed.yaw),
            pitch: mix(previous.pitch, observed.pitch),
            roll: mix(previous.roll, observed.roll)
        )
    }

    private func makeGeometry(pose: FacePose, imageSize: CGSize, isEstimated: Bool) -> HeadGeometry {
        let box = pose.box
        let boxSize = max(box.width, box.height)
        // Looking down foreshortens brow-to-chin height, shrinking Vision's
        // square face box; scale back up geometrically rather than caching a
        // frontal size (which misfires if the user leans back while turned).
        let pitchFactor: CGFloat = 1 + pitchSizeCompensation * CGFloat(max(0, sin(pose.pitch) - 0.2))
        let scale = boxSize * pitchFactor

        let rotation = headRotation(yaw: pose.yaw, pitch: pose.pitch, roll: pose.roll)
        // The face box center is a known point on the head; back out where
        // the head's own origin must be for that point to land there. When
        // the head turns, this shifts the origin behind the face.
        let faceCenter = rotation * HeadModel.faceBoxCenter
        let originX = Double(box.midX) - faceCenter.x * Double(scale)
        let originY = Double(box.midY) - faceCenter.y * Double(scale)
        let s = Double(scale)
        let w = Double(imageSize.width), h = Double(imageSize.height)

        // Orthographic projection into normalized Vision coordinates.
        func project(_ samples: [SIMD3<Double>], scaledBy factor: Double = 1) -> ConvexPolygon {
            let points = samples.map { sample -> CGPoint in
                let r = rotation * sample
                return CGPoint(x: (originX + r.x * s * factor) / w, y: (originY + r.y * s * factor) / h)
            }
            return ConvexPolygon(points: convexHull(points))
        }

        let normalizedBox = CGRect(x: box.minX / imageSize.width, y: box.minY / imageSize.height,
                                   width: box.width / imageSize.width, height: box.height / imageSize.height)
        return HeadGeometry(
            faceBoundingBox: normalizedBox,
            hair: project(HeadModel.samples),
            approach: project(HeadModel.samples, scaledBy: Double(HeadModel.approachScale)),
            isEstimated: isEstimated
        )
    }

    private static func extractHands(from results: [VNHumanHandPoseObservation]?) -> [HandSample] {
        guard let observations = results else { return [] }
        return observations.compactMap { observation -> HandSample? in
            guard let points = try? observation.recognizedPoints(.all) else { return nil }

            func point(_ joint: VNHumanHandPoseObservation.JointName) -> CGPoint? {
                guard let recognized = points[joint], recognized.confidence > 0.3 else { return nil }
                return CGPoint(x: recognized.location.x, y: recognized.location.y)
            }

            guard let wrist = point(.wrist) else { return nil }

            let thumb = [point(.thumbCMC), point(.thumbMP), point(.thumbIP), point(.thumbTip)].compactMap { $0 }
            let index = [point(.indexMCP), point(.indexPIP), point(.indexDIP), point(.indexTip)].compactMap { $0 }
            let middle = [point(.middleMCP), point(.middlePIP), point(.middleDIP), point(.middleTip)].compactMap { $0 }
            let ring = [point(.ringMCP), point(.ringPIP), point(.ringDIP), point(.ringTip)].compactMap { $0 }
            let little = [point(.littleMCP), point(.littlePIP), point(.littleDIP), point(.littleTip)].compactMap { $0 }

            guard !(thumb.isEmpty && index.isEmpty && middle.isEmpty && ring.isEmpty && little.isEmpty) else { return nil }
            return HandSample(wrist: wrist, thumb: thumb, index: index, middle: middle, ring: ring, little: little)
        }
    }
}
