import AppKit
import SwiftUI

struct MenuBarContentView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Group {
            Button(appState.isMonitoring ? L10n.string("monitoring.pause") : L10n.string("monitoring.start")) {
                appState.toggleMonitoring()
            }

            if appState.cameraDenied {
                Text(L10n.string("menu.cameraDenied"))
            }

            Divider()

            Picker(L10n.string("settings.sensitivity.label"), selection: $appState.sensitivity) {
                ForEach(Sensitivity.allCases) { level in
                    Text(level.displayName).tag(level)
                }
            }

            Picker(L10n.string("settings.alertMode.label"), selection: $appState.alertMode) {
                ForEach(AlertMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }

            Toggle(L10n.string("settings.autoSave.title"), isOn: $appState.autoSaveScreenshots)

            Button(L10n.string("menu.openWindow")) {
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

            Button(L10n.string("menu.quit")) {
                NSApp.terminate(nil)
            }
        }
    }
}
