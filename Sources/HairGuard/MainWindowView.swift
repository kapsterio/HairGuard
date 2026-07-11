import SwiftUI

/// The app's window: live camera + markers, and a stats tab. Camera preview
/// runs for as long as this window is open, independent of the menu bar's
/// monitoring toggle (which additionally turns on detection/alerts/logging).
struct MainWindowView: View {
    @EnvironmentObject var appState: AppState

    var body: some View {
        TabView {
            CameraView(camera: appState.camera)
                .tabItem { Label("实时画面", systemImage: "camera") }
            StatsView()
                .tabItem { Label("统计", systemImage: "chart.bar") }
        }
        .frame(minWidth: 560, minHeight: 460)
        .onAppear { appState.camera.setPreviewActive(true) }
        .onDisappear { appState.camera.setPreviewActive(false) }
    }
}
