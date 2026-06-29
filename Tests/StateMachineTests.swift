import XCTest
@testable import Attention

final class StateMachineTests: XCTestCase {

    func test_active_approachingSleep_arms() {
        XCTAssertEqual(.arming, StateMachine.transition(from: .active, on: .approachingSleep))
    }

    func test_arming_sleepReached_checks() {
        XCTAssertEqual(.checking, StateMachine.transition(from: .arming, on: .sleepReached))
    }

    func test_active_sleepReached_checks() {
        XCTAssertEqual(.checking, StateMachine.transition(from: .active, on: .sleepReached))
    }

    func test_checking_face_holds() {
        XCTAssertEqual(.holding, StateMachine.transition(from: .checking, on: .checkResult(facePresent: true)))
    }

    func test_checking_noFace_releases() {
        XCTAssertEqual(.releasing, StateMachine.transition(from: .checking, on: .checkResult(facePresent: false)))
    }

    func test_checking_inputResumed_returnsToActive() {
        XCTAssertEqual(.active, StateMachine.transition(from: .checking, on: .inputResumed))
    }

    func test_checking_checkFailed_reArms() {
        XCTAssertEqual(.arming, StateMachine.transition(from: .checking, on: .checkFailed))
    }

    func test_holding_reassessElapsed_rechecks() {
        XCTAssertEqual(.checking, StateMachine.transition(from: .holding, on: .reassessElapsed))
    }

    func test_holding_inputResumed_active() {
        XCTAssertEqual(.active, StateMachine.transition(from: .holding, on: .inputResumed))
    }

    func test_releasing_graceElapsed_idle() {
        XCTAssertEqual(.idle, StateMachine.transition(from: .releasing, on: .graceElapsed))
    }

    func test_releasing_faceDuringGrace_holds() {
        XCTAssertEqual(.holding, StateMachine.transition(from: .releasing, on: .checkResult(facePresent: true)))
    }

    func test_idle_approachingSleep_arms() {
        XCTAssertEqual(.arming, StateMachine.transition(from: .idle, on: .approachingSleep))
    }

    func test_idle_inputResumed_active() {
        XCTAssertEqual(.active, StateMachine.transition(from: .idle, on: .inputResumed))
    }

    func test_inputOnly_sleepReached_idle() {
        XCTAssertEqual(.idle, StateMachine.transition(from: .inputOnly, on: .sleepReached))
    }

    func test_inputOnly_cameraBecameAvailable_active() {
        XCTAssertEqual(.active, StateMachine.transition(from: .inputOnly, on: .cameraBecameAvailable))
    }

    func test_active_cameraUnavailable_inputOnly() {
        XCTAssertEqual(.inputOnly, StateMachine.transition(from: .active, on: .cameraUnavailable))
    }

    func test_anyState_displaySleepDisabled_paused() {
        for state in [AppState.active, .arming, .checking, .holding, .releasing, .idle, .inputOnly] {
            XCTAssertEqual(.paused, StateMachine.transition(from: state, on: .displaySleepDisabled), "failed for \(state)")
        }
    }

    func test_paused_displaySleepEnabled_active() {
        XCTAssertEqual(.active, StateMachine.transition(from: .paused, on: .displaySleepEnabled))
    }

    func test_holdsAssertion_contract() {
        XCTAssertTrue(AppState.active.holdsAssertion)
        XCTAssertTrue(AppState.holding.holdsAssertion)
        XCTAssertTrue(AppState.releasing.holdsAssertion)
        XCTAssertTrue(AppState.inputOnly.holdsAssertion)
        XCTAssertFalse(AppState.idle.holdsAssertion)
        XCTAssertFalse(AppState.paused.holdsAssertion)
    }

    func test_holding_cameraUnavailable_inputOnly() {
        XCTAssertEqual(.inputOnly, StateMachine.transition(from: .holding, on: .cameraUnavailable))
    }

    func test_releasing_cameraUnavailable_inputOnly() {
        XCTAssertEqual(.inputOnly, StateMachine.transition(from: .releasing, on: .cameraUnavailable))
    }

    func test_idle_cameraUnavailable_staysIdle() {
        XCTAssertEqual(.idle, StateMachine.transition(from: .idle, on: .cameraUnavailable))
    }

    func test_paused_cameraUnavailable_staysPaused() {
        XCTAssertEqual(.paused, StateMachine.transition(from: .paused, on: .cameraUnavailable))
    }
}
