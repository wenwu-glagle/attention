import XCTest
@testable import Attention

final class AppCoordinatorTests: XCTestCase {

    final class MockClock: IdleClock {
        var seconds: TimeInterval = 0
        func secondsSinceLastInput() -> TimeInterval { seconds }
    }
    final class MockAsserter: Asserter {
        var held = false
        func create() throws -> AssertionHandle { held = true; return AssertionHandle(id: 0) }
        func release(_ handle: AssertionHandle) { held = false }
    }
    final class MockPresence: PresenceDetecting {
        var nextResult: Result<Bool, Error> = .success(true)
        var checkCount = 0
        var cancelCount = 0
        /// When true, `check` records the completion instead of firing it, so a
        /// test can simulate an in-flight (unclosed) camera check and then verify
        /// that `cancel()` is invoked on .screenOff / .disabled.
        var holdCompletions = false
        private(set) var heldCompletions: [(Result<Bool, Error>) -> Void] = []

        func check(completion: @escaping (Result<Bool, Error>) -> Void) {
            checkCount += 1
            if holdCompletions {
                heldCompletions.append(completion)
            } else {
                completion(nextResult)
            }
        }

        func cancel() {
            cancelCount += 1
        }
    }

    func makeCoordinator(displaySleep: TimeInterval = 300) -> (AppCoordinator, MockClock, MockAsserter, MockPresence) {
        let clock = MockClock()
        let asserter = MockAsserter()
        let presence = MockPresence()
        let coordinator = AppCoordinator(
            clock: clock,
            asserter: asserter,
            presence: presence,
            displaySleepSeconds: displaySleep,
            timing: .default
        )
        return (coordinator, clock, asserter, presence)
    }

    func test_activeInput_holdsAssertion() {
        let (coordinator, _, asserter, _) = makeCoordinator()
        coordinator.process(idleSeconds: 0)
        XCTAssertTrue(asserter.held)
    }

    func test_idleReached_triggersCheck() {
        let (coordinator, _, _, presence) = makeCoordinator()
        coordinator.process(idleSeconds: 0)        // active
        coordinator.process(idleSeconds: 300)      // sleepReached -> checking
        XCTAssertEqual(presence.checkCount, 1)
    }

    func test_faceDetected_staysHeld() {
        let (coordinator, _, asserter, presence) = makeCoordinator()
        presence.nextResult = .success(true)
        coordinator.process(idleSeconds: 0)
        coordinator.process(idleSeconds: 300)
        XCTAssertTrue(asserter.held)
    }

    func test_noFace_releasesAssertion() {
        let (coordinator, _, asserter, presence) = makeCoordinator()
        presence.nextResult = .success(false)
        coordinator.process(idleSeconds: 0)
        coordinator.process(idleSeconds: 300)      // -> releasing (assertion still held this instant)
        XCTAssertTrue(asserter.held)
        // With noFaceGrace = 0 the coordinator auto-fires graceElapsed; the test
        // hook fires it synchronously to verify the release.
        coordinator.fireGraceTimer()
        XCTAssertFalse(asserter.held)              // -> idle: assertion released, system may sleep
    }

    func test_inputDuringIdle_releasesBackToActive() {
        let (coordinator, _, asserter, _) = makeCoordinator()
        coordinator.process(idleSeconds: 0)
        coordinator.process(idleSeconds: 300)      // -> checking/releasing path
        coordinator.process(idleSeconds: 0)        // inputResumed -> active
        XCTAssertTrue(asserter.held)
    }

    func test_displaySleepZero_isPaused_noAssertion() {
        let (coordinator, _, asserter, presence) = makeCoordinator(displaySleep: 0)
        coordinator.process(idleSeconds: 999)
        XCTAssertFalse(asserter.held)
        XCTAssertEqual(presence.checkCount, 0)
    }

    func test_cameraDenied_degradesToInputOnly() {
        let (coordinator, _, asserter, presence) = makeCoordinator()
        presence.nextResult = .failure(PresenceChecker.Error.authorizationDenied)
        coordinator.process(idleSeconds: 0)        // active
        coordinator.process(idleSeconds: 300)      // sleepReached -> checking -> runCheck -> denied -> cameraUnavailable -> inputOnly
        XCTAssertEqual(coordinator.state, .inputOnly)
        XCTAssertTrue(asserter.held)  // inputOnly holds the assertion (release on sleepReached)
    }

