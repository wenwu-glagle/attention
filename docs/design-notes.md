# Attention — Design Notes & Verified Behavior

This document records the design decisions, root causes discovered during
implementation, and verified runtime behavior that were worked out after the
original spec (`docs/superpowers/specs/2026-06-29-attention-design.md`) was
written. It is the "why" behind the current code — read it alongside the spec
when the code seems to differ from the spec (it does, in a few places, and
those deltas are documented here).

**Last updated:** 2026-06-29

---

## 1. Power assertion type — must be DisplaySleep, not SystemSleep

**This is the single most important fix; without it the app does not work.**

The spec said "IOKit `IOPMAssertionCreateWithName` (`PreventUserIdleSystemSleep`)".
That is **wrong** for this app's purpose. `PreventUserIdleSystemSleep` blocks
*system* idle sleep but does **not** block *display* sleep — so the screen
still dimmed/blanked even with a face detected and the assertion held.

Symptom observed in testing: "检测到人脸、摄像头亮灯,但屏幕最后还是熄了".
`pmset -g` confirmed it: `sleep prevented by ... Attention` (system sleep was
blocked) while `displaysleep` still fired (display sleep was not).

**Fix:** `Sources/Asserter.swift` uses
`kIOPMAssertionTypePreventUserIdleDisplaySleep` (the `caffeinate -d`
assertion). This keeps the display awake, and since the system can't idle-sleep
while the display is forced on, it also blocks idle system sleep. Verified at
runtime: `pmset -g assertions` lists `PreventUserIdleDisplaySleep named:
"Attention: user present"` under the Attention pid.

The two assertion types (from `caffeinate` man page, for reference):
- `-d` → `PreventUserIdleDisplaySleep` → blocks **display** sleep (what we want)
- `-i` → `PreventUserIdleSystemSleep` → blocks **system** idle sleep only
- `-s` → `PreventSystemSleep` → blocks system sleep (stronger; not needed)

---

## 2. macOS sleep is staged — display sleep ≠ system sleep

`pmset` has **independent** timeouts. The relevant ones:

| Stage | `pmset` key | What happens |
|-------|-------------|--------------|
| Display sleep | `displaysleep` | Screen blanks; system still awake (network/processes run) |
| System sleep | `sleep` | Whole machine sleeps (CPU paused, network down) |
| Standby/hibernate | `standby` / `hibernatemode` | Deep standby, near-zero power, after hours |

**Display sleep ≠ system sleep.** After the screen blanks the system can still
download, run processes, wake on network. True machine sleep is the `sleep`
timeout.

The app only reads `displaysleep` (via `PowerManager` parsing `pmset -g`) and
holds the `PreventUserIdleDisplaySleep` assertion — so its "keep awake"语义 is
"keep the screen on" (which also keeps the system from idle-sleeping). When the
assertion is released, the system proceeds on its own `displaysleep` then
`sleep` timers.

---

## 3. Clamshell (lid close) is a separate sleep path — unaffected by our assertion

Closing the MacBook lid triggers **clamshell sleep**, which is an *event-driven*
sleep, not an *idle* sleep. Our `PreventUserIdleDisplaySleep` is an idle-class
assertion and does **not** block clamshell sleep.

| App state | Lid-close behavior |
|-----------|--------------------|
| Enable check (assertion held) | Sleeps normally ✓ |
| Disable check (assertion released) | Sleeps normally ✓ |

So in both states the Mac sleeps when the lid is closed — the desired behavior.
No code is needed for this; it falls out of using an idle-class assertion.

macOS clamshell rules (system behavior, app-independent):
- **Battery** → lid close always sleeps; no idle assertion can prevent it.
- **AC + external display** → lid close does not sleep (uses external display).
- **AC, no external display** → lid close usually sleeps.

### 3b. While the display is asleep, checks are paused

