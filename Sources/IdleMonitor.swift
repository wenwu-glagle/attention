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

    /// Adaptive poll interval: poll slowly when idle is far from the sleep
    /// edge (no need for a quick reaction), and quickly once it gets within
    /// the lead window so the edge is caught promptly. Returns seconds.
    /// When display-sleep is disabled (0), polling is moot — return the long
    /// interval; the coordinator stays paused regardless.
    static func nextPollInterval(
        idleSeconds: TimeInterval,
        displaySleepSeconds: TimeInterval,
        timing: Timing
    ) -> TimeInterval {
        if displaySleepSeconds <= 0 { return timing.longPollInterval }
        let lead = displaySleepSeconds - timing.sleepLeadTime
        // Use the short interval once idle is within twice the lead time of
        // the threshold, so we never miss the edge by more than a poll.
        let shortWindow = max(timing.sleepLeadTime * 2, timing.idlePollInterval)
        return idleSeconds >= (lead > shortWindow ? lead - shortWindow : 0)
            ? timing.idlePollInterval
            : timing.longPollInterval
    }
}
