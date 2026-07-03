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
        func check(completion: @escaping (Result<Bool, Error>) -> Void) {
            checkCount += 1
            completion(nextResult)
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
}
