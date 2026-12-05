import AVFoundation
import Combine
import CoreMedia
import QuartzCore
import Vision

/// Isolated observable state for the live preview overlay so per-frame
/// geometry updates only invalidate `OverlayCanvasView` instead of
/// re-evaluating all of `CameraView`.
final class CameraOverlayState: ObservableObject {
    @Published var lastGeometry: FrameGeometry?
    /// Pixel dimensions of the active capture format, published once it's
    /// known so the overlay can compute the same aspect-fit rect that
    /// `.resizeAspect` uses, without needing anything from the preview layer.
    @Published var videoDimensions: CGSize?
}

final class CameraController: NSObject, ObservableObject {
    @Published var authorizationDenied = false
    let overlayState = CameraOverlayState()

    let stateMachine: DetectionStateMachine
    /// Exposed so the view can attach an AVCaptureVideoPreviewLayer directly.
    /// Video display goes through that (GPU-composited, effectively free)
    /// rather than converting every frame to a CGImage ourselves.
    var captureSession: AVCaptureSession { session }

    private let session = AVCaptureSession()
    private var captureDevice: AVCaptureDevice?
    /// Only attached to the session while monitoring is on (see
    /// `attachVisionOutput`/`detachVisionOutput`). Simply ignoring frames in
    /// the delegate wasn't enough to save CPU: as long as this output is
    /// attached, AVFoundation has to deliver every captured frame through the
    /// output pipeline, whether or not we do anything with the result.
    /// The preview layer pulls frames straight from the session and never
    /// needs this output at all.
    private let videoOutput = AVCaptureVideoDataOutput()
    private let processingQueue = DispatchQueue(label: "hairguard.camera.processing")
    private let analyzer = PoseAnalyzer()

    private var configured = false
    private var isSessionRunning = false
    /// Camera runs whenever either is true: monitoring wants detection, or
    /// the app window wants a live preview.
    private var monitoringRequested = false
    private var previewRequested = false
    private var autoSaveScreenshotsRequested: Bool

    private var lastAnalysisTime: CFTimeInterval = 0
    private var lastHandSeenTime: CFTimeInterval = 0
    /// Mirrored onto `processingQueue` so `captureOutput` can read preview
    /// and screenshot-capture state without a data race.
    private var isPreviewActiveOnProcessingQueue = false
    private var autoSaveScreenshotsOnProcessingQueue: Bool
    /// 6 FPS while preview is visible or a hand was recently seen; drops to
    /// 2.5 FPS during background idle (no hand seen for `idleCooldownDuration`).
    private let activeAnalysisInterval: CFTimeInterval = 1.0 / 6.0
    private let idleAnalysisInterval: CFTimeInterval = 1.0 / 2.5
    private let idleCooldownDuration: CFTimeInterval = 2.0
    /// Keep preview buttery smooth (30 FPS) while visible, and drop the
    /// hardware sensor rate to 6 FPS when monitoring runs in the background.
    private let previewCaptureFrameRate: Int32 = 30
    private let backgroundCaptureFrameRate: Int32 = 6

    init(settings: DetectionSettings, autoSaveScreenshots: Bool = true) {
        stateMachine = DetectionStateMachine(settings: settings)
        autoSaveScreenshotsRequested = autoSaveScreenshots
        autoSaveScreenshotsOnProcessingQueue = autoSaveScreenshots
        super.init()

        stateMachine.onPullAlert = {
            DispatchQueue.main.async {
                AlertManager.shared.firePullAlert()
            }
        }
        stateMachine.onPullEnded = { duration in
            EventLogger.shared.log(type: "pull", duration: duration)
        }
    }

    func updateSettings(_ settings: DetectionSettings) {
        processingQueue.async { [weak self] in
            self?.stateMachine.settings = settings
        }
    }

    func setAutoSaveScreenshots(_ on: Bool) {
        autoSaveScreenshotsRequested = on
        processingQueue.async { [weak self] in
            self?.autoSaveScreenshotsOnProcessingQueue = on
        }
    }

    /// Turns detection (markers, alerts, logging) on/off. Also keeps the
    /// camera running so a background pull can still be caught with the
    /// window closed.
    func setMonitoring(_ on: Bool) {
        monitoringRequested = on
        if on {
            attachVisionOutput()
        } else {
            detachVisionOutput()
            processingQueue.async { [weak self] in
                guard let self else { return }
                self.analyzer.reset()
                self.stateMachine.reset()
                self.lastAnalysisTime = 0
                self.lastHandSeenTime = 0
            }
            overlayState.lastGeometry = nil
        }
        updateSessionState()
    }