Regardless of how the display went to sleep (lid close, or the `displaysleep`
timer firing), Attention **stops polling and stops opening the camera** while
the screen is off. Rationale: the camera is covered on lid close, and in any
case there is nothing to keep awake once the screen is already off — running
face detection in the dark is pointless and a privacy/power waste. (This also
fixes the real-world case where `displaysleep` fires but `sleep` is blocked by
other assertions, so the system stays awake with a blank screen: previously
the poll kept running and could re-trigger camera checks against a black
display.)

Implementation: a `.screenOff` state + `screenSlept`/`screenWoke` events.
`AppDelegate` subscribes to `NSWorkspace.screensDidSleepNotification` /
`screensDidWakeNotification` and calls `coordinator.setScreenAwake(Bool)`. On
`screenSlept` (from any state except `.disabled`) → `.screenOff`: stop the poll,
release the assertion. On `screenWoke` → `.active`: resume polling. A
user-initiated `.disabled` is *not* overridden by `screenSlept` (the user's
choice wins).

This is distinct from §3 (clamshell *system* sleep): clamshell sleep freezes
the `DispatchSource` timer anyway, so no checks run during full system sleep.
The `.screenOff` handling matters for the *display-sleep-but-system-awake*
window and for the lid-close transition before full sleep.

### 3a. What else prevents sleep on this Mac (and Claude Code's caffeinate)

When diagnosing "why won't my Mac sleep", `pmset -g` and `pmset -g assertions`
list every process holding a power assertion. On this machine during
development, `sleep` showed `sleep prevented by powerd, coreaudiod, caffeinate` —
**none of which is Attention**. Attention only holds
`PreventUserIdleDisplaySleep` (it blocks *display* sleep, not system sleep), so
it shows up under `displaysleep ... (display sleep prevented by Attention)`,
not under the system-sleep list.

One of those blockers is worth recording because it looks suspicious:

- **`caffeinate -i -t 300`** is spawned by **Claude Code itself** (the `claude`
  process is its direct parent — verified via `ps -o ppid=`). It is *not* spawned
  by Attention, and Attention's code never invokes `caffeinate` (its only
  `Process` use is `PowerManager` running `/usr/bin/pmset` to read `displaysleep`).
  - `-i` blocks **system idle** sleep only (not display sleep, not clamshell).
  - `-t 300` means it auto-exits after **5 minutes**.
  - So Claude Code holds a short-lived (≤5 min) idle-sleep guard while it is
    actively working (e.g. running a long shell command); it does **not** block
    sleep persistently when idle. The assertion releases itself after the
    timeout, and a new one is spawned only when there is fresh activity.
  - This is unrelated to Attention and does not need to be worked around — but
    it explains why `pmset` may report "sleep prevented by caffeinate" during a
    Claude Code session even when Attention is doing nothing.

Other typical non-Attention blockers seen on this Mac:
- **`powerd`** holding `PreventUserIdleSystemSleep` "Prevent sleep while display
  is on" — a *consequence* of the screen being on (which Attention may be
  causing), not Attention blocking system sleep directly.
- **`coreaudiod`** holding `PreventUserIdleSystemSleep` — an audio session
  (playback/recording) is active in some app; releases when audio stops.

To let the system actually sleep: release Attention's assertion (enter
`.idle`/`.disabled` or quit), stop any audio-using app, and let the Claude Code
`caffeinate` expire (or exit the session). Attention alone, in `.idle`/
`.disabled`, does not block system sleep.

(This was not physically tested — no lid in the test environment — but follows
from the documented semantics of `PreventUserIdle*` assertions: they block only
idle sleep, not event-driven sleep.)

---

## 4. Check timing — assertion held 20s early, camera fires at the sleep edge

`Timing.sleepLeadTime = 20` seconds. The flow at the sleep edge (example with
`displaysleep = 120s`):

| Idle time | Event | State | Assertion | Camera |
|-----------|-------|-------|-----------|--------|
| 100s | `approachingSleep` | `.arming` | **held** (holdsAssertion=true) | off |
| 120s | `sleepReached` | `.checking` | held | **on** (runCheck) |
| result | `checkResult` | `.holding` / `.releasing` | held / held | off |

