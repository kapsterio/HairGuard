import AVFoundation
import AppKit
import SwiftUI

/// Live camera feed via AVCaptureVideoPreviewLayer — GPU-composited straight
/// from the session, with no per-frame CPU work of ours. Detection markers
/// are drawn separately by `OverlayCanvasView`, not here, so this stays as
/// cheap as any other camera app's live preview.
struct CameraPreviewLayerView: NSViewRepresentable {
    let session: AVCaptureSession

    func makeNSView(context: Context) -> PreviewLayerHostingView {
        let view = PreviewLayerHostingView()
        view.previewLayer.session = session
        return view
    }

    func updateNSView(_ nsView: PreviewLayerHostingView, context: Context) {}

    static func dismantleNSView(_ nsView: PreviewLayerHostingView, coordinator: ()) {
        nsView.previewLayer.session = nil
    }
}

final class PreviewLayerHostingView: NSView {
    let previewLayer = AVCaptureVideoPreviewLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        previewLayer.videoGravity = .resizeAspect
        layer = previewLayer
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        // Keep the preview un-mirrored so it matches the raw buffer Vision
        // analyzes (the overlay is mapped against that, not a mirrored view).
        previewLayer.connection?.automaticallyAdjustsVideoMirroring = false
        previewLayer.connection?.isVideoMirrored = false
    }
}
