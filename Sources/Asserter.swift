import Foundation
import IOKit.pwr_mgt

/// Opaque handle to a held power assertion. Released when discarded.
struct AssertionHandle: Equatable {
    let id: IOReturn  // the assertion ID returned by IOKit (or a mock token)
}

/// Abstracts IOKit power assertions so SleepController is unit-testable.
protocol Asserter {
    func create() throws -> AssertionHandle
    func release(_ handle: AssertionHandle)
}

/// Real IOKit implementation. Creates a PreventUserIdleDisplaySleep assertion,
/// which keeps the *display* awake (no screen dim/sleep) — and, because the
/// system can't idle-sleep while the display is forced on, also prevents idle
/// system sleep. This matches the app's purpose ("don't dim while the user is
/// present"). The previous PreventUserIdleSystemSleep only blocked system
/// sleep, leaving display sleep free to dim/blank the screen anyway.
final class IOKitAsserter: Asserter {
    private let assertionType: String = kIOPMAssertionTypePreventUserIdleDisplaySleep

    func create() throws -> AssertionHandle {
        var assertionID: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithName(
            assertionType as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "Attention: user present" as CFString,
            &assertionID
        )
        guard result == kIOReturnSuccess else {
            throw NSError(domain: "IOKitAsserter", code: Int(result),
                          userInfo: [NSLocalizedDescriptionKey: "IOPMAssertionCreate failed: \(result)"])
        }
        return AssertionHandle(id: IOReturn(assertionID))
    }

    func release(_ handle: AssertionHandle) {
        IOPMAssertionRelease(IOPMAssertionID(handle.id))
    }
}