    func test_holding_reassess_rechecks() {
        let (coordinator, _, _, presence) = makeCoordinator()
        presence.nextResult = .success(true)
        coordinator.process(idleSeconds: 0)        // active
        coordinator.process(idleSeconds: 300)      // -> checking -> face -> holding (checkCount 1)
        coordinator.fireReassessTimer()            // reassessElapsed -> checking -> runCheck -> face -> holding (checkCount 2)
        XCTAssertEqual(presence.checkCount, 2)
        XCTAssertEqual(coordinator.state, .holding)
    }

    func test_sleepReached_faceDetected_firesIntercepted() {
        let (coordinator, _, _, presence) = makeCoordinator()
        var interceptions = 0
        coordinator.intercepted = { interceptions += 1 }
        presence.nextResult = .success(true)

        coordinator.process(idleSeconds: 0)        // active
        coordinator.process(idleSeconds: 300)      // sleepReached -> checking -> face -> holding

        XCTAssertEqual(interceptions, 1)
    }

    func test_reassess_faceDetected_doesNotFireIntercepted() {
        let (coordinator, _, _, presence) = makeCoordinator()
        var interceptions = 0
        coordinator.intercepted = { interceptions += 1 }
        presence.nextResult = .success(true)

        coordinator.process(idleSeconds: 0)        // active
        coordinator.process(idleSeconds: 300)      // -> holding (1 interception)
        coordinator.fireReassessTimer()            // reassessElapsed -> checking -> face -> holding

        XCTAssertEqual(interceptions, 1)           // reassess does not count again
    }

    func test_twoSleepEdges_fireInterceptedTwice() {
        let (coordinator, clock, _, presence) = makeCoordinator()
        var interceptions = 0
        coordinator.intercepted = { interceptions += 1 }
        presence.nextResult = .success(true)

        coordinator.process(idleSeconds: 0)        // active
        coordinator.process(idleSeconds: 300)      // sleep edge 1 -> holding
        coordinator.process(idleSeconds: 0)        // inputResumed -> active
        coordinator.process(idleSeconds: 300)      // sleep edge 2 -> holding

        XCTAssertEqual(interceptions, 2)
        _ = clock
    }

    func test_sleepReached_noFace_doesNotFireIntercepted() {
        let (coordinator, _, _, presence) = makeCoordinator()
        var interceptions = 0
        coordinator.intercepted = { interceptions += 1 }
        presence.nextResult = .success(false)      // no face -> releasing -> idle

        coordinator.process(idleSeconds: 0)        // active
        coordinator.process(idleSeconds: 300)      // sleepReached -> checking -> no face

        XCTAssertEqual(interceptions, 0)
    }

    func test_failedCheck_reportsInconclusive() {
        // A transient failure (timeout/capture) should still report a completed
        // check as .inconclusive, so the UI's "Last check" updates — previously
        // failures went .checkFailed -> .arming and were never recorded.
        let (coordinator, _, _, presence) = makeCoordinator()
        var reported: CheckOutcome?
        coordinator.checkCompleted = { reported = $0 }

        presence.nextResult = .failure(PresenceChecker.Error.timeout)
        coordinator.process(idleSeconds: 0)
        coordinator.process(idleSeconds: 300)      // -> checking -> runCheck -> timeout -> inconclusive

        XCTAssertEqual(reported, .inconclusive)
    }

    func test_successfulCheck_reportsFaceOrNoFace() {
        let (coordinator, _, _, presence) = makeCoordinator()
        var reported: CheckOutcome?
        coordinator.checkCompleted = { reported = $0 }

        presence.nextResult = .success(true)
        coordinator.process(idleSeconds: 0)
        coordinator.process(idleSeconds: 300)      // -> face
        XCTAssertEqual(reported, .faceDetected)

        presence.nextResult = .success(false)
        coordinator.fireReassessTimer()            // holding -> checking -> no face
        XCTAssertEqual(reported, .noFace)
    }

