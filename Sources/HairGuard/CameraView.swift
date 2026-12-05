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
                    Label("无法访问摄像头", systemImage: "video.slash")
                } description: {
                    Text("请在“系统设置 > 隐私与安全性 > 摄像头”中允许 HairGuard 使用摄像头。")
                } actions: {
                    Button("打开系统设置") {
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
