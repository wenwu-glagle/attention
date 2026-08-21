import AVFoundation
import Foundation
import os

/// Owns the idle poll, timers, and routes events through the state machine to
/// the collaborators. `process(idleSeconds:)` is the testable entry point;
/// `start()`/`stop()` attach a real poll timer.
///
/// All mutable state (`state`, `checkInFlight`, the timers, `displaySleepSeconds`)
/// is touched from several queues — the idle poll on `.global(qos:.utility)`,
/// the reassess/grace timers on `.main`, presence-check completions on the
/// camera/Vision queue, and "Run check now" on `.main`. A single
/// `NSRecursiveLock` serializes every access. The lock is recursive because
/// `apply` → `handleSideEffects` → `runCheck` → (synchronous mock) completion →
/// `apply` re-enters on the same thread during tests; a non-recursive lock would
/// deadlock. The locked paths stay fully synchronous — no `async` hops — so
/// tests can assert state immediately after `process`/`fireGraceTimer` return.
final class AppCoordinator {

    let clock: IdleClock
    let sleepController: SleepController
    let presence: PresenceDetecting
    var displaySleepSeconds: TimeInterval
    let timing: Timing

    private(set) var state: AppState = .active
    var stateChanged: ((AppState) -> Void)?
    /// Fired for EVERY check completion (face / no-face / inconclusive), so the
    /// UI can record "Last check" even when a check fails and never reaches
    /// .holding/.releasing.
    var checkCompleted: ((CheckOutcome) -> Void)?
    /// Fired once per "sleep intercepted": a face detected at the sleep edge
    /// (.checking → .holding triggered by .sleepReached). Re-assessments
    /// triggered by .reassessElapsed do NOT fire this, so a long presence at
    /// the edge counts as one interception, not many.
    var intercepted: (() -> Void)?
    /// The event that drove the current/pending .checking, so we can tell
    /// sleep-edge checks apart from reassess re-checks. Set under the lock.
    private var lastCheckTrigger: AppEvent?

    private var pollTimer: DispatchSourceTimer?
    private var reassessTimer: DispatchSourceTimer?
    private var graceTimer: DispatchSourceTimer?
    private var checkInFlight = false

    /// Last observed camera authorization status, so we emit
    /// `.cameraBecameAvailable` only on an actual not-authorized → authorized
    /// transition — not on every app activation.
    private var lastCameraAuthorization: AVAuthorizationStatus = .notDetermined

    private let lock = NSRecursiveLock()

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

    /// Run `body` while holding the recursive lock. Re-entrant: callers that
    /// already hold the lock (e.g. `apply` → `runCheck` → completion → `apply`)
    /// do not deadlock.
    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    // MARK: - Lifecycle

    func start() {
        withLock {
            startPolling()
        }
    }

    /// Create/resume the idle-poll timer as a one-shot. After each tick the
    /// timer is re-armed with an adaptive interval (short near the sleep edge,
    /// long when idle is far from it) so the app barely wakes while the user
    /// is actively inputting. Caller holds the lock.
    private func startPolling() {
        guard pollTimer == nil else { return }
        armPoll(after: timing.idlePollInterval)
    }

