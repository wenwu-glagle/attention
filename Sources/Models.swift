import Foundation

/// All states the attention coordinator can be in.
enum AppState: Equatable {
    case active      // user inputting; assertion held; no camera
    case arming      // idle approaching sleep; about to check
    case checking    // camera on, one frame + Vision detect
    case holding     // face detected; assertion held; awaiting re-evaluation
    case releasing   // no face; grace period before releasing assertion
    case idle        // no assertion; system may sleep
    case inputOnly   // camera unavailable; hold assertion on input, release on idle
    case paused      // displaysleep=0 (never sleep); app is a no-op
    case disabled    // user manually turned checking off; no poll, no camera, system sleeps normally
    case screenOff   // display is asleep (lid closed / display sleep fired): no poll, no camera

    /// Whether the IOKit power assertion should be held in this state.
    var holdsAssertion: Bool {
        switch self {
        case .active, .arming, .checking, .holding, .releasing, .inputOnly:
            return true
        case .idle, .paused, .disabled, .screenOff:
            return false
        }
    }

    /// Localized human-readable title, shared by the right-click menu and the
    /// panel header.
    var localizedTitle: String {
        switch self {
        case .active: return NSLocalizedString("state.active", comment: "")
        case .arming: return NSLocalizedString("state.arming", comment: "")
        case .checking: return NSLocalizedString("state.checking", comment: "")
        case .holding: return NSLocalizedString("state.holding", comment: "")
        case .releasing: return NSLocalizedString("state.releasing", comment: "")
        case .idle: return NSLocalizedString("state.idle", comment: "")
        case .inputOnly: return NSLocalizedString("state.inputOnly", comment: "")
        case .paused: return NSLocalizedString("state.paused", comment: "")
        case .disabled: return NSLocalizedString("state.disabled", comment: "")
        case .screenOff: return NSLocalizedString("state.screenOff", comment: "")
        }
    }
}

/// Events fed to the state machine by the coordinator (timers, idle poll, check results).
enum AppEvent: Equatable {
    case inputResumed
    case approachingSleep   // idle within sleepLeadTime of the display-sleep threshold
    case sleepReached       // idle reached the display-sleep threshold
    case checkResult(facePresent: Bool)
    case checkFailed        // camera error / timeout; inconclusive
    case reassessElapsed    // reassessInterval fired (re-check after a held face)
    case graceElapsed       // noFaceGrace fired (release assertion)
    case forceCheck         // user clicked "Run check now": force .checking from any pollable state
    case cameraUnavailable
    case cameraBecameAvailable
    case displaySleepDisabled   // displaysleep=0 detected
    case displaySleepEnabled    // displaysleep became >0 again
    case checkDisabled          // user turned checking off
    case checkEnabled           // user turned checking back on
    case screenSlept            // display went to sleep (lid close / display sleep fired)
    case screenWoke             // display woke up
}

/// Configurable timing constants. All in seconds.
struct Timing {
    var idlePollInterval: TimeInterval = 5      // short interval: near the sleep edge
    var longPollInterval: TimeInterval = 30     // long interval: far from the edge
    var sleepLeadTime: TimeInterval = 20
    var reassessInterval: TimeInterval = 120
    var noFaceGrace: TimeInterval = 0       // no grace: release immediately so the system can sleep

    static let `default` = Timing()
}

/// Outcome of a single presence check. Shared with the UI (does not depend on
/// AppKit), so the coordinator can report check completion for all three cases
/// — including failures, which otherwise never reach .holding/.releasing.
enum CheckOutcome: Equatable {
    case faceDetected
    case noFace
    case inconclusive   // check ran but failed/timed out
}
