# Attention — Design Document

> **Note:** This is the *original* design as written before implementation.
> Several decisions changed during implementation (most importantly: the power
> assertion type must be `PreventUserIdleDisplaySleep`, not
> `PreventUserIdleSystemSleep` — without this the screen still blanks). The
> current, accurate behavior and the reasoning behind each change are in
> **`docs/design-notes.md`** — read that alongside this spec. Where the two
> differ, `design-notes.md` reflects the actual code.

**Date:** 2026-06-29
**Status:** Approved (pending user spec review)
**Target platform:** macOS-first (pure Swift). Windows is a future possibility, re-evaluated when concrete; no Rust core for now.

## Purpose

A menu-bar background app that keeps the Mac screen awake **only when the user is actually in front of it**. Unlike Caffeine/Amphetamine (which hold the screen awake unconditionally), Attention detects presence and lets the system sleep when nobody is there — saving energy without forcing the user to remember to toggle anything.

## Core Idea

**Do not poll the camera.** The app observes system idle time and triggers a single-frame camera presence check **only at the edge of display sleep**. While the user is typing/moving, presence is assumed and the camera never runs.

- User input → obviously present → hold awake, no camera.
- Idle time approaches the display-sleep threshold (~20s before) → run one camera check.
- Face present → hold awake briefly, re-evaluate later.
- No face → let the system sleep.

This collapses camera usage from "every 30s" to "rarely, only when about to sleep" — which both minimizes energy/CPU and makes the camera-indicator flashing nearly imperceptible (only during reading/thinking sessions, roughly once per display-sleep window).

## Architecture

### App form

Menu-bar app (`LSUIElement = true`, no Dock icon). A status icon (active/standby) plus a dropdown menu with status text and toggles. Pure Swift — no Rust core, no FFI boundary.

### Three modules with single responsibilities

1. **`IdleMonitor`** — light polling of the system idle timer via `CGEventSource.secondsSinceLastEventType(.null)`. Reads every 5s (cheap). Computes distance to display-sleep threshold. When idle reaches `displaySleepTimeout − sleepLeadTime` → triggers `PresenceChecker`. On user input → resets, no camera work.

2. **`PresenceChecker`** — wraps `AVCaptureSession` (pulsed: open → grab one frame → close) and `Vision`'s `VNDetectFaceRectanglesRequest`. Returns a `Bool` (face present). Sole owner of camera access; exists only for the check window (~400ms).

3. **`SleepController`** — wraps IOKit `IOPMAssertionCreateWithName` (`PreventUserIdleSystemSleep`). Holds an assertion active when a face is detected, releases it after a 60s no-face grace period. Exposes current state to `IdleMonitor`.

### Orchestrator

`AppCoordinator` wires them: `IdleMonitor` edge fires → `PresenceChecker` detects → `SleepController` updates assertion → menu-bar UI observes a status publisher.

### Data flow

```
User input ──► IdleMonitor (idle timer, every 5s)
                  │
                  ▼ within 20s of sleep
            PresenceChecker (pulsed camera + Vision, ~400ms)
                  │
                  ▼ face? yes/no
            SleepController (hold/release IOKit assertion, 60s grace)
                  │
                  ▼ status publisher
            Menu-bar UI (icon + menu text)
```

## Detection loop & timing

### State machine

| State | Meaning | Transitions to |
|-------|---------|----------------|
| **Active** | User typing/moving → obviously present. No camera check. Assertion held. | idle > `sleepThreshold − sleepLeadTime` → **Arming** |
| **Arming** | Idle approaching sleep. About to check. | idle reaches threshold → **Checking** |
| **Checking** | Camera on, one frame, Vision detect (~400ms). | face → **Holding**; no face → **Releasing** |
| **Holding** | Face detected, assertion held. Awaiting re-evaluation. | `reassessInterval` elapsed → **Checking** (re-check directly); user input → **Active** |
| **Releasing** | Grace period. Hold assertion 60s against false negative. | 60s still no face → **Idle** (release assertion, allow sleep); face during → **Holding** |
| **Idle** | No assertion. System sleeps on its normal timer. | idle approaches threshold → **Arming** |

### Timing constants (configurable, defaults)

- `idlePollInterval`: 5s (cheap CGEvent read)
- `sleepLeadTime`: 20s (how far before the display-sleep timer to trigger a check)
- `reassessInterval`: 2 minutes (how long to hold awake after a face, then re-check)
- `noFaceGrace`: 60s (grace period before releasing the assertion)

### Display-sleep timer source

Read `displaysleep` value from `pmset -g` (user-configured, e.g. 5 minutes). Cached at `IdleMonitor` startup; a menu item re-reads it.

### Edge cases

- `displaysleep` = 0 (never sleep) → app is a no-op; shows "Display never sleeps — app idle" and pauses detection.
- User resumes input during the `Checking` window → cancel the check, return to Active (user input wins).
- Camera unavailable (permission denied, in use by another app, no camera) → fall back to "input-only" mode: hold the assertion while the user is actively inputting, release it once idle exceeds the display-sleep threshold (i.e. behave like Caffeine — keep awake on input, allow sleep on real idle, no presence detection). Surface status clearly in the menu.