    func test_disabling_releasesAssertion_andStopsChecks() {
        let (coordinator, _, asserter, presence) = makeCoordinator()
        coordinator.process(idleSeconds: 0)        // active (held)
        XCTAssertTrue(asserter.held)

        coordinator.setCheckingEnabled(false)      // -> disabled

        XCTAssertEqual(coordinator.state, .disabled)
        XCTAssertFalse(asserter.held)              // assertion released: system sleeps normally

        // While disabled, an idle edge must NOT trigger a check (poll is stopped).
        let checksBefore = presence.checkCount
        coordinator.process(idleSeconds: 300)
        XCTAssertEqual(presence.checkCount, checksBefore)
    }

    func test_reenabling_returnsToActive_andResumesChecks() {
        let (coordinator, _, _, presence) = makeCoordinator()
        coordinator.setCheckingEnabled(false)      // disabled
        XCTAssertEqual(coordinator.state, .disabled)

        coordinator.setCheckingEnabled(true)       // -> active
        XCTAssertEqual(coordinator.state, .active)

        // Poll resumed: an idle edge now triggers a check again.
        coordinator.process(idleSeconds: 300)      // sleepReached -> checking -> runCheck
        XCTAssertEqual(presence.checkCount, 1)
    }

    func test_screenSleep_stopsChecks_andReleasesAssertion() {
        let (coordinator, _, asserter, presence) = makeCoordinator()
        coordinator.process(idleSeconds: 0)        // active (held)
        XCTAssertTrue(asserter.held)

        coordinator.setScreenAwake(false)          // display slept -> screenOff

        XCTAssertEqual(coordinator.state, .screenOff)
        XCTAssertFalse(asserter.held)              // assertion released

        // While the screen is off, an idle edge must NOT trigger a check.
        let checksBefore = presence.checkCount
        coordinator.process(idleSeconds: 300)
        XCTAssertEqual(presence.checkCount, checksBefore)
    }

    func test_screenWake_resumesChecks() {
        let (coordinator, _, _, presence) = makeCoordinator()
        coordinator.setScreenAwake(false)          // screenOff
        XCTAssertEqual(coordinator.state, .screenOff)

        coordinator.setScreenAwake(true)           // -> active
        XCTAssertEqual(coordinator.state, .active)

        // Poll resumed: an idle edge now triggers a check again.
        coordinator.process(idleSeconds: 300)
        XCTAssertEqual(presence.checkCount, 1)
    }

    func test_screenSleep_doesNotOverrideDisabled() {
        let (coordinator, _, _, _) = makeCoordinator()
        coordinator.setCheckingEnabled(false)      // disabled
        coordinator.setScreenAwake(false)          // screen sleeps while disabled
        XCTAssertEqual(coordinator.state, .disabled) // still disabled, not screenOff
    }

    // MARK: - Run check now (forceCheck)

    // The bug: a first check that found a face leaves the coordinator in
    // .holding. Clicking "Run check now" a second time then did nothing.
    func test_runCheckNow_fromHolding_runsAnotherCheck() {
        let (coordinator, _, _, presence) = makeCoordinator()
        presence.nextResult = .success(true)
        coordinator.process(idleSeconds: 0)        // active
        coordinator.process(idleSeconds: 300)      // -> checking -> face -> holding (checkCount 1)
        XCTAssertEqual(coordinator.state, .holding)

        coordinator.forceCheck()                   // "Run check now" from .holding

        XCTAssertEqual(presence.checkCount, 2)     // a second check actually ran
    }

    // A forced check is NOT a sleep-edge check, so it must not count as an
    // interception even when it finds a face from .holding.
    func test_runCheckNow_doesNotFireIntercepted() {
        let (coordinator, _, _, presence) = makeCoordinator()
        var interceptions = 0
        coordinator.intercepted = { interceptions += 1 }
        presence.nextResult = .success(true)

        coordinator.process(idleSeconds: 0)
        coordinator.process(idleSeconds: 300)      // sleep edge -> holding (1 interception)
        coordinator.forceCheck()                   // forced re-check from holding -> face -> holding

        XCTAssertEqual(interceptions, 1)           // forced check does not count again
    }