    /// (Re)arm a one-shot poll timer for `interval` seconds. Caller holds the lock.
    private func armPoll(after interval: TimeInterval) {
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now() + interval, repeating: .never)
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        pollTimer = timer
    }

    /// Cancel the idle-poll timer. Caller holds the lock.
    private func stopPolling() {
        pollTimer?.cancel(); pollTimer = nil
    }

    func stop() {
        withLock {
            stopPolling()
            cancelTimers()
            sleepController.setHeld(false)
        }
    }

    private func tick() {
        let idle = clock.secondsSinceLastInput()
        process(idleSeconds: idle)
        // Re-arm the one-shot poll with an adaptive interval — but only if the
        // coordinator is still polling (process may have stopped it, e.g. on
        // transition to .disabled). Reads state/displaySleepSeconds under the lock.
        withLock {
            guard pollTimer != nil, state != .disabled else { return }
            let interval = IdleMonitor.nextPollInterval(
                idleSeconds: idle,
                displaySleepSeconds: displaySleepSeconds,
                timing: timing
            )
            armPoll(after: interval)
        }
    }

    // MARK: - Routing (testable)

    /// Evaluate current idle time and feed resulting events to the state machine.
    func process(idleSeconds: TimeInterval) {
        withLock {
            var events = IdleMonitor.evaluate(
                idleSeconds: idleSeconds,
                displaySleepSeconds: displaySleepSeconds,
                timing: timing
            )
            // Self-heal the paused state: evaluate() only reports the disabled
            // direction (displaysleep=0). Once a refreshed read shows a
            // positive timeout again, emit .displaySleepEnabled first so the
            // state machine can leave .paused; evaluate's own events are
            // no-ops from there otherwise.
            if state == .paused && displaySleepSeconds > 0 {
                events.insert(.displaySleepEnabled, at: 0)
            }
            for event in events {
                apply(event)
            }
        }
    }

    private func apply(_ event: AppEvent) {
        withLock {
            let next = StateMachine.transition(from: state, on: event)
            // Remember what triggered the current .checking so we can attribute
            // a .holding transition to a sleep-edge check (counts as an
            // interception) vs a reassess re-check (does not).
            if next == .checking && state != .checking {
                lastCheckTrigger = event
            }
            // An interception is a face found at the sleep edge: .checking →
            // .holding where the check was triggered by .sleepReached.
            if next == .holding && state == .checking && lastCheckTrigger == .sleepReached {
                intercepted?()
            }
            guard next != state else { return }
            Logger.attention.debug("\(String(describing: self.state), privacy: .public) --\(String(describing: event), privacy: .public)--> \(String(describing: next), privacy: .public)")
            state = next
            handleSideEffects(for: next, triggeredBy: event)
            applyAssertion(for: next)
            stateChanged?(next)
        }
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
        case (.disabled, _):
            // Manual off: stop polling so no idle edge / camera check runs,
            // and let the system sleep on its normal timer.
            stopPolling()
            cancelInFlightCheck()
        case (.screenOff, _):
            // Display is off (lid close / display sleep): stop polling and
            // don't open the camera — it's covered/pointless in the dark.
            stopPolling()
            cancelInFlightCheck()
        case (.active, .checkEnabled), (.active, .screenWoke):
            // Re-enabled, or display just woke: resume the idle poll.
            startPolling()
        default:
            break
        }
    }

    /// Toggle checking on/off. When off, the coordinator stops polling and
    /// releases the power assertion (system sleeps normally); the menu shows
    /// "Enable check". When back on, it returns to .active and resumes polling.
    func setCheckingEnabled(_ enabled: Bool) {
        apply(enabled ? .checkEnabled : .checkDisabled)
    }

    /// Called by the AppDelegate on NSWorkspace screen-sleep/wake notifications.
    /// When the display sleeps (lid close / display-sleep fired), stop polling
    /// and release the assertion; when it wakes, resume from .active.
    func setScreenAwake(_ awake: Bool) {
        apply(awake ? .screenWoke : .screenSlept)
    }

    /// Re-evaluate camera authorization (called by the AppDelegate on
    /// `applicationDidBecomeActive`). If the user granted camera access in System
    /// Settings while the app was degraded to `.inputOnly`, emit
    /// `.cameraBecameAvailable` to self-heal instead of staying stuck until
    /// relaunch. Only fires on a real not-authorized → authorized transition, so
    /// repeated activations while already authorized are cheap no-ops.
    func reevaluateCameraAuthorization(_ status: AVAuthorizationStatus) {
        withLock {
            let wasAuthorized = (lastCameraAuthorization == .authorized)
            lastCameraAuthorization = status
            guard !wasAuthorized, status == .authorized, state == .inputOnly else { return }
            apply(.cameraBecameAvailable)
        }
    }

    // MARK: - Check

    private func runCheck() {
        // Guard + set under the lock; the completion (which may fire on the
        // camera queue) re-acquires it to reset the flag and apply the result.
        let shouldRun = withLock { () -> Bool in
            guard !checkInFlight else { return false }
            checkInFlight = true
            return true
        }
        guard shouldRun else { return }
        presence.check { [weak self] result in
            guard let self else { return }
            self.withLock {
                self.checkInFlight = false
                switch result {
                case .success(let face):
                    self.checkCompleted?(face ? .faceDetected : .noFace)
                    self.apply(.checkResult(facePresent: face))
                case .failure(let error):
                    // Unavailable camera (denied / no hardware): fall back to
                    // input-only instead of looping arming->checking->denied and
                    // holding the assertion forever. Transient errors re-arm.
                    if let presenceError = error as? PresenceChecker.Error,
                       presenceError.isUnavailable {
                        // Permission denial / no camera: not really a "check" that
                        // ran — don't record it as inconclusive.
                        self.apply(.cameraUnavailable)
                    } else {
                        // Transient (timeout/capture): a check ran but couldn't
                        // conclude. Record it so the user sees it was attempted.
                        self.checkCompleted?(.inconclusive)
                        self.apply(.checkFailed)
                    }
                }
            }
        }
    }

    /// Cancel an in-flight presence check so the camera closes at once instead of
    /// waiting for the capture timeout (which would keep the indicator on for up
    /// to `timeout` seconds after the screen is off / checking is disabled). The
    /// checker drops the pending completion, so clear the in-flight guard here —
    /// otherwise it would never reset (the completion that normally clears it no
    /// longer fires) and block all later checks.
    private func cancelInFlightCheck() {
        guard checkInFlight else { return }
        checkInFlight = false
        presence.cancel()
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
        // No grace period: release the assertion immediately so the system can
        // sleep on its normal timer (we're already at the sleep edge when this
        // fires, so there's no point holding the screen awake).
        if timing.noFaceGrace <= 0 {
            DispatchQueue.main.async { [weak self] in self?.apply(.graceElapsed) }
            return
        }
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

    /// Re-read pmset displaysleep and update the cached value.
    func refreshDisplaySleep() {
        PowerManager.displaySleepSeconds { [weak self] seconds in
            DispatchQueue.main.async {
                self?.applyUpdatedDisplaySleep(seconds)
            }
        }
    }

    /// Update the cached display-sleep timeout and re-run evaluation at once
    /// with the current idle time, so a changed value (shorter timeout, or a
    /// newly-enabled never-sleep) takes effect immediately instead of waiting up
    /// to the next idle poll (up to `longPollInterval`). Extracted from
    /// `refreshDisplaySleep` so the post-update re-evaluation is testable
    /// without spawning `pmset`.
    func applyUpdatedDisplaySleep(_ seconds: TimeInterval) {
        withLock { displaySleepSeconds = seconds }
        Logger.attention.info("Display sleep updated to \(seconds, privacy: .public)s")
        // Notify even when state doesn't change: the menu may display the timeout.
        stateChanged?(withLock { state })
        process(idleSeconds: clock.secondsSinceLastInput())
    }

    /// Menu/test hook: "Run check now" (⌘R). Forces a presence check from any
    /// state where the camera can run (.active/.arming/.holding/.releasing/.idle).
    /// No-op where checking is pointless or harmful (camera unavailable,
    /// disabled, display off, never-sleep, or already .checking). The state
    /// machine decides; this just feeds the event.
    func forceCheck() {
        apply(.forceCheck)
    }

    /// Current cached display-sleep timeout in seconds, locked for cross-thread reads.
    /// 0 means "never sleep" (displaySleep disabled in pmset).
    var currentDisplaySleepSeconds: TimeInterval {
        withLock { displaySleepSeconds }
    }
}