**Important subtlety:** the **assertion** is held 20s before the display-sleep
threshold (at `.arming`), but the **camera check** only fires when idle reaches
the threshold (`sleepReached` → `.checking` → `runCheck`). So:

- The screen is protected from blanking 20s early (assertion already held).
- The camera only opens at the sleep edge — by which time the assertion is
  already holding the screen awake, so the check has time to complete (cold
  start + grab + Vision, up to the 6s timeout) without the screen blanking.

This is why the "half-dimmed screen during check" symptom from §1 was a real
bug: with the wrong assertion type the 20s-early hold did nothing, so by the
time the check ran the system was already mid-blank. With the correct
`PreventUserIdleDisplaySleep`, the 20s-early hold actually prevents the blank.

There is also a **skip-path**: if an idle poll misses the lead window (e.g.
wake-from-sleep, or `displaysleep` shorter than the poll interval),
`sleepReached` can arrive while still `.active`. The state machine handles
this: `(.active, .sleepReached) → .checking` (added during Task 8), so the
check runs immediately rather than being skipped.

---

## 5. No-face releases the assertion immediately — system sleeps without re-waiting

`Timing.noFaceGrace = 0` (was 60s; removed per user request). On no-face:

```
.checking + checkResult(false) → .releasing (assertion still held this instant)
  → noFaceGrace=0 → graceElapsed fires on next main runloop tick
  → .idle → applyAssertion → setHeld(false)  [assertion released, ~ms later]
```

**Does the system sleep immediately after release?** Not literally the next
millisecond, but it does **not** wait for a fresh full `displaysleep` timeout.
Reason: by the time the no-face check ran, idle was already ≥ `displaysleep`
(the check fires at the sleep edge). The system's idle timer had already
elapsed; it was only the assertion holding the blank off. Releasing the
assertion lets powerd proceed — typically within seconds (next powerd check
cycle), not a full timeout.

**Does not** re-wait a full `displaysleep` cycle. If the user moves the mouse
during `.releasing`/`.idle` → `inputResumed` → `.active` → assertion re-held,
idle timer resets, screen stays on.

The 60s grace period was removed because at the sleep edge there's no point
holding the screen awake against a possible false negative — the user is
already at the point of leaving.

---

## 6. Adaptive polling — long far from the edge, short near it

Replaced the fixed 5s repeating poll with a one-shot timer re-armed each tick
(`IdleMonitor.nextPollInterval`):

- Idle **far** from the sleep edge → `longPollInterval` (30s) — barely wakes
  during active input.
- Idle **within** the short window of the lead (≥ `lead − 2×sleepLeadTime`) →
  `idlePollInterval` (5s) — catches the edge promptly.

With `displaysleep=120, sleepLeadTime=20`: short window starts at idle 60s,
so polling switches 60s→5s well before the 100s lead point. The edge is caught
within ~5s.

The one-shot re-arm skips re-arming when the state is `.disabled` (the poll is
stopped mid-tick on disable). Measured CPU during active input: 0.0%, ~45 MB
RSS — well within the spec KPIs.

---

## 7. Presence detection — Apple Vision, and why

### Detector choice

Face detection uses Apple's native **Vision framework**:
`VNDetectFaceRectanglesRequest` (run via `VNImageRequestHandler` on a single
`CVPixelBuffer`). This is *face detection* (is a face present?), not *face
recognition* (whose face?) — the app only needs the former.

As of 2026-07-02, detection also runs `VNDetectHumanRectanglesRequest` in the
same `VNImageRequestHandler.perform` call, and the two results are OR-ed
(`hasFace || hasBody`). Rationale: `VNDetectFaceRectanglesRequest` is biased
toward frontal faces — a side profile or a looking-down posture (reading a
phone/book) frequently misses, so a present user was judged absent and the
screen slept. When the torso is in frame (side profile, head turned to
talk), the body rectangle fires as a fallback. Caveat: on a MacBook's
built-in camera, a head-down reading posture puts only head-and-shoulders
in frame, so the body rectangle misses too — the fallback helps for
turned postures, not for looking-down. Rejected alternatives:
`VNDetectHumanBodyPoseRequest` (more robust to posture but overkill for "is
someone in the chair", and heavier); body rectangle alone (false-positive risk
on posters/mannequins — keeping face as primary keeps frontal detection sharp).

