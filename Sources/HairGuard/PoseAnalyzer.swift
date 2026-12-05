import CoreGraphics
import CoreML
import Foundation
import Vision

/// Per-frame hair probability mask (0...255) produced by the CoreML
/// segmentation model, stored in row-major top-left order matching
/// `CVPixelBuffer`.
struct HairMask {
    let width: Int
    let height: Int
    /// Tightly packed `width * height` bytes (row 0 = top of image).
    let values: [UInt8]
    /// Active sensitivity thresholds captured for this frame so both detection
    /// and overlay visualization stay in sync.
    let pixelThreshold: UInt8
    let hitRadius: Int
    let minNeighborhoodHits: Int

    private static let rgbColorSpace = CGColorSpaceCreateDeviceRGB()

    private static let idleLUT: [UInt32] = makeOverlayLUT(isPulling: false)
    private static let pullingLUT: [UInt32] = makeOverlayLUT(isPulling: true)

    private static func makeOverlayLUT(isPulling: Bool) -> [UInt32] {
        let maxAlpha: Int = isPulling ? 150 : 120
        // Premultiplied RGBA: orange (255, 130, 0) when idle, red (255, 45, 45) when pulling.
        let rScale = 255
        let gScale = isPulling ? 45 : 130
        let bScale = isPulling ? 45 : 0

        var table = [UInt32](repeating: 0, count: 256)
        for v in 0...255 {
            let a = UInt32((v * maxAlpha) / 255)
            let aInt = Int(a)
            let r = UInt32((rScale * aInt) / 255)
            let g = UInt32((gScale * aInt) / 255)
            let b = UInt32((bScale * aInt) / 255)
            // Little-endian byte layout [R, G, B, A] matching premultipliedLast.
            table[v] = r | (g << 8) | (b << 16) | (a << 24)
        }
        return table
    }

    /// Shared neighborhood check operating directly on a raw grayscale buffer,
    /// allowing background mode to test fingertips against a `CVPixelBuffer`
    /// without allocating or copying a 64 KB `HairMask`.
    static func isPointInHairZone(
        _ point: CGPoint,
        width: Int,
        height: Int,
        bytesPerRow: Int,
        baseAddress: UnsafePointer<UInt8>,
        pixelThreshold: UInt8,
        hitRadius: Int,
        minNeighborhoodHits: Int
    ) -> Bool {
        guard width > 0, height > 0 else { return false }
        let cx = Int(point.x * CGFloat(width))
        let cy = Int((1.0 - point.y) * CGFloat(height))
        let r = hitRadius
        let r2 = r * r
        let minX = max(0, cx - r)
        let maxX = min(width - 1, cx + r)
        let minY = max(0, cy - r)
        let maxY = min(height - 1, cy + r)
        guard minX <= maxX, minY <= maxY else { return false }

        var hits = 0
        var y = minY
        while y <= maxY {
            let dy = y - cy
            let rowPtr = baseAddress.advanced(by: y * bytesPerRow)
            var x = minX
            while x <= maxX {
                let dx = x - cx
                if dx * dx + dy * dy <= r2 && rowPtr[x] >= pixelThreshold {
                    hits += 1
                    if hits >= minNeighborhoodHits { return true }
                }
                x += 2
            }
            y += 2
        }
        return false
    }

