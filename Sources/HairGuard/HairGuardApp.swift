import AppKit
import SwiftUI

@main
struct HairGuardApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var appState = AppState()

    var body: some Scene {
        MenuBarExtra {
            MenuBarContentView()
                .environmentObject(appState)
        } label: {
            Image(systemName: appState.statusIconName)
        }
        .menuBarExtraStyle(.menu)

        Window("HairGuard", id: "main") {
            MainWindowView()
                .environmentObject(appState)
        }
        .defaultSize(width: 720, height: 465)
        .handlesExternalEvents(matching: ["open"])
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        AlertManager.shared.requestNotificationPermission()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        let mainWindows = sender.windows.filter { $0.canBecomeMain }
        if mainWindows.isEmpty {
            NSApp.setActivationPolicy(.regular)
            if let url = URL(string: "hairguard://open") {
                NSWorkspace.shared.open(url)
            }
        } else {
            for window in mainWindows {
                if window.isMiniaturized {
                    window.deminiaturize(nil)
                }
                window.makeKeyAndOrderFront(nil)
            }
            sender.activate(ignoringOtherApps: true)
        }
        return true
    }
}