Why Vision over alternatives:

| Option | Why not |
|--------|---------|
| OpenCV Haar cascade | Extra dependency (~tens of MB), less accurate than Vision, no ANE acceleration |
| MediaPipe / ONNX model | Large model blob (20–50 MB) + inference runtime + first-inference warmup; overkill |
| Core Image face detection | Works, but Vision is Apple's recommended modern API — more accurate, faster, ANE-backed |
| Self-trained small model | High maintenance; Vision already suffices |

Vision is the best fit on macOS: zero added dependency (system framework),
runs on the Neural Engine (ANE) on Apple Silicon for low-power inference,
fully on-device (privacy), and high accuracy for the "is a face present"
task.

### Reliability

For the "is the user in front of the screen" judgment, Vision is reliable
enough. Honest edge cases:

- **Strong side profile / looking down** — face-rectangle detection may miss.
  The body-rectangle fallback (added 2026-07-02) fires when the torso is in
  frame, which covers a side profile or a head turned to talk. It does **not**
  cover looking down at a phone/book on a MacBook: the built-in camera's view
  is then head and shoulders only, the torso is out of frame, and body
  detection misses too. So a head-down reading posture at the built-in camera
  can still read as absent. (An external/angled camera with a wider framing
  would help; that is the separate network-camera proposal.) Only when both
  face and body are out of frame does detection truly fail.
- **Very low light** — detection rate drops; Vision misses in the dark.
- **Face occupies a small fraction of the frame** (sitting far back) — may miss.
- **Heavy occlusion** (hand over face, etc.) — partial occlusion usually still
  detects; heavy occlusion misses.
- Glasses / beard / makeup — no effect (structure-based, not identity).

False positives are very rare — Vision does not mistake other scene content
for a face. The app's failure-cost asymmetry makes this acceptable:
- **Miss (user present, reported no-face)** → screen blanks → user touches
  input → recovers. Low cost.
- **False positive (no user, reported face)** → screen stays on needlessly →
  wasted energy. Medium cost.

Misses are more common than false positives but low-cost (a touch recovers).
Overall reliability is sufficient for "prevent accidental screen-blank while
reading".

**Known limitation (accepted):** `VNDetectFaceRectanglesRequest` detects face
*presence*, not gaze direction. A user turned to talk to someone beside them
(face still in frame, not looking at the screen) still counts as "present" →
screen stays on. This was a deliberate design choice ("face visible is
enough"). Upgrading to `VNDetectFaceLandmarks` + gaze estimation is possible
later but not needed now.

### Performance

- **Vision inference:** ~10–50 ms on Apple Silicon (ANE), ~50–150 ms on Intel
  (CPU). Not the bottleneck.
- **Camera cold start (`AVCaptureSession.startRunning`):** ~300 ms–1 s (open
  hardware, negotiate format, auto-exposure/white-balance settle). **This is
  the dominant cost** of a check, not the detection.
- **Frame grab (once warmed):** 5–30 ms.
- **Total check window:** ~0.4–1.5 s, cold-start-dominated. The 6 s timeout
  covers cold start + grab + detect with headroom.

### Camera check internals (verified during implementation)

`PresenceChecker` opens a pulsed `AVCaptureSession` (one frame → Vision
`VNDetectFaceRectanglesRequest` → tear down). Key details:

- **Permission prompt does not eat the timeout.** The 6s capture timeout starts
  only in `runCapture`, *after* the TCC `requestAccess` prompt resolves. So the
  first-run authorization dialog doesn't consume the capture window. (Was 4s,
  widened to 6s for AVCaptureSession cold-start + auto-exposure settle headroom.)
