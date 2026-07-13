import SwiftUI

/// The app's window: live camera + markers, and a stats tab. Camera preview
/// only runs while the "实时画面" tab is actually the one showing — leaving
/// the window open on the stats tab shouldn't keep the camera running for a
/// view nobody's looking at. Independent of the menu bar's monitoring
/// toggle, which additionally turns on detection/alerts/logging.
struct MainWindowView: View {
    @EnvironmentObject var appState: AppState
    @State private var selectedTab: Tab = .camera

    private enum Tab {
        case camera
        case stats
        case screenshots
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            CameraView(camera: appState.camera)
                .tabItem { Label("实时画面", systemImage: "camera") }
                .tag(Tab.camera)
            StatsView()
                .tabItem { Label("统计", systemImage: "chart.bar") }
                .tag(Tab.stats)
            ScreenshotsView()
                .tabItem { Label("截图", systemImage: "photo.on.rectangle") }
                .tag(Tab.screenshots)
        }
        .frame(minWidth: 560, minHeight: 460)
        .background(WindowCloseObserver { appState.camera.setPreviewActive(false) })
        .onAppear { updatePreviewState() }
        .onDisappear { appState.camera.setPreviewActive(false) }
        .onChange(of: selectedTab) { _, _ in updatePreviewState() }
    }

    private func updatePreviewState() {
        appState.camera.setPreviewActive(selectedTab == .camera)
    }
}