## Privacy, permissions & error handling

### Camera permission

- Declare `NSCameraUsageDescription` in `Info.plist` with explicit copy: "Attention needs camera access to check if you're in front of the screen before it sleeps. Frames are processed in memory and never saved."
- System prompts once via TCC on first `AVCaptureSession` start. Until the prompt resolves, app runs in input-only mode.
- If the user denies/revokes later → observe `AVCaptureDevice.authorizationStatus` changes → degrade to input-only mode; menu shows "Camera permission denied — holding awake only on input."

### Frame privacy guarantee

- A single `CVPixelBuffer` is grabbed, handed to Vision, and discarded. **Never written to disk, never leaves the process, never retained beyond the detection window.**
- No image is retained in UI or logs. The status publisher emits only `Bool`/enum values, never image data.
- Verifiable: `PresenceChecker` (~80 lines) is the sole camera touchpoint — read it to audit.

### Camera indicator

- The native macOS green dot cannot be suppressed. It lights for ~400ms during Checking. Because Checking fires only at real idle edges (~once per display-sleep window during reading sessions), flashing is rare.
- Menu shows "Last check: 3 min ago — face detected ✓" so the user can correlate the flash with the app.

### Error handling

- Camera hardware failure/timeout during a check → treat that check as inconclusive, stay in current state, retry at next idle edge. No crash.
- `IOPMAssertionCreateWithName` failure → log, continue (worst case: app can't prevent sleep — not a safety failure).
- `pmset` read failure → fall back to a default 5-minute display-sleep assumption, log a warning.

### Logging

- `os.Logger` (`subsystem: "com.attention"`). Default: state transitions only (debug level). No frame data, no PII. Use for "why did it stay awake / sleep" diagnostics.

## Testing

### Unit tests (isolated)

- **State machine transitions:** extract a pure `StateMachine` that takes `(currentState, event, elapsed)` and returns `nextState`. Test all transitions + edge cases (input during Checking, face mid-grace-period, displaysleep=0). Pure logic, no I/O — trivially testable.
- **`SleepController`:** abstract `IOPMAssertionCreateWithName` behind a protocol so tests inject a mock asserter handle and verify hold/release calls.
- **`IdleMonitor`:** inject a mock idle-time source (protocol); verify the edge fires at the correct threshold.

### Integration (manual, runtime)

- `PresenceChecker` and real IOKit/AVFoundation: manually verified at runtime (real camera isn't available in CI). A "Run check now" debug menu item forces a single check and shows the result — the primary dev/test harness.

### KPI verification

- **RAM:** Activity Monitor → Memory tab. Target: < 60 MB active, < 30 MB idle. CI check via `ps -o rss` periodically.
- **CPU:** Activity Monitor → Energy/CPU tab. Target: < 0.1% average during input/idle, < 5% during the check burst.
- **Energy:** Activity Monitor → Energy tab, "Energy Impact" after a 1-hour active (reading) session. Target: low (not "High"). Additionally: 1-hour reading session on a fully-charged battery, measure battery % drain — target < 2% delta vs baseline.
- **Camera duty cycle:** log `cameraOnTime` vs `wallClockTime`. Target: < 1% during a reading session.

## Project structure

```
attention/
├── App/
│   ├── AttentionApp.swift            # @main, LSUIElement setup
│   └── Info.plist                    # NSCameraUsageDescription, LSUIElement=true
├── Sources/
│   ├── AppCoordinator.swift          # wires monitor↔checker↔controller, publishes state
│   ├── StateMachine.swift            # pure transition logic (unit tested)
│   ├── IdleMonitor.swift             # CGEventSource idle polling (injectable clock)
│   ├── PresenceChecker.swift         # AVCaptureSession pulse + Vision detect
│   ├── SleepController.swift         # IOKit assertion wrapper (injectable asserter)
│   ├── PowerManager.swift            # reads pmset displaysleep
│   └── Models.swift                  # AppState enum, events, constants
├── UI/
│   ├── MenuBarController.swift       # NSStatusItem, icon, menu
│   └── StatusPublisher.swift         # Combine publisher for status updates
├── Tests/
│   ├── StateMachineTests.swift
│   ├── SleepControllerTests.swift    # with mock asserter
│   └── IdleMonitorTests.swift        # with mock clock
└── docs/superpowers/specs/           # design docs live here
```

### Injectable abstractions (testability — key design decisions)

- `IdleClock` protocol (`func secondsSinceLastInput() -> TimeInterval`) — real impl uses CGEventSource; tests use a mock.
- `Asserter` protocol (`func createAssertion() -> AssertionHandle` / `func release(_:)`) — real impl uses IOKit; tests use a mock.
- `PresenceChecker` stays a concrete type (real camera), tested via "Run check now".

## Out of scope (YAGNI)

- Windows/Linux support (re-evaluate later; no Rust core now).
- "Looking toward screen" refinement — face-present is sufficient.
- Distance/IR sensors (no reliable macOS API; not viable software-only).
- Persistent settings UI beyond a few menu toggles (reassess interval, pause-on-battery).
- Model/ML-based detector — native Vision is lighter and sufficient.
