import Combine
import SwiftUI

final class AppState: ObservableObject {
    @Published var isMonitoring = false
    @Published var currentState: GuardState = .idle
    @Published var cameraDenied = false
    @Published var sensitivity: Sensitivity = .medium {
        didSet { camera.stateMachine.settings = DetectionSettings.preset(sensitivity) }
    }
    @Published var approachWarningEnabled = true {
        didSet { camera.approachWarningEnabled = approachWarningEnabled }
    }

    let camera: CameraController
    private var cancellables = Set<AnyCancellable>()
    private let screenLockObserver = ScreenLockObserver()
    /// Only true while monitoring was auto-paused for a lock *we* triggered,
    /// so unlocking doesn't turn monitoring on if the user had it off already.
    private var monitoringPausedByLock = false

    init() {
        camera = CameraController(settings: DetectionSettings.preset(.medium))

        camera.stateMachine.onStateChange = { [weak self] state in
            DispatchQueue.main.async { self?.currentState = state }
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
        case .approaching: return "exclamationmark.triangle"
        case .pulling: return "exclamationmark.octagon.fill"
        }
    }

    func toggleMonitoring() {
        isMonitoring.toggle()
        camera.setMonitoring(isMonitoring)
    }
}