    /// Turns the raw camera preview on/off, independent of monitoring.
    func setPreviewActive(_ on: Bool) {
        previewRequested = on
        if !on {
            overlayState.lastGeometry = nil
        }
        let shouldAdjustFrameRate = monitoringRequested || previewRequested
        processingQueue.async { [weak self] in
            guard let self else { return }
            self.isPreviewActiveOnProcessingQueue = on
            if shouldAdjustFrameRate, self.session.isRunning, let device = self.captureDevice {
                let targetFPS = on ? self.previewCaptureFrameRate : self.backgroundCaptureFrameRate
                self.setCaptureFrameRate(of: device, fps: targetFPS)
            }
        }
        updateSessionState()
    }

    private func updateSessionState() {
        let shouldRun = monitoringRequested || previewRequested
        if shouldRun && !isSessionRunning {
            requestAccessAndStart()
        } else if !shouldRun && isSessionRunning {
            isSessionRunning = false
            processingQueue.async { [weak self] in
                guard let self else { return }
                if self.session.isRunning {
                    self.session.stopRunning()
                }
            }
        }
    }

    private func requestAccessAndStart() {
        if AVCaptureDevice.authorizationStatus(for: .video) == .authorized {
            startConfiguredSession()
            return
        }

        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            DispatchQueue.main.async {
                guard let self else { return }
                guard granted else {
                    self.authorizationDenied = true
                    return
                }
                self.startConfiguredSession()
            }
        }
    }

    private func startConfiguredSession() {
        authorizationDenied = false
        guard monitoringRequested || previewRequested else { return }
        configureSessionIfNeeded()
        isSessionRunning = true
        let targetFPS = previewRequested ? previewCaptureFrameRate : backgroundCaptureFrameRate
        processingQueue.async { [weak self] in
            guard let self else { return }
            if !self.session.isRunning {
                self.session.startRunning()
            }
            if let device = self.captureDevice {
                self.setCaptureFrameRate(of: device, fps: targetFPS)
            }
        }
    }

    private func configureSessionIfNeeded() {
        guard !configured else { return }
        configured = true

        let device = makeCaptureDevice()

        session.beginConfiguration()
        // Prefer native 640x480 over `.medium` (480x360) so cameras whose
        // smallest native format is 640x480 (e.g. built-in FaceTime HD Camera)
        // don't have to hardware-scale every frame inside CMIOBaseUnits.
        if session.canSetSessionPreset(.vga640x480) {
            session.sessionPreset = .vga640x480
        } else {
            session.sessionPreset = .medium
        }

        if let device, let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) {
            session.addInput(input)
        }

        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.setSampleBufferDelegate(self, queue: processingQueue)
        // Not added here: attached on demand only while monitoring is on.

        session.commitConfiguration()

        // Must happen after the preset is committed: adding the input is
        // what actually selects the device's activeFormat, and setting a
        // frame-duration constraint before that gets silently discarded
        // once the format changes underneath it.
        if let device {
            captureDevice = device
            let dims = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
            overlayState.videoDimensions = CGSize(width: CGFloat(dims.width), height: CGFloat(dims.height))
            configureVideoOutputPixelFormat(for: device)
            let targetFPS = previewRequested ? previewCaptureFrameRate : backgroundCaptureFrameRate
            setCaptureFrameRate(of: device, fps: targetFPS)
        } else {
            videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        }

        if monitoringRequested {
            attachVisionOutput()
        }
    }

    /// Uncompressed pixel formats that both Vision (`VNImageRequestHandler`) and
    /// CoreImage (`PullScreenshotService`) accept directly without an extra
    /// YUV->BGRA pass inside CMIOBaseUnits.
    private static let supportedNativePixelFormats: Set<OSType> = [
        kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, // '420v' (FaceTime HD Camera)
        kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,  // '420f'
        kCVPixelFormatType_422YpCbCr8,                   // '2vuy' (common UVC webcams)
        kCVPixelFormatType_422YpCbCr8_yuvs,              // 'yuvs' (common UVC webcams)
        kCVPixelFormatType_32BGRA,                       // 'BGRA'
    ]

    /// Requests the camera's native uncompressed pixel format (e.g. `420v` / NV12)
    /// when supported, avoiding per-frame YUV->BGRA conversion in CMIOBaseUnits
    /// at the full hardware capture rate. Falls back to `420v` for compressed
    /// UVC streams (e.g. MJPEG) so `CMSampleBufferGetImageBuffer` stays valid.
    private func configureVideoOutputPixelFormat(for device: AVCaptureDevice) {
        let nativeSubType = CMFormatDescriptionGetMediaSubType(device.activeFormat.formatDescription)
        let chosen = Self.supportedNativePixelFormats.contains(nativeSubType)
            ? nativeSubType
            : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: chosen]
    }

    private func attachVisionOutput() {
        guard configured else { return }
        processingQueue.async { [weak self] in
            guard let self else { return }
            guard !self.session.outputs.contains(self.videoOutput) else { return }
            self.session.beginConfiguration()
            if self.session.canAddOutput(self.videoOutput) { self.session.addOutput(self.videoOutput) }
            self.session.commitConfiguration()
            // Re-apply hardware frame duration cap after adding the output,
            // since commitConfiguration under a sessionPreset can reset it.
            if let device = self.captureDevice {
                let targetFPS = self.isPreviewActiveOnProcessingQueue
                    ? self.previewCaptureFrameRate
                    : self.backgroundCaptureFrameRate
                self.setCaptureFrameRate(of: device, fps: targetFPS)
            }
        }
    }

    private func detachVisionOutput() {
        processingQueue.async { [weak self] in
            guard let self else { return }
            guard self.session.outputs.contains(self.videoOutput) else { return }
            self.session.beginConfiguration()
            self.session.removeOutput(self.videoOutput)
            self.session.commitConfiguration()
        }
    }

    private func makeCaptureDevice() -> AVCaptureDevice? {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera], mediaType: .video, position: .unspecified
        )
        return discovery.devices.first ?? AVCaptureDevice.default(for: .video)
    }

    /// Sets the camera's hardware capture rate — 30 FPS while live preview is
    /// visible so the video feed stays smooth, and 6 FPS during background
    /// monitoring so the sensor/ISP isn't doing full-rate work for frames
    /// throttled away in `captureOutput`.
    ///
    /// `activeVideoMinFrameDuration`/`activeVideoMaxFrameDuration` throw an
    /// uncatchable Objective-C exception (not a Swift `Error`) if set outside
    /// the current `activeFormat`'s supported range, which varies by camera —
    /// so the target duration is clamped into a supported range before
    /// assigning.
    private func setCaptureFrameRate(of device: AVCaptureDevice, fps: Int32) {
        let ranges = device.activeFormat.videoSupportedFrameRateRanges
        guard !ranges.isEmpty else { return }

        let targetDuration = CMTime(value: 1, timescale: fps)
        let chosenRange: AVFrameRateRange
        if let containing = ranges.first(where: {
            $0.minFrameDuration <= targetDuration && targetDuration <= $0.maxFrameDuration
        }) {
            chosenRange = containing
        } else if fps >= 20 {
            chosenRange = ranges.min(by: { $0.minFrameDuration < $1.minFrameDuration }) ?? ranges[0]
        } else {
            chosenRange = ranges.max(by: { $0.maxFrameDuration < $1.maxFrameDuration }) ?? ranges[0]
        }

        var duration = targetDuration
        if duration < chosenRange.minFrameDuration { duration = chosenRange.minFrameDuration }
        if duration > chosenRange.maxFrameDuration { duration = chosenRange.maxFrameDuration }

        do {
            try device.lockForConfiguration()
            device.activeVideoMinFrameDuration = duration
            device.activeVideoMaxFrameDuration = duration
            device.unlockForConfiguration()
        } catch {
            // Non-fatal: the per-frame throttle in captureOutput still applies.
        }
    }
}

