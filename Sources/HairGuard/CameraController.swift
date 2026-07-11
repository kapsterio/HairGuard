import AVFoundation
import Combine
import QuartzCore
import Vision

final class CameraController: NSObject, ObservableObject {
    @Published var authorizationDenied = false

    let stateMachine: DetectionStateMachine

    private let session = AVCaptureSession()
    private let videoOutput = AVCaptureVideoDataOutput()
    private let processingQueue = DispatchQueue(label: "hairguard.camera.processing")
    private let analyzer = PoseAnalyzer()

    private var configured = false
    private var lastFrameTime: CFTimeInterval = 0
    private let minFrameInterval: CFTimeInterval = 1.0 / 12.0 // cap detection to ~12 fps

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

    func start() {
        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            DispatchQueue.main.async {
                guard let self else { return }
                guard granted else {
                    self.authorizationDenied = true
                    return
                }
                self.authorizationDenied = false
                self.configureSessionIfNeeded()
                self.processingQueue.async { self.session.startRunning() }
            }
        }
    }

    func stop() {
        processingQueue.async { [session] in session.stopRunning() }
        stateMachine.reset()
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
        let now = CACurrentMediaTime()
        guard now - lastFrameTime >= minFrameInterval else { return }
        lastFrameTime = now

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let geometry = analyzer.analyze(pixelBuffer: pixelBuffer, orientation: .up)
        let zone = classifyZone(geometry)

        DispatchQueue.main.async { [weak self] in
            self?.stateMachine.update(zone: zone)
        }
    }
}
