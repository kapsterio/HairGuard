import Combine
import SwiftUI

final class AppState: ObservableObject {
    private static let sensitivityKey = "hairguard.sensitivity"
    private static let alertModeKey = "hairguard.alertMode"
    private static let autoSaveScreenshotsKey = "hairguard.autoSaveScreenshots"

    @Published var isMonitoring = false
    @Published var currentState: GuardState = .idle
    @Published var cameraDenied = false
    @Published var sensitivity: Sensitivity {
        didSet {
            UserDefaults.standard.set(sensitivity.rawValue, forKey: Self.sensitivityKey)
            camera.updateSettings(DetectionSettings.preset(sensitivity))
        }
    }
    @Published var alertMode: AlertMode {
        didSet {
            UserDefaults.standard.set(alertMode.rawValue, forKey: Self.alertModeKey)
            AlertManager.shared.mode = alertMode
        }
    }
    @Published var autoSaveScreenshots: Bool {
        didSet {
            UserDefaults.standard.set(autoSaveScreenshots, forKey: Self.autoSaveScreenshotsKey)
            camera.setAutoSaveScreenshots(autoSaveScreenshots)
        }
    }

    let camera: CameraController
    private var cancellables = Set<AnyCancellable>()
    private let screenLockObserver = ScreenLockObserver()
    /// Only true while monitoring was auto-paused for a lock *we* triggered,
    /// so unlocking doesn't turn monitoring on if the user had it off already.
    private var monitoringPausedByLock = false

    init() {
        let saved = UserDefaults.standard.string(forKey: Self.sensitivityKey)
            .flatMap(Sensitivity.init(rawValue:)) ?? .medium
        let savedAlertMode = UserDefaults.standard.string(forKey: Self.alertModeKey)
            .flatMap(AlertMode.init(rawValue:)) ?? .gentle
        let savedAutoSave = UserDefaults.standard.object(forKey: Self.autoSaveScreenshotsKey) as? Bool ?? true
        sensitivity = saved
        alertMode = savedAlertMode
        autoSaveScreenshots = savedAutoSave
        AlertManager.shared.mode = savedAlertMode
        camera = CameraController(
            settings: DetectionSettings.preset(saved),
            autoSaveScreenshots: savedAutoSave
        )

        camera.stateMachine.onStateChange = { [weak self] state in
            DispatchQueue.main.async {
                self?.currentState = state
                if state == .idle {
                    AlertManager.shared.stopPullEffects()
                }
            }
        }

        camera.$authorizationDenied
            .receive(on: DispatchQueue.main)
            .sink { [weak self] denied in self?.cameraDenied = denied }
            .store(in: &cancellables)

        screenLockObserver.onLock = { [weak self] in self?.handleScreenLock() }
        screenLockObserver.onUnlock = { [weak self] in self?.handleScreenUnlock() }
        screenLockObserver.start()
    }

    private func handleScreenLock() {
        guard isMonitoring else { return }
        monitoringPausedByLock = true
        isMonitoring = false
        camera.setMonitoring(false)
    }

    private func handleScreenUnlock() {
        guard monitoringPausedByLock else { return }
        monitoringPausedByLock = false
        isMonitoring = true
        camera.setMonitoring(true)
    }

    var statusIconName: String {
        if !isMonitoring { return "eye.slash" }
        switch currentState {
        case .idle: return "eye"
        case .pulling: return "exclamationmark.octagon.fill"
        }
    }

    func toggleMonitoring() {
        isMonitoring.toggle()
        camera.setMonitoring(isMonitoring)
    }
}
