import Foundation
import Combine

/// Observable status for the panel UI. Mirrors coordinator state + last check
/// info + the values the panel displays. All mutations happen on the main
/// thread (the MenuBarController hops coordinator callbacks there).
final class StatusPublisher: ObservableObject {
    @Published var state: AppState = .active
    @Published var lastCheckOutcome: CheckOutcome?
    @Published var lastCheckDate: Date?
    /// Cached display-sleep timeout (seconds; 0 = never sleep) for the
    /// countdown row. Synced from the coordinator on every state change.
    @Published var displaySleepSeconds: TimeInterval = 300
    /// Today's interception count, pushed from the coordinator's `intercepted`
    /// callback so an open panel updates live.
    @Published var interceptionCount: Int = 0
    /// When the current .holding stretch began (set on each entry into
    /// .holding, cleared on leaving), so the panel can show time-until-recheck.
    @Published private(set) var holdingSince: Date?

    func update(state: AppState) {
        if state == .holding && self.state != .holding {
            holdingSince = Date()
        } else if state != .holding {
            holdingSince = nil
        }
        self.state = state
    }

    func recordCheck(_ outcome: CheckOutcome) {
        lastCheckOutcome = outcome
        lastCheckDate = Date()
    }
}