    // "Run check now" must be inert while checking is disabled.
    func test_runCheckNow_whileDisabled_doesNothing() {
        let (coordinator, _, _, presence) = makeCoordinator()
        coordinator.setCheckingEnabled(false)
        let before = presence.checkCount

        coordinator.forceCheck()

        XCTAssertEqual(presence.checkCount, before)
        XCTAssertEqual(coordinator.state, .disabled)
    }

    // And inert when the camera is unavailable (inputOnly).
    func test_runCheckNow_whileCameraUnavailable_doesNothing() {
        let (coordinator, _, _, presence) = makeCoordinator()
        presence.nextResult = .failure(PresenceChecker.Error.authorizationDenied)
        coordinator.process(idleSeconds: 0)
        coordinator.process(idleSeconds: 300)      // -> checking -> denied -> inputOnly
        XCTAssertEqual(coordinator.state, .inputOnly)
        let before = presence.checkCount

        coordinator.forceCheck()

        XCTAssertEqual(presence.checkCount, before)
        XCTAssertEqual(coordinator.state, .inputOnly)
    }

    // MARK: - Optimization 1: camera authorization self-heal

    // The bug: once degraded to .inputOnly (camera denied), the app stayed stuck
    // until relaunch even after the user granted camera access in System Settings,
    // because nothing emitted .cameraBecameAvailable. The coordinator now re-checks
    // the authorization status on app activation and self-heals.
    func test_cameraAuthorizationGrant_selfHealsFromInputOnly() {
        let (coordinator, _, _, presence) = makeCoordinator()
        presence.nextResult = .failure(PresenceChecker.Error.authorizationDenied)
        coordinator.process(idleSeconds: 0)
        coordinator.process(idleSeconds: 300)      // -> checking -> denied -> inputOnly
        XCTAssertEqual(coordinator.state, .inputOnly)

        // User grants camera access in System Settings; app is reactivated.
        coordinator.reevaluateCameraAuthorization(.authorized)

        XCTAssertEqual(coordinator.state, .active) // self-healed, no relaunch
    }

    // Only the not-authorized -> authorized transition fires; repeated
    // activations while already authorized must be cheap no-ops.
    func test_cameraAuthorizationGrant_doesNotRefireOnRepeatedActivation() {
        let (coordinator, _, _, presence) = makeCoordinator()
        presence.nextResult = .failure(PresenceChecker.Error.authorizationDenied)
        coordinator.process(idleSeconds: 0)
        coordinator.process(idleSeconds: 300)      // -> inputOnly
        coordinator.reevaluateCameraAuthorization(.authorized)   // -> active

        // A second activation must not emit again.
        coordinator.reevaluateCameraAuthorization(.authorized)

        XCTAssertEqual(coordinator.state, .active)
    }

    // Still-denied status must not heal (no spurious .cameraBecameAvailable).
    func test_cameraAuthorizationStillDenied_doesNotHeal() {
        let (coordinator, _, _, presence) = makeCoordinator()
        presence.nextResult = .failure(PresenceChecker.Error.authorizationDenied)
        coordinator.process(idleSeconds: 0)
        coordinator.process(idleSeconds: 300)      // -> inputOnly

        coordinator.reevaluateCameraAuthorization(.denied)

        XCTAssertEqual(coordinator.state, .inputOnly)
    }

    // And a grant while NOT in .inputOnly is a no-op (no spurious transition).
    func test_cameraAuthorizationGrant_whenNotInputOnly_doesNothing() {
        let (coordinator, _, _, _) = makeCoordinator()
        // .active from the start (camera authorized): must not transition.
        coordinator.reevaluateCameraAuthorization(.authorized)
        XCTAssertEqual(coordinator.state, .active)
    }

    // MARK: - Optimization 2: cancel in-flight detection on .screenOff / .disabled

    // The bug: entering .screenOff / .disabled only stopped polling; the
    // in-flight capture kept the camera (indicator) open until its 6s timeout.
    // Now the coordinator cancels the check so the camera closes at once.
    func test_screenOff_cancelsInFlightCheck() {
        let (coordinator, _, _, presence) = makeCoordinator()
        presence.holdCompletions = true            // keep the check in flight
        coordinator.process(idleSeconds: 0)        // active
        coordinator.process(idleSeconds: 300)      // -> checking -> runCheck (held)
        XCTAssertEqual(presence.checkCount, 1)
        XCTAssertEqual(presence.cancelCount, 0)

        coordinator.setScreenAwake(false)          // -> screenOff: must cancel

        XCTAssertEqual(coordinator.state, .screenOff)
        XCTAssertEqual(presence.cancelCount, 1)
    }

