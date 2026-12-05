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

            Picker("灵敏度", selection: $appState.sensitivity) {
                ForEach(Sensitivity.allCases) { level in
                    Text(level.displayName).tag(level)
                }
            }

            Toggle("自动保存截图", isOn: $appState.autoSaveScreenshots)

            Button("打开窗口") {
                NSApp.setActivationPolicy(.regular)
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
                DispatchQueue.main.async {
                    for window in NSApp.windows where window.canBecomeMain {
                        if window.isMiniaturized {
                            window.deminiaturize(nil)
                        }
                        window.makeKeyAndOrderFront(nil)
                    }
                    NSApp.activate(ignoringOtherApps: true)
                }
            }

            Divider()

            Button("退出") {
                NSApp.terminate(nil)
            }
        }
    }
}
