import AppKit
import SwiftUI

struct CameraView: View {
    @EnvironmentObject var appState: AppState
    let camera: CameraController

    var body: some View {
        ZStack {
            Color.black

            CameraPreviewLayerView(session: camera.captureSession)
            CameraOverlayHostView(
                overlayState: camera.overlayState,
                state: appState.currentState
            )

            if appState.cameraDenied {
                ContentUnavailableView {
                    Label(L10n.string("camera.denied.title"), systemImage: "video.slash")
                } description: {
                    Text(L10n.string("camera.denied.description"))
                } actions: {
                    Button(L10n.string("camera.openSettings")) {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.black.opacity(0.8))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    }
}

private struct CameraOverlayHostView: View {
    @ObservedObject var overlayState: CameraOverlayState
    let state: GuardState

    var body: some View {
        OverlayCanvasView(
            videoDimensions: overlayState.videoDimensions,
            geometry: overlayState.lastGeometry,
            state: state
        )
    }
}
