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

    func test_noFace_releasesAfterGrace() {
        let (coordinator, _, asserter, presence) = makeCoordinator()
        presence.nextResult = .success(false)
        coordinator.process(idleSeconds: 0)
        coordinator.process(idleSeconds: 300)      // -> releasing (still held during grace)
        XCTAssertTrue(asserter.held)
        coordinator.fireGraceTimer()
        XCTAssertFalse(asserter.held)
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
}
