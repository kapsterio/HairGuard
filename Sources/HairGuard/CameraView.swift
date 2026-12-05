import SwiftUI

struct CameraView: View {
    @EnvironmentObject var appState: AppState
    // Observed directly (not just read through appState) because
    // lastGeometry/videoDimensions are @Published on CameraController itself
    // — reading them through a non-@ObservedObject reference doesn't trigger
    // a re-render when only *those* properties change, only when something
    // on `appState` does.
    @ObservedObject var camera: CameraController

    var body: some View {
        VStack(spacing: 12) {
            ZStack {
                CameraPreviewLayerView(session: camera.captureSession)
                OverlayCanvasView(
                    videoDimensions: camera.videoDimensions,
                    geometry: camera.lastGeometry,
                    state: appState.currentState,
                    approachWarningEnabled: appState.approachWarningEnabled
                )
            }
            .aspectRatio(4.0 / 3.0, contentMode: .fit)
            .background(Color.black)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay {
                if appState.cameraDenied {
                    VStack(spacing: 8) {
                        Image(systemName: "video.slash").font(.largeTitle)
                        Text("摄像头权限被拒绝，请在系统设置 > 隐私与安全性 > 摄像头 中开启")
                            .multilineTextAlignment(.center)
                            .font(.caption)
                    }
                    .padding()
                    .foregroundStyle(.white)
                    .background(.black.opacity(0.6))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }

            HStack {
                Button(appState.isMonitoring ? "暂停监测" : "开始监测") {
                    appState.toggleMonitoring()
                }
                Toggle("预警提醒", isOn: $appState.approachWarningEnabled)
                    .toggleStyle(.checkbox)
                Spacer()
                Circle()
                    .fill(statusColor)
                    .frame(width: 8, height: 8)
                Text(statusText)
                    .foregroundStyle(.secondary)
            }

            LegendView(approachWarningEnabled: appState.approachWarningEnabled)

            Text("画面仅本机实时处理用于显示检测框，不会被保存或上传。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(20)
    }

    private var statusText: String {
        guard appState.isMonitoring else { return "未监测" }
        switch appState.currentState {
        case .idle: return "正常"
        case .approaching: return "手靠近头部"
        case .pulling: return "检测到抓头发"
        }
    }

    private var statusColor: Color {
        guard appState.isMonitoring else { return .gray }
        switch appState.currentState {
        case .idle: return .green
        case .approaching: return .yellow
        case .pulling: return .red
        }
    }
}

/// Explains what each shape/color in the overlay means, since the threshold
/// zones (ellipses) aren't actual detections the way the face box and hand
/// skeleton are.
private struct LegendView: View {
    let approachWarningEnabled: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            LegendRow(swatch: AnyView(RoundedRectangle(cornerRadius: 2).stroke(.cyan, lineWidth: 2).frame(width: 14, height: 10)),
                      text: "青色方框 = Vision 实际检测到的人脸位置（虚线=暂时丢失，沿用上一次位置）")
            if approachWarningEnabled {
                LegendRow(swatch: AnyView(Circle().stroke(.yellow, style: StrokeStyle(lineWidth: 1, dash: [3, 2])).frame(width: 12, height: 12)),
                          text: "黄色虚线轮廓 = 预警区（整个头部外扩一圈，手进入即触发轻提醒）")
            }
            LegendRow(swatch: AnyView(Circle().stroke(.orange, style: StrokeStyle(lineWidth: 1.5, dash: [3, 2])).frame(width: 12, height: 12)),
                      text: "橙/红色区域 = 头发区（随转头/低头/歪头变形，手进入即触发强提醒，红=正在判定为拔）")
            LegendRow(swatch: AnyView(HStack(spacing: 1) { Circle().fill(.green).frame(width: 5, height: 5); Circle().fill(.blue).frame(width: 5, height: 5) }),
                      text: "绿色骨架/绿点 = 手部关键点，蓝点 = 手腕；指尖变黄/红表示进入对应区域")
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
    }
}

private struct LegendRow: View {
    let swatch: AnyView
    let text: String

    var body: some View {
        HStack(spacing: 6) {
            swatch.frame(width: 16, alignment: .center)
            Text(text)
        }
    }
}
