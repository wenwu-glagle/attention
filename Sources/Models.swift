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

    /// Whether the IOKit power assertion should be held in this state.
    var holdsAssertion: Bool {
        switch self {
        case .active, .arming, .checking, .holding, .releasing, .inputOnly:
            return true
        case .idle, .paused:
            return false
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
    case cameraUnavailable
    case cameraBecameAvailable
    case displaySleepDisabled   // displaysleep=0 detected
    case displaySleepEnabled    // displaysleep became >0 again
}

/// Configurable timing constants. All in seconds.
struct Timing {
    var idlePollInterval: TimeInterval = 5
    var sleepLeadTime: TimeInterval = 20
    var reassessInterval: TimeInterval = 120
    var noFaceGrace: TimeInterval = 60

    static let `default` = Timing()
}