extension CameraController: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard monitoringRequested else { return }

        let now = CACurrentMediaTime()
        let previewActive = isPreviewActiveOnProcessingQueue
        let isRecentlyActive = previewActive || (now - lastHandSeenTime < idleCooldownDuration)
        let targetInterval = isRecentlyActive ? activeAnalysisInterval : idleAnalysisInterval
        guard now - lastAnalysisTime >= targetInterval else { return }
        lastAnalysisTime = now

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let result = analyzer.analyze(
            pixelBuffer: pixelBuffer,
            orientation: .up,
            alwaysSegmentHair: previewActive,
            settings: stateMachine.settings
        )
        if result.hasHands {
            lastHandSeenTime = now
        }

        let wasPulling = stateMachine.state == .pulling
        stateMachine.update(zone: result.zone)
        let newState = stateMachine.state
        let didStartPulling = !wasPulling && newState == .pulling

        // Background mode: avoid waking the main thread or retaining the
        // camera pool's pixelBuffer unless preview is open or a pull
        // screenshot actually needs to be captured.
        let shouldCaptureScreenshot = didStartPulling && autoSaveScreenshotsOnProcessingQueue
        if shouldCaptureScreenshot, let geometry = result.geometry {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.monitoringRequested else { return }
                if previewActive {
                    self.overlayState.lastGeometry = geometry
                }
                if self.autoSaveScreenshotsRequested {
                    PullScreenshotService.shared.capture(
                        pixelBuffer: pixelBuffer,
                        geometry: geometry,
                        state: newState
                    )
                }
            }
        } else if previewActive, let geometry = result.geometry {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.monitoringRequested, self.previewRequested else { return }
                self.overlayState.lastGeometry = geometry
            }
        }
    }
}
