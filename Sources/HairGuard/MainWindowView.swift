import SwiftUI

/// Minimal Photo Booth–inspired main window:
/// - Full-bleed main content area (live camera, stats, or screenshots)
/// - Compact bottom control bar with:
///   - Left: segmented 3-icon switcher (实时画面 / 统计 / 截图)
///   - Center: circular Start / Pause monitoring button
///   - Right: Settings icon popover (sensitivity & auto-save screenshots)
struct MainWindowView: View {
    @EnvironmentObject var appState: AppState

    private static let bottomBarHeight: CGFloat = 60

    @State private var selectedTab: Tab = .camera
    @State private var showingSettings = false
    @State private var cameraAspectRatio: CGFloat = 16.0 / 9.0

    private enum Tab: String, CaseIterable, Identifiable {
        case camera
        case stats
        case screenshots

        var id: String { rawValue }

        var title: String {
            switch self {
            case .camera: return L10n.string("tab.camera")
            case .stats: return L10n.string("tab.stats")
            case .screenshots: return L10n.string("tab.screenshots")
            }
        }

        var systemImage: String {
            switch self {
            case .camera: return "video"
            case .stats: return "chart.bar"
            case .screenshots: return "photo.on.rectangle"
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            contentArea
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            bottomBar
        }
        .preferredColorScheme(.dark)
        .frame(minWidth: 480)
        .background(
            WindowCloseObserver(
                aspectRatio: cameraAspectRatio,
                bottomBarHeight: Self.bottomBarHeight,
                minContentWidth: 480,
                onOpen: { updatePreviewState() },
                onMiniaturize: { appState.camera.setPreviewActive(false) },
                onDeminiaturize: { updatePreviewState() },
                onClose: { appState.camera.setPreviewActive(false) }
            )
        )
        .onReceive(appState.camera.overlayState.$videoDimensions) { dims in
            guard let dims, dims.width > 0, dims.height > 0 else { return }
            cameraAspectRatio = dims.width / dims.height
        }
        .onAppear { updatePreviewState() }
        .onDisappear { appState.camera.setPreviewActive(false) }
        .onChange(of: selectedTab) { _, _ in updatePreviewState() }
    }

    private var contentArea: some View {
        ZStack {
            CameraView(camera: appState.camera)
                .opacity(selectedTab == .camera ? 1 : 0)
                .allowsHitTesting(selectedTab == .camera)

            if selectedTab == .stats {
                StatsView()
                    .background(Color(nsColor: .windowBackgroundColor))
            } else if selectedTab == .screenshots {
                ScreenshotsView()
                    .background(Color(nsColor: .windowBackgroundColor))
            }
        }
    }

    private var bottomBar: some View {
        ZStack {
            HStack {
                modeSwitcher
                Spacer()
                settingsButton
            }
            .padding(.horizontal, 16)

            monitoringButton
        }
        .frame(height: Self.bottomBarHeight)
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay(alignment: .top) {
            Divider().opacity(0.6)
        }
    }

    /// Bottom-left Photo Booth–style segmented 3-icon switcher.
    private var modeSwitcher: some View {
        HStack(spacing: 0) {
            ForEach(Array(Tab.allCases.enumerated()), id: \.element.id) { index, tab in
                if index > 0 {
                    Rectangle()
                        .fill(.white.opacity(0.14))
                        .frame(width: 1, height: 14)
                }
                Button {
                    selectedTab = tab
                } label: {
                    Image(systemName: tab.systemImage)
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 34, height: 26)
                        .foregroundStyle(selectedTab == tab ? .white : .white.opacity(0.65))
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(selectedTab == tab ? .white.opacity(0.18) : .clear)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(tab.title)
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(.white.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(.white.opacity(0.16), lineWidth: 0.75)
        )
    }

    /// Bottom-center Photo Booth–style circular monitoring toggle button.
    private var monitoringButton: some View {
        Button {
            appState.toggleMonitoring()
        } label: {
            ZStack {
                Circle()
                    .fill(centerButtonColor)
                    .frame(width: 44, height: 44)
                    .shadow(color: .black.opacity(0.35), radius: 3, y: 1)

                if appState.isMonitoring {
                    Circle()
                        .strokeBorder(.white.opacity(0.35), lineWidth: 1.5)
                        .frame(width: 44, height: 44)
                }

                Image(systemName: appState.isMonitoring ? "pause.fill" : "play.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .offset(x: appState.isMonitoring ? 0 : 1.5)
            }
        }
        .buttonStyle(.plain)
        .help(appState.isMonitoring ? L10n.string("monitoring.pause") : L10n.string("monitoring.start"))
    }

    private var centerButtonColor: Color {
        guard appState.isMonitoring else {
            return Color(red: 1.0, green: 0.28, blue: 0.25)
        }
        switch appState.currentState {
        case .idle:
            return Color(red: 0.19, green: 0.74, blue: 0.36)
        case .pulling:
            return Color(red: 1.0, green: 0.22, blue: 0.20)
        }
    }

    /// Bottom-right settings icon button with settings popover.
    private var settingsButton: some View {
        Button {
            showingSettings.toggle()
        } label: {
            Image(systemName: "gearshape")
                .font(.system(size: 13, weight: .medium))
                .frame(width: 36, height: 28)
                .foregroundStyle(.white.opacity(0.85))
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(.white.opacity(showingSettings ? 0.20 : 0.10))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(.white.opacity(0.16), lineWidth: 0.75)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L10n.string("settings.title"))
        .popover(isPresented: $showingSettings, arrowEdge: .top) {
            SettingsPopoverView()
                .environmentObject(appState)
        }
    }

    private func updatePreviewState() {
        appState.camera.setPreviewActive(selectedTab == .camera)
    }
}

private struct SettingsPopoverView: View {
    @EnvironmentObject var appState: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.string("settings.sensitivity.header"))
                .font(.headline)

            Picker(L10n.string("settings.sensitivity.label"), selection: $appState.sensitivity) {
                ForEach(Sensitivity.allCases) { level in
                    Text(level.displayName).tag(level)
                }
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()

            Divider()

            Text(L10n.string("settings.alertMode.header"))
                .font(.headline)

            Picker(L10n.string("settings.alertMode.label"), selection: $appState.alertMode) {
                ForEach(AlertMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()

            Divider()

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.string("settings.autoSave.title"))
                        .font(.headline)
                    Text(L10n.string("settings.autoSave.subtitle"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Toggle("", isOn: $appState.autoSaveScreenshots)
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .controlSize(.small)
            }

            Divider()

            Label(L10n.string("settings.privacyNotice"), systemImage: "lock.fill")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: 280)
    }
}
