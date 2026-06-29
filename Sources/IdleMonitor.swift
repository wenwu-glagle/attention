import Foundation

/// Pure idle-time evaluation. Given the current idle time and the display-sleep
/// threshold, returns the events the coordinator should feed to the state machine.
/// Stateless: the coordinator calls this each poll.
enum IdleMonitor {

    static func evaluate(
        idleSeconds: TimeInterval,
        displaySleepSeconds: TimeInterval,
        timing: Timing
    ) -> [AppEvent] {
        // displaysleep = 0 means "never sleep" -> app is a no-op.
        if displaySleepSeconds <= 0 {
            return [.displaySleepDisabled]
        }

        // Fresh input -> user resumed.
        if idleSeconds < timing.idlePollInterval {
            return [.inputResumed]
        }

        let threshold = displaySleepSeconds
        let lead = threshold - timing.sleepLeadTime

        if idleSeconds >= threshold {
            return [.sleepReached]
        }
        if idleSeconds >= lead {
            return [.approachingSleep]
        }
        return []
    }
}
