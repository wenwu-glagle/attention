import Foundation
import os

/// Owns the idle poll, timers, and routes events through the state machine to
/// the collaborators. `process(idleSeconds:)` is the testable entry point;
/// `start()`/`stop()` attach a real poll timer.
final class AppCoordinator {

    let clock: IdleClock
    let sleepController: SleepController
    let presence: PresenceDetecting
    var displaySleepSeconds: TimeInterval
    let timing: Timing

    private(set) var state: AppState = .active
    var stateChanged: ((AppState) -> Void)?

    private var pollTimer: DispatchSourceTimer?
    private var reassessTimer: DispatchSourceTimer?
    private var graceTimer: DispatchSourceTimer?
    private var checkInFlight = false

    init(clock: IdleClock, asserter: Asserter, presence: PresenceDetecting,
         displaySleepSeconds: TimeInterval, timing: Timing = .default) {
        self.clock = clock
        self.sleepController = SleepController(asserter: asserter)
        self.presence = presence
        self.displaySleepSeconds = displaySleepSeconds
        self.timing = timing
        // Start active: assume present, hold the assertion.
        applyAssertion(for: state)
    }

    // MARK: - Lifecycle

    func start() {
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now() + timing.idlePollInterval,
                       repeating: timing.idlePollInterval)
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        pollTimer = timer
    }

    func stop() {
        pollTimer?.cancel(); pollTimer = nil
        cancelTimers()
        sleepController.setHeld(false)
    }

    private func tick() {
        let idle = clock.secondsSinceLastInput()
        process(idleSeconds: idle)
    }

    // MARK: - Routing (testable)

    /// Evaluate current idle time and feed resulting events to the state machine.
    func process(idleSeconds: TimeInterval) {
        let events = IdleMonitor.evaluate(
            idleSeconds: idleSeconds,
            displaySleepSeconds: displaySleepSeconds,
            timing: timing
        )
        for event in events {
            apply(event)
        }
    }

    private func apply(_ event: AppEvent) {
        let next = StateMachine.transition(from: state, on: event)
        guard next != state else { return }
        Logger.attention.debug("\(String(describing: self.state), privacy: .public) --\(String(describing: event), privacy: .public)--> \(String(describing: next), privacy: .public)")
        state = next
        handleSideEffects(for: next, triggeredBy: event)
        applyAssertion(for: next)
        stateChanged?(next)
    }

    private func handleSideEffects(for state: AppState, triggeredBy event: AppEvent) {
        // Cancel running reassess/grace timers on any transition.
        cancelTimers()

        switch (state, event) {
        case (.checking, _):
            runCheck()
        case (.holding, _):
            scheduleReassess()
        case (.releasing, _):
            scheduleGrace()
        default:
            break
        }
    }

    // MARK: - Check

    private func runCheck() {
        guard !checkInFlight else { return }
        checkInFlight = true
        presence.check { [weak self] result in
            guard let self else { return }
            self.checkInFlight = false
            switch result {
            case .success(let face):
                self.apply(.checkResult(facePresent: face))
            case .failure:
                // Inconclusive: re-arm. Coordinator will re-check at next edge.
                self.apply(.checkFailed)
            }
        }
    }

    // MARK: - Timers (test hooks: fireGraceTimer / fireReassessTimer)

    private func scheduleReassess() {
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + timing.reassessInterval)
        timer.setEventHandler { [weak self] in self?.apply(.reassessElapsed) }
        timer.resume()
        reassessTimer = timer
    }

    private func scheduleGrace() {
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + timing.noFaceGrace)
        timer.setEventHandler { [weak self] in self?.apply(.graceElapsed) }
        timer.resume()
        graceTimer = timer
    }

    /// Test hook: fire the grace timer immediately.
    func fireGraceTimer() { apply(.graceElapsed) }
    /// Test hook: fire the reassess timer immediately.
    func fireReassessTimer() { apply(.reassessElapsed) }

    private func cancelTimers() {
        reassessTimer?.cancel(); reassessTimer = nil
        graceTimer?.cancel(); graceTimer = nil
    }

    // MARK: - Assertion

    private func applyAssertion(for state: AppState) {
        sleepController.setHeld(state.holdsAssertion)
    }

    // MARK: - Display sleep (menu/test hooks)

    /// Test/menu hook: force a check by pretending idle reached the threshold.
    func displaySleepSecondsForcedCheck() -> TimeInterval {
        return max(displaySleepSeconds, 1)
    }

    /// Re-read pmset displaysleep and update the cached value.
    func refreshDisplaySleep() {
        PowerManager.displaySleepSeconds { [weak self] seconds in
            DispatchQueue.main.async {
                self?.displaySleepSeconds = seconds
                Logger.attention.info("Display sleep updated to \(seconds, privacy: .public)s")
            }
        }
    }
}
