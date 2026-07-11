import AVFoundation
import Combine
import CoreImage
import QuartzCore
import Vision

final class CameraController: NSObject, ObservableObject {
    @Published var authorizationDenied = false
    /// Latest per-frame detection geometry, published only while monitoring
    /// is on. Drives the overlay markers in the app window.
    @Published var lastGeometry: FrameGeometry?
    /// Latest camera frame, published whenever the preview window wants one.
    /// Rendered ourselves (rather than via AVCaptureVideoPreviewLayer) so
    /// overlay coordinates can be mapped with one simple, verifiable
    /// formula instead of depending on AVFoundation's separate preview-layer
    /// connection, which can end up orientated differently from the buffer
    /// Vision actually analyzed.
    @Published var previewImage: CGImage?

    let stateMachine: DetectionStateMachine

    private let session = AVCaptureSession()
    private let videoOutput = AVCaptureVideoDataOutput()
    private let processingQueue = DispatchQueue(label: "hairguard.camera.processing")
    private let analyzer = PoseAnalyzer()
    private let ciContext = CIContext()

    private var configured = false
    private var isSessionRunning = false
    /// Camera runs whenever either is true: monitoring wants detection, or
    /// the app window wants a live preview. Each downstream product (preview
    /// image vs. Vision analysis) is gated independently so a preview-only
    /// window doesn't run Vision, and background monitoring without the
    /// window open doesn't waste time rendering frames nobody sees.
    private var monitoringRequested = false
    private var previewRequested = false

    private var lastFrameTime: CFTimeInterval = 0
    private let minFrameInterval: CFTimeInterval = 1.0 / 12.0 // cap to ~12 fps

    init(settings: DetectionSettings) {
        stateMachine = DetectionStateMachine(settings: settings)
        super.init()

        stateMachine.onApproachAlert = {
            AlertManager.shared.fireApproachAlert()
            EventLogger.shared.log(type: "approach", duration: 0)
        }
        stateMachine.onPullAlert = {
            AlertManager.shared.firePullAlert()
        }
        stateMachine.onPullEnded = { duration in
            EventLogger.shared.log(type: "pull", duration: duration)
        }
    }

    /// Turns detection (markers, alerts, logging) on/off. Also keeps the
    /// camera running so a background pull can still be caught with the
    /// window closed.
    func setMonitoring(_ on: Bool) {
        monitoringRequested = on
        if !on {
            stateMachine.reset()
            lastGeometry = nil
        }
        updateSessionState()
    }

    /// Turns the raw camera preview on/off, independent of monitoring.
    func setPreviewActive(_ on: Bool) {
        previewRequested = on
        if !on { previewImage = nil }
        updateSessionState()
    }

    private func updateSessionState() {
        let shouldRun = monitoringRequested || previewRequested
        if shouldRun && !isSessionRunning {
            requestAccessAndStart()
        } else if !shouldRun && isSessionRunning {
            processingQueue.async { [session] in session.stopRunning() }
            isSessionRunning = false
        }
    }

    private func requestAccessAndStart() {
        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            DispatchQueue.main.async {
                guard let self else { return }
                guard granted else {
                    self.authorizationDenied = true
                    return
                }
                self.authorizationDenied = false
                guard self.monitoringRequested || self.previewRequested else { return }
                self.configureSessionIfNeeded()
                self.processingQueue.async { self.session.startRunning() }
                self.isSessionRunning = true
            }
        }
    }

    private func configureSessionIfNeeded() {
        guard !configured else { return }
        configured = true

        session.beginConfiguration()
        session.sessionPreset = .medium

        if let device = makeCaptureDevice(),
           let input = try? AVCaptureDeviceInput(device: device),
           session.canAddInput(input) {
            session.addInput(input)
        }

        videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.setSampleBufferDelegate(self, queue: processingQueue)
        if session.canAddOutput(videoOutput) { session.addOutput(videoOutput) }

        session.commitConfiguration()
    }

    private func makeCaptureDevice() -> AVCaptureDevice? {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera], mediaType: .video, position: .unspecified
        )
        return discovery.devices.first ?? AVCaptureDevice.default(for: .video)
    }
}

extension CameraController: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let wantsPreview = previewRequested
        let wantsAnalysis = monitoringRequested
        guard wantsPreview || wantsAnalysis else { return }

        let now = CACurrentMediaTime()
        guard now - lastFrameTime >= minFrameInterval else { return }
        lastFrameTime = now

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        let image = wantsPreview ? Self.makeCGImage(from: pixelBuffer, context: ciContext) : nil

        var geometry: FrameGeometry?
        var zone: HandZone = .none
        if wantsAnalysis {
            let frame = analyzer.analyze(pixelBuffer: pixelBuffer, orientation: .up)
            geometry = frame
            zone = classifyZone(frame)
        }

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if wantsPreview { self.previewImage = image }
            if wantsAnalysis, let geometry {
                self.lastGeometry = geometry
                self.stateMachine.update(zone: zone)
            }
        }
    }

    private static func makeCGImage(from pixelBuffer: CVPixelBuffer, context: CIContext) -> CGImage? {
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        return context.createCGImage(ciImage, from: ciImage.extent)
    }
}