- **One-shot completion guard.** A lock-protected `finish` ensures `completion`
  fires exactly once even if the timeout and a late in-flight frame race.
  Without it, a double-fire could spuriously flip coordinator state.
- **Retain cycle broken on both paths.** `AVCaptureVideoDataOutput` retains its
  sample-buffer delegate strongly. The cycle `session → output → grabber →
  onFirstFrame closure → session` is broken by nilling `onFirstFrame` on the
  capture queue, both in `captureOutput` (frame arrives) and in the timeout
  closure (no frame). Previously leaked one session graph per timed-out check.
- **`if session.isRunning` guard removed** from the timeout path — with the
  one-shot `finish` guard it was redundant, and it caused a permanent
  coordinator hang when `startRunning()` silently failed (camera in use),
  because `finish(.timeout)` never fired.
- **Privacy:** the single `CVPixelBuffer` is held only by `VNImageRequestHandler`
  during `perform`, then dropped. Never stored, logged, or retained. The UI and
  logs emit only `Bool`/state. `PresenceChecker` is the sole camera touchpoint.

---

## 8. Check outcome reporting — failures are recorded too

"Last check" in the menu records **every** check completion via the
`checkCompleted` callback, including failures:

- `faceDetected` / `noFace` — successful detection
- `inconclusive` — transient failure (timeout / capture error), recorded so the
  user sees the check was attempted

Previously only checks reaching `.holding`/`.releasing` updated "Last check";
transient failures went `.checkFailed → .arming` and were never recorded — so
on first run (where cold start often exceeded the old 4s timeout) the menu
stayed "Last check: —". The `checkCompleted` callback (fired from `runCheck`
for all branches) fixes this.

Permission denial / no camera → `.inputOnly` and is **not** recorded as a check
(no real check ran).

---

## 9. The "Active" state is input-assumed, not camera-confirmed

`AppState.active` is entered only on app launch or on `inputResumed` (idle < 5s
— recent keyboard/mouse). It is **not** the result of a camera check. The menu
text reflects this: "Active — recent input (assumed present)". A camera-confirmed
presence is `.holding` ("Holding awake — face detected").

So while typing/moving, the app holds the assertion (screen stays on) on the
*assumption* that input ⇒ present, and never opens the camera. The camera only
opens at the sleep edge. This is the core energy/privacy tradeoff of the design.

---

## 10. Manual check toggle (Enable / Disable)

Menu item "Disable check" / "Enable check" toggles a `.disabled` state:
- Stops the idle poll (no idle edge, no camera).
- Cancels timers, **releases the assertion** → system sleeps normally.
- Menu shows "Checking off — system sleeps normally"; icon → moon.
- Re-enabling → `.active`, resumes polling.

From `.inputOnly`, "Run check now" is guarded to a no-op (was previously
harmful: `process(sleepReached)` from `.inputOnly` → `.idle` would release the
assertion). "Run check now" only meaningfully triggers a check from
`.active`/`.arming`.

---

## 11. Menu icon — coffee/moon, not an eye

The original `👁`/`·` emoji looked out of place and the eye read as surveillance.
Now uses SF Symbol template images (`cup.and.saucer` / `moon`) — monochrome,
adapts to the menu bar appearance. Coffee cup = keeping awake (the
Caffeine/Amphetamine convention); moon = not holding, system may sleep.
`isTemplate = true` so it renders as proper white line art.

---

## 12. System display-sleep value shown in the menu

A "Display sleep: N min" menu line (or "never" when `displaysleep=0`) reads the
cached `pmset` value via `AppCoordinator.currentDisplaySleepSeconds` (locked).
Refreshed on menu open (`menuNeedsUpdate`) and via "Re-read display sleep
setting".

---

## 13. Coordinator concurrency — single NSRecursiveLock

`AppCoordinator` is reached from multiple queues: idle poll on
`.global(qos: .utility)`, reassess/grace timers on `.main`, presence-check
completions on the camera/Vision queue, and "Run check now" on `.main`. All
mutable state (`state`, `checkInFlight`, the timers, `displaySleepSeconds`) is
serialized through a single `NSRecursiveLock`.

