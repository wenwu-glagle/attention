import Foundation
import Combine

/// Observable status for the menu UI. Mirrors coordinator state + last check info.
final class StatusPublisher: ObservableObject {
    @Published var state: AppState = .active
    @Published var lastCheckFaceDetected: Bool?
    @Published var lastCheckDate: Date?

    func update(state: AppState) {
        self.state = state
    }

    func recordCheck(faceDetected: Bool) {
        lastCheckFaceDetected = faceDetected
        lastCheckDate = Date()
    }
}
