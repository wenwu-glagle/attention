import Foundation
import Combine

/// Observable status for the menu UI. Mirrors coordinator state + last check info.
final class StatusPublisher: ObservableObject {
    @Published var state: AppState = .active
    @Published var lastCheckOutcome: CheckOutcome?
    @Published var lastCheckDate: Date?

    func update(state: AppState) {
        self.state = state
    }

    func recordCheck(_ outcome: CheckOutcome) {
        lastCheckOutcome = outcome
        lastCheckDate = Date()
    }
}