- **Recursive** because `apply → handleSideEffects → runCheck → (synchronous
  mock) completion → apply` re-enters on the same thread in tests.
- `stateChanged` / `checkCompleted` are fired under the lock; the
  `MenuBarController` handlers hop to `DispatchQueue.main.async` (non-blocking),
  so no deadlock.
- Tests use a synchronous mock presence checker, so they validate
  re-entrancy/deadlock but **cannot** catch cross-thread races. The locking is
  correct by construction; a Thread Sanitizer run on the real-timer paths would
  be the only empirical confirmation (not yet done).

---

## 14. Key files (where each behavior lives)

| Concern | File |
|---------|------|
| Assertion type (DisplaySleep) | `Sources/Asserter.swift` |
| State transitions + skip-path | `Sources/StateMachine.swift` |
| Idle edge + adaptive poll interval | `Sources/IdleMonitor.swift` |
| Real idle time (`kCGAnyInputEventType`) | `Sources/IdleClock.swift` |
| Pulsed camera + Vision + privacy | `Sources/PresenceChecker.swift` |
| Wiring, timers, lock, check outcome | `Sources/AppCoordinator.swift` |
| Timing defaults (lead/grace/poll) | `Sources/Models.swift` |
| Menu UI, icon, toggle, live status | `UI/MenuBarController.swift` |

---

## 15. Open items / not yet verified

- **Clamshell sleep** (§3): not physically tested — no lid in the environment.
  Confirmed by assertion-type semantics only.
- **Thread Sanitizer**: cross-thread race verification on real timers not run (§13).
- **1-hour KPI reading session** (RAM/CPU/energy/battery/camera duty cycle): the
  manual checklist in `docs/verification-checklist.md` is still to be filled by
  a real user session.
- **Adaptive poll edge case**: if `displaysleep` is set shorter than
  `longPollInterval` (e.g. `displaysleep=10`), the long poll could skip the lead
  window entirely and rely on the `(.active, .sleepReached) → .checking` skip-path.
  Functionally safe (assertion still held at `.arming` if caught, or check runs
  immediately via skip-path), but worth noting for very short sleep timeouts.

### Evaluated and deferred — "wake on presence" (auto-wake the screen)

**Scenario:** lid open, system awake, but display has slept (idle display
sleep) → detect the user returning via camera and auto-wake the screen,
without the user touching the keyboard/trackpad.

**Decision: NOT implemented (and not recommended for the default mode).**

Reasons:
1. **Conflicts with the core design.** The app's philosophy is "do not poll
   the camera — check only at the sleep edge." This feature requires polling
   the camera *while the screen is off*, which inverts that. It also directly
   conflicts with the `.screenOff` behavior (§3b) we just added precisely to
   *stop* polling/checking when the display is asleep.
2. **Privacy / intrusion.** The green camera dot blinking every few seconds
   while the screen is dark — i.e. while the user believes the machine is at
   rest — is the most surveillance-feeling behavior possible, and more
   conspicuous than when the screen is on. This directly contradicts the
   low-intrusion goal the user emphasized throughout.
3. **Energy.** Repeated camera cold-starts while the screen is off is more
   costly than the current "occasional check while on" — contradicts the
   energy KPI.
4. **Marginal value.** With the lid open, a returning user almost always
   touches the keyboard/trackpad, which wakes the screen via the system
   (→ `screensDidWake` → `.active` resume). The app does not need to preempt
   this. "Screen lights up as you walk up" is nice-to-have, not a need.

**If ever needed:** implement as an explicit opt-in toggle ("Wake on
presence"), *not* default behavior. Semantics: in `.screenOff`, poll the
camera on a long interval (30–60s); on face detection, hold
`PreventUserIdleDisplaySleep` (or a `caffeinate -u`-style user-activity
assertion) to wake the display; surface the privacy/energy tradeoff clearly
in the menu. Keep it isolated from the default flow — do not mix it into the
normal `.screenOff` handling.
