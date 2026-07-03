import Foundation

/// Pure state-transition logic. No I/O, no timers. The coordinator feeds events
/// and applies the returned state (plus side effects).
enum StateMachine {
    static func transition(from state: AppState, on event: AppEvent) -> AppState {
        switch (state, event) {
        // Global: display sleep disabled (never sleep) -> paused everywhere.
        case (_, .displaySleepDisabled):
            return .paused
        case (.paused, .displaySleepEnabled):
            return .active

        // Manual checking toggle. Disabling works from any active state and
        // stops detection (the coordinator also stops the idle poll); re-enabling
        // returns to .active (present-assumed) and restarts the poll.
        case (.disabled, .checkEnabled):
            return .active

        // Camera availability.
        case (.active, .cameraUnavailable), (.arming, .cameraUnavailable),
             (.checking, .cameraUnavailable), (.holding, .cameraUnavailable), (.releasing, .cameraUnavailable):
            return .inputOnly
        case (.inputOnly, .cameraBecameAvailable):
            return .active

        // Input always returns to active (user wins, cancels any in-flight check).
        case (.arming, .inputResumed), (.checking, .inputResumed),
             (.holding, .inputResumed), (.releasing, .inputResumed), (.idle, .inputResumed):
            return .active
        case (.active, .inputResumed):
            return .active

        // Arming -> Checking at the sleep edge.
        case (.active, .approachingSleep), (.idle, .approachingSleep):
            return .arming
        case (.arming, .sleepReached):
            return .checking
        // A skipped idle poll / wake-from-sleep can jump straight to the threshold
        // while still active (missed the lead window): check immediately rather
        // than staying active and skipping presence detection.
        case (.active, .sleepReached):
            return .checking

        // Checking results.
        case (.checking, .checkResult(let face)):
            return face ? .holding : .releasing
        case (.checking, .checkFailed):
            return .arming   // inconclusive; coordinator re-arms at next edge

        // Holding: re-check after reassessInterval.
        case (.holding, .reassessElapsed):
            return .checking

        // "Run check now" (⌘R): force a check from any state where the camera
        // can run. No-op arms below cover the pointless/harmful cases (already
        // checking, camera off, disabled, display off, never-sleep).
        case (.active, .forceCheck), (.arming, .forceCheck),
             (.holding, .forceCheck), (.releasing, .forceCheck),
             (.idle, .forceCheck):
            return .checking

        // Releasing: grace period, or a face arrives mid-grace.
        case (.releasing, .graceElapsed):
            return .idle
        case (.releasing, .checkResult(let face)):
            return face ? .holding : .releasing

        // Input-only (camera unavailable): release at the sleep edge.
        case (.inputOnly, .sleepReached):
            return .idle

        // Manual toggle off: from any state, stop checking.
        case (_, .checkDisabled):
            return .disabled

        // Display slept (lid close / display-sleep fired). Stop checking and
        // release the assertion — the screen is already off, so polling or
        // opening the camera is pointless (the camera is covered on lid close
        // anyway). Don't override a user-initiated .disabled.
        case (_, .screenSlept) where state != .disabled:
            return .screenOff
        case (.screenOff, .screenWoke):
            return .active

        // No defined transition: stay put (defensive).
        default:
            return state
        }
    }
}
