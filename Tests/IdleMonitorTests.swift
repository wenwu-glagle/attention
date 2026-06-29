import XCTest
@testable import Attention

final class IdleMonitorTests: XCTestCase {

    // displaySleepSeconds = 300 (5 min), sleepLeadTime = 20 -> threshold 300, lead at 280.

    func test_idleWellBelowLead_emitsNothing() {
        let events = IdleMonitor.evaluate(
            idleSeconds: 100, displaySleepSeconds: 300, timing: .default)
        XCTAssertTrue(events.isEmpty)
    }

    func test_idleWithinLead_emitsApproachingSleep() {
        let events = IdleMonitor.evaluate(
            idleSeconds: 285, displaySleepSeconds: 300, timing: .default)
        XCTAssertEqual(events, [.approachingSleep])
    }

    func test_idleAtOrBeyondThreshold_emitsSleepReached() {
        let events = IdleMonitor.evaluate(
            idleSeconds: 300, displaySleepSeconds: 300, timing: .default)
        XCTAssertEqual(events, [.sleepReached])
    }

    func test_idleBeyondThreshold_emitsSleepReached() {
        let events = IdleMonitor.evaluate(
            idleSeconds: 400, displaySleepSeconds: 300, timing: .default)
        XCTAssertEqual(events, [.sleepReached])
    }

    func test_displaySleepZero_emitsDisplaySleepDisabled() {
        let events = IdleMonitor.evaluate(
            idleSeconds: 999, displaySleepSeconds: 0, timing: .default)
        XCTAssertEqual(events, [.displaySleepDisabled])
    }

    func test_idleZero_emitsInputResumed() {
        let events = IdleMonitor.evaluate(
            idleSeconds: 0, displaySleepSeconds: 300, timing: .default)
        XCTAssertEqual(events, [.inputResumed])
    }

    // MARK: - Adaptive poll interval

    func test_pollInterval_farFromEdge_usesLongInterval() {
        // displaySleep=300, lead=280, shortWindow=40 -> long until idle>=240.
        let interval = IdleMonitor.nextPollInterval(
            idleSeconds: 100, displaySleepSeconds: 300, timing: .default)
        XCTAssertEqual(interval, Timing.default.longPollInterval) // 30
    }

    func test_pollInterval_nearEdge_usesShortInterval() {
        // idle within the short window of the lead (>= 240) -> short interval.
        let interval = IdleMonitor.nextPollInterval(
            idleSeconds: 250, displaySleepSeconds: 300, timing: .default)
        XCTAssertEqual(interval, Timing.default.idlePollInterval) // 5
    }

    func test_pollInterval_atEdge_usesShortInterval() {
        let interval = IdleMonitor.nextPollInterval(
            idleSeconds: 290, displaySleepSeconds: 300, timing: .default)
        XCTAssertEqual(interval, Timing.default.idlePollInterval)
    }

    func test_pollInterval_displaySleepDisabled_usesLongInterval() {
        let interval = IdleMonitor.nextPollInterval(
            idleSeconds: 999, displaySleepSeconds: 0, timing: .default)
        XCTAssertEqual(interval, Timing.default.longPollInterval)
    }
}
