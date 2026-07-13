import Vision
import CoreGraphics

/// Horizontal radius that can differ left vs. right of center. Used so a
/// turned head can widen the zone on the far side (more temple/hairline
/// exposed) while narrowing it on the near side (turning toward the camera,
/// less hair there than a frontal face would have) instead of just scaling
/// the whole ellipse up symmetrically. Vertical radius stays symmetric.
struct AsymmetricRadius {
    let leftWidth: CGFloat
    let rightWidth: CGFloat
    let height: CGFloat

    static func * (radius: AsymmetricRadius, scale: CGFloat) -> AsymmetricRadius {
        AsymmetricRadius(leftWidth: radius.leftWidth * scale, rightWidth: radius.rightWidth * scale, height: radius.height * scale)
    }
}

/// Estimated head/hair region derived from a detected face bounding box.
/// Vision's face landmarks stop around the eyebrows, so the crown/hairline/
/// temples are approximated as ellipses extending above and around the face box.
/// `faceBoundingBox` is kept separately since it's the one piece that
/// corresponds to something Vision actually detected (for display, so it's
/// obvious to the user which shape is "your face" vs. a judgment threshold).
struct HeadGeometry {
    let faceBoundingBox: CGRect
    let center: CGPoint
    let hairRadius: AsymmetricRadius
    let approachRadius: AsymmetricRadius

    private func normalizedDistance(to point: CGPoint, radius: AsymmetricRadius) -> CGFloat {
        let width = point.x >= center.x ? radius.rightWidth : radius.leftWidth
        let dx = (point.x - center.x) / max(width, 0.001)
        let dy = (point.y - center.y) / max(radius.height, 0.001)
        return (dx * dx + dy * dy).squareRoot()
    }

    // Vision's coordinate space has y increasing upward, so "at or above
    // center" is the half containing the crown/temples, and excludes the
    // mouth/chin — this is what keeps a raised drink from reading as a
    // hand-to-hair gesture, since the zones are only ever checked above
    // the hairline center point.
    private func isAtOrAboveCenter(_ point: CGPoint) -> Bool {
        point.y >= center.y
    }

    func isInHairZone(_ point: CGPoint) -> Bool {
        isAtOrAboveCenter(point) && normalizedDistance(to: point, radius: hairRadius) <= 1.0
    }

    // Unlike the hair zone, the approach/warning zone is a full circle: it's
    // meant as an early, all-around "hand is nearing the head" cue rather
    // than a directional gesture check.
    func isInApproachZone(_ point: CGPoint) -> Bool {
        normalizedDistance(to: point, radius: approachRadius) <= 1.0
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

final class PoseAnalyzer {
    // Only `boundingBox` is ever read from the result, so the cheaper
    // rectangles-only request is used instead of face-landmarks (which
    // runs an extra landmark-regression pass we'd just discard).
    private let faceRequest = VNDetectFaceRectanglesRequest()
    private let handRequest: VNDetectHumanHandPoseRequest = {
        let request = VNDetectHumanHandPoseRequest()
        // Hair-pulling is essentially always one-handed; tracking a single
        // hand instead of two measurably cuts inference cost.
        request.maximumHandCount = 1
        return request
    }()

    func analyze(pixelBuffer: CVPixelBuffer, orientation: CGImagePropertyOrientation) -> FrameGeometry {
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: orientation, options: [:])
        do {
            try handler.perform([faceRequest, handRequest])
        } catch {
            return FrameGeometry(head: nil, hands: [])
        }

        let head = Self.extractHead(from: faceRequest.results)
        let hands = Self.extractHands(from: handRequest.results)
        return FrameGeometry(head: head, hands: hands)
    }

    private static func extractHead(from results: [VNFaceObservation]?) -> HeadGeometry? {
        guard let face = results?.first else { return nil }
        let box = face.boundingBox
        let faceWidth = box.width
        let faceHeight = box.height

        // As the head turns away from frontal (yaw), Vision's face box
        // narrows faster than the actual visible head width does: the
        // detected eyes/nose/mouth cluster more centrally while more of the
        // temple/hairline on the far side comes into view — and the near
        // side (turning toward the camera, exposing the ear) has less hair
        // to cover than a frontal face would, so it should narrow rather
        // than just inherit the same symmetric widening. `yaw` (populated by
        // VNDetectFaceRectanglesRequest's default revision, no landmarks
        // pass needed) measures that turn.
        //
        // Vision doesn't document which sign of yaw maps to which screen
        // side, so `positiveYawWidensRightSide` encodes that as a single,
        // easily-flippable guess — if the wide side ends up on the wrong
        // side of the face in testing, flip this constant.
        let positiveYawWidensRightSide = false
        let yaw = face.yaw.map { CGFloat(truncating: $0) } ?? 0
        let clampedYaw: CGFloat = min(abs(yaw), .pi / 2)
        let turnAmount: CGFloat = clampedYaw / (.pi / 2)
        let baseWidth = faceWidth * 0.75
        let farWidth = baseWidth * (1 + turnAmount * 0.6)
        let nearWidth = baseWidth * (1 - turnAmount * 0.4)
        let widensRight = (yaw >= 0) == positiveYawWidensRightSide
        let rightWidth = widensRight ? farWidth : nearWidth
        let leftWidth = widensRight ? nearWidth : farWidth

        // Face box top edge sits roughly at the eyebrows. The zone center is
        // pulled down further still, to eye level, so the flat edge of the
        // upper-half hair zone reaches down past the brows to the eyes;
        // radius.height is grown by the same amount so the crown/temple
        // reach stays the same as before.
        let hairCenter = CGPoint(x: box.midX, y: box.maxY - faceHeight * 0.15)
        let hairRadius = AsymmetricRadius(leftWidth: leftWidth, rightWidth: rightWidth, height: faceHeight * 0.95)
        // Smaller, full-circle warning ring — just enough larger than the
        // hair zone to give an early cue before the hand actually enters it.
        let approachRadius = hairRadius * 1.25

        return HeadGeometry(faceBoundingBox: box, center: hairCenter, hairRadius: hairRadius, approachRadius: approachRadius)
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