    /// Returns true if `point` (in Vision normalized coordinates: origin
    /// bottom-left, y up) is touching or surrounded by segmented hair.
    func isInHairZone(_ point: CGPoint) -> Bool {
        guard width > 0, height > 0, values.count == width * height else { return false }
        return values.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return false }
            return Self.isPointInHairZone(
                point,
                width: width,
                height: height,
                bytesPerRow: width,
                baseAddress: base,
                pixelThreshold: pixelThreshold,
                hitRadius: hitRadius,
                minNeighborhoodHits: minNeighborhoodHits
            )
        }
    }

    /// Renders a semi-transparent RGBA `CGImage` for `OverlayCanvasView`
    /// (called lazily only when the preview window is open or a screenshot is
    /// captured). Uses a precomputed 256-entry LUT and writes directly into
    /// `NSMutableData` to avoid per-pixel divisions and a second 256 KB copy.
    func makeOverlayImage(isPulling: Bool) -> CGImage? {
        guard width > 0, height > 0, values.count == width * height else { return nil }
        let count = width * height
        guard let mutableData = NSMutableData(length: count * 4) else { return nil }
        let dst = mutableData.mutableBytes.assumingMemoryBound(to: UInt32.self)
        let lut = isPulling ? Self.pullingLUT : Self.idleLUT
        let threshold = pixelThreshold

        values.withUnsafeBufferPointer { srcBuf in
            guard let src = srcBuf.baseAddress else { return }
            lut.withUnsafeBufferPointer { lutBuf in
                guard let lutBase = lutBuf.baseAddress else { return }
                for i in 0..<count {
                    let v = src[i]
                    dst[i] = v >= threshold ? lutBase[Int(v)] : 0
                }
            }
        }

        guard let provider = CGDataProvider(data: mutableData as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: Self.rgbColorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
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
    let hairMask: HairMask?
    let hands: [HandSample]
}

struct AnalysisResult {
    let zone: HandZone
    let hasHands: Bool
    /// Populated when live preview is active or when `zone == .hair` (so a
    /// newly confirmed pull can save an annotated screenshot without copying
    /// the 64 KB mask on every non-hair background frame).
    let geometry: FrameGeometry?
}

/// Zone a hand can occupy relative to the segmented hair region.
enum HandZone: Int, Comparable {
    case none = 0
    case hair = 1

    static func < (lhs: HandZone, rhs: HandZone) -> Bool { lhs.rawValue < rhs.rawValue }
}

func classifyZone(_ frame: FrameGeometry) -> HandZone {
    guard let hairMask = frame.hairMask else { return .none }
    for hand in frame.hands {
        for point in hand.fingertips {
            if hairMask.isInHairZone(point) {
                return .hair
            }
        }
    }
    return .none
}

// MARK: - Analyzer

final class PoseAnalyzer {
    private let hairRequest: VNCoreMLRequest?
    private let handRequest: VNDetectHumanHandPoseRequest = {
        let request = VNDetectHumanHandPoseRequest()
        // Hair-pulling is essentially always one-handed; tracking a single
        // hand instead of two measurably cuts inference cost.
        request.maximumHandCount = 1
        return request
    }()

    init() {
        hairRequest = Self.makeHairRequest()
    }

    private static func makeHairRequest() -> VNCoreMLRequest? {
        guard let modelURL = locateCompiledModelURL() else {
            NSLog("HairGuard: HairSegmenter model not found in bundle or Resources/")
            return nil
        }
        let config = MLModelConfiguration()
        // Prefer ANE + CPU over .all so small 256x256 segmentation doesn't
        // wake GPU shaders on Apple Silicon.
        config.computeUnits = .cpuAndNeuralEngine
        guard let mlModel = try? MLModel(contentsOf: modelURL, configuration: config),
              let vnModel = try? VNCoreMLModel(for: mlModel) else {
            NSLog("HairGuard: Failed to load HairSegmenter CoreML model from %@", modelURL.path)
            return nil
        }
        let request = VNCoreMLRequest(model: vnModel)
        request.imageCropAndScaleOption = .scaleFill
        return request
    }

    /// Looks for the precompiled `.mlmodelc` inside the `.app` bundle first,
    /// then falls back to compiling `Resources/HairSegmenter.mlpackage` when
    /// running an unbundled binary during development (`swift run`).
    private static func locateCompiledModelURL() -> URL? {
        if let bundled = Bundle.main.url(forResource: "HairSegmenter", withExtension: "mlmodelc") {
            return bundled
        }
        let devPaths = [
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("Resources/HairSegmenter.mlmodelc"),
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("Resources/HairSegmenter.mlpackage"),
        ]
        for url in devPaths where FileManager.default.fileExists(atPath: url.path) {
            if url.pathExtension == "mlmodelc" { return url }
            if let compiled = try? MLModel.compileModel(at: url) { return compiled }
        }
        return nil
    }

    func analyze(
        pixelBuffer: CVPixelBuffer,
        orientation: CGImagePropertyOrientation,
        alwaysSegmentHair: Bool = true,
        settings: DetectionSettings = DetectionSettings.preset(.medium)
    ) -> AnalysisResult {
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: orientation, options: [:])

        if alwaysSegmentHair {
            var requests: [VNRequest] = [handRequest]
            if let hairRequest { requests.insert(hairRequest, at: 0) }
            do {
                try handler.perform(requests)
            } catch {
                return AnalysisResult(zone: .none, hasHands: false, geometry: FrameGeometry(hairMask: nil, hands: []))
            }
            let hairMask = Self.extractHairMask(from: hairRequest?.results, settings: settings)
            let hands = Self.extractHands(from: handRequest.results)
            let geometry = FrameGeometry(hairMask: hairMask, hands: hands)
            return AnalysisResult(zone: classifyZone(geometry), hasHands: !hands.isEmpty, geometry: geometry)
        }

        // Background mode (Hand-First): skip CoreML hair segmentation when no
        // hand is present in the frame.
        do {
            try handler.perform([handRequest])
        } catch {
            return AnalysisResult(zone: .none, hasHands: false, geometry: nil)
        }

        let hands = Self.extractHands(from: handRequest.results)
        guard !hands.isEmpty else {
            return AnalysisResult(zone: .none, hasHands: false, geometry: nil)
        }

        guard let hairRequest else {
            return AnalysisResult(zone: .none, hasHands: true, geometry: nil)
        }
        do {
            try handler.perform([hairRequest])
        } catch {
            return AnalysisResult(zone: .none, hasHands: true, geometry: nil)
        }

        // Sample directly from the locked CVPixelBuffer (~50 bytes/fingertip)
        // and only copy the full 64 KB HairMask if a fingertip is actually in
        // hair (needed when a pull episode triggers a screenshot).
        guard Self.isAnyFingertipInHair(hands, results: hairRequest.results, settings: settings) else {
            return AnalysisResult(zone: .none, hasHands: true, geometry: nil)
        }

        let hairMask = Self.extractHairMask(from: hairRequest.results, settings: settings)
        return AnalysisResult(
            zone: .hair,
            hasHands: true,
            geometry: FrameGeometry(hairMask: hairMask, hands: hands)
        )
    }

    func reset() {
        // Segmentation is stateless per frame; nothing to clear.
    }

    private static func isAnyFingertipInHair(
        _ hands: [HandSample],
        results: [Any]?,
        settings: DetectionSettings
    ) -> Bool {
        guard let observation = results?.first as? VNPixelBufferObservation else { return false }
        let buffer = observation.pixelBuffer
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        guard width > 0, height > 0 else { return false }

        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }

        guard let baseAddress = CVPixelBufferGetBaseAddress(buffer) else { return false }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        let src = baseAddress.assumingMemoryBound(to: UInt8.self)

        for hand in hands {
            for tip in hand.fingertips {
                if HairMask.isPointInHairZone(
                    tip,
                    width: width,
                    height: height,
                    bytesPerRow: bytesPerRow,
                    baseAddress: src,
                    pixelThreshold: settings.hairPixelThreshold,
                    hitRadius: settings.hairHitRadius,
                    minNeighborhoodHits: settings.hairMinNeighborhoodHits
                ) {
                    return true
                }
            }
        }
        return false
    }

    private static func extractHairMask(from results: [Any]?, settings: DetectionSettings) -> HairMask? {
        guard let observation = results?.first as? VNPixelBufferObservation else { return nil }
        let buffer = observation.pixelBuffer
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        guard width > 0, height > 0 else { return nil }

        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }

        guard let baseAddress = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        let src = baseAddress.assumingMemoryBound(to: UInt8.self)

        var values = [UInt8](repeating: 0, count: width * height)
        if bytesPerRow == width {
            values.withUnsafeMutableBufferPointer { dst in
                dst.baseAddress?.update(from: src, count: width * height)
            }
        } else {
            values.withUnsafeMutableBufferPointer { dst in
                guard let dstBase = dst.baseAddress else { return }
                for y in 0..<height {
                    (dstBase + y * width).update(from: src + y * bytesPerRow, count: width)
                }
            }
        }
        return HairMask(
            width: width,
            height: height,
            values: values,
            pixelThreshold: settings.hairPixelThreshold,
            hitRadius: settings.hairHitRadius,
            minNeighborhoodHits: settings.hairMinNeighborhoodHits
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
