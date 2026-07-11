import Combine
import SwiftUI

final class AppState: ObservableObject {
    @Published var isMonitoring = false
    @Published var currentState: GuardState = .idle
    @Published var cameraDenied = false
    @Published var sensitivity: Sensitivity = .medium {
        didSet { camera.stateMachine.settings = DetectionSettings.preset(sensitivity) }
    }

    let camera: CameraController
    private var cancellables = Set<AnyCancellable>()

    init() {
        camera = CameraController(settings: DetectionSettings.preset(.medium))

        camera.stateMachine.onStateChange = { [weak self] state in
            DispatchQueue.main.async { self?.currentState = state }
        }

        camera.$authorizationDenied
            .receive(on: DispatchQueue.main)
            .sink { [weak self] denied in self?.cameraDenied = denied }
            .store(in: &cancellables)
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
        if isMonitoring {
            camera.stop()
            isMonitoring = false
        } else {
            camera.start()
            isMonitoring = true
        }
    }
}
