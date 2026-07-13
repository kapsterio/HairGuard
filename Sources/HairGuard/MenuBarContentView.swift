import AppKit
import SwiftUI

struct MenuBarContentView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Group {
            Button(appState.isMonitoring ? "暂停监测" : "开始监测") {
                appState.toggleMonitoring()
            }

            if appState.cameraDenied {
                Text("摄像头权限被拒绝，请在系统设置 > 隐私与安全性 > 摄像头 中开启")
            }

            Divider()

            Menu("灵敏度") {
                ForEach(Sensitivity.allCases) { level in
                    Button {
                        appState.sensitivity = level
                    } label: {
                        HStack {
                            Text(level.displayName)
                            if appState.sensitivity == level { Image(systemName: "checkmark") }
                        }
                    }
                }
            }

            Button {
                appState.approachWarningEnabled.toggle()
            } label: {
                HStack {
                    Text("预警提醒")
                    if appState.approachWarningEnabled { Image(systemName: "checkmark") }
                }
            }

            Button("打开窗口") {
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
            }

            Divider()

            Button("退出") {
                NSApp.terminate(nil)
            }
        }
    }
}