    func test_disabling_cancelsInFlightCheck() {
        let (coordinator, _, _, presence) = makeCoordinator()
        presence.holdCompletions = true
        coordinator.process(idleSeconds: 0)
        coordinator.process(idleSeconds: 300)      // -> checking (held)

        coordinator.setCheckingEnabled(false)      // -> disabled: cancel camera

        XCTAssertEqual(coordinator.state, .disabled)
        XCTAssertEqual(presence.cancelCount, 1)
    }

    // cancel() is only called when a check is actually in flight.
    func test_screenOff_withoutInFlightCheck_doesNotCancel() {
        let (coordinator, _, _, presence) = makeCoordinator()
        coordinator.process(idleSeconds: 0)        // active, no check ever ran

        coordinator.setScreenAwake(false)

        XCTAssertEqual(presence.cancelCount, 0)
    }

    // After cancelling, the in-flight guard is cleared, so re-enabling later can
    // run a fresh check (the dropped completion doesn't leave it stuck).
    func test_afterCancel_subsequentCheckRunsAfterReenable() {
        let (coordinator, _, _, presence) = makeCoordinator()
        presence.holdCompletions = true
        coordinator.process(idleSeconds: 0)
        coordinator.process(idleSeconds: 300)      // -> checking (held)
        coordinator.setScreenAwake(false)          // -> screenOff, cancel
        XCTAssertEqual(presence.cancelCount, 1)

        // Re-enable and let the next check complete synchronously.
        presence.holdCompletions = false
        presence.nextResult = .success(true)
        coordinator.setScreenAwake(true)           // -> active
        coordinator.process(idleSeconds: 300)      // sleepReached -> checking -> runCheck

        XCTAssertEqual(presence.checkCount, 2)     // a fresh check actually ran
    }

    // MARK: - Optimization 3: re-evaluate immediately after refreshDisplaySleep

    // The bug: after pmset returned a new displaysleep, the coordinator only
    // updated the cache and waited for the next poll (up to 30s) to react. Now it
    // re-runs evaluation at once with the current idle time.
    func test_applyUpdatedDisplaySleep_shorterTimeout_triggersCheckImmediately() {
        let (coordinator, clock, _, presence) = makeCoordinator(displaySleep: 300)
        clock.seconds = 120                        // idle 120s: below 300, no check
        coordinator.process(idleSeconds: 0)        // active
        XCTAssertEqual(presence.checkCount, 0)

        // pmset now reports a 60s timeout; idle 120s already exceeds it.
        coordinator.applyUpdatedDisplaySleep(60)

        // Re-evaluated at once: sleepReached -> checking -> runCheck (no poll wait).
        XCTAssertEqual(presence.checkCount, 1)
    }

    func test_applyUpdatedDisplaySleep_neverSleep_goesPausedImmediately() {
        let (coordinator, clock, _, _) = makeCoordinator(displaySleep: 300)
        clock.seconds = 999
        coordinator.process(idleSeconds: 0)        // active

        // displaysleep -> 0 (never sleep): must go .paused now, not on next poll.
        coordinator.applyUpdatedDisplaySleep(0)

        XCTAssertEqual(coordinator.state, .paused)
    }

    func test_applyUpdatedDisplaySleep_reenabledFromPaused_resumesActive() {
        let (coordinator, clock, _, _) = makeCoordinator(displaySleep: 300)
        coordinator.process(idleSeconds: 0)        // active

        // displaysleep -> 0 (never sleep): paused.
        coordinator.applyUpdatedDisplaySleep(0)
        XCTAssertEqual(coordinator.state, .paused)

        // pmset reports a real timeout again (the user changed the setting in
        // System Settings, delivered by the wake-time refresh): must leave
        // .paused on its own — no manual toggle or screen sleep/wake cycle.
        clock.seconds = 0
        coordinator.applyUpdatedDisplaySleep(600)
        XCTAssertEqual(coordinator.state, .active)
    }
}
