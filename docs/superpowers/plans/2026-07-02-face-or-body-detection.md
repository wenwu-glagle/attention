# Face-or-Body Presence Detection Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make `PresenceChecker` count a side-profile / looking-down user as present by OR-ing `VNDetectFaceRectanglesRequest` with `VNDetectHumanRectanglesRequest`, so reading a phone/book at the screen no longer lets the display sleep.

**Architecture:** Single-method change inside `Sources/PresenceChecker.swift`. The existing `detectFace(in:finish:)` becomes `detectPresence(in:finish:)`, running both Vision requests in one `VNImageRequestHandler.perform([faceReq, bodyReq])` call and finishing with `hasFace || hasBody`. The `PresenceDetecting` protocol, `PresenceChecker.Error` / `isUnavailable`, the coordinator, the state machine, power assertion, and the menu UI are all untouched — they still receive a `Bool`.

**Tech Stack:** Swift, Apple Vision framework (`VNDetectFaceRectanglesRequest`, `VNDetectHumanRectanglesRequest`), AVFoundation (unchanged), XCTest (existing tests only), XcodeGen + `xcodebuild`.

## Global Constraints

- macOS 13.0 (Ventura) deployment target — `VNDetectHumanRectanglesRequest` needs macOS 12+, so no deployment-target issue. (Per `README.md` Requirements.)
- `PresenceDetecting` protocol signature is frozen: `func check(completion: @escaping (Result<Bool, Error>) -> Void)`. Do not change it.
- `PresenceChecker.Error` cases (`.noCamera`, `.authorizationDenied`, `.captureFailed`, `.timeout`) and the `isUnavailable` classification must not change — the coordinator branches on it.
- No new tests. The OR logic is a single expression; mocking Vision tests Apple's API, not ours. Existing tests must stay green.
- No tag. This ships as an unreleased improvement on `main`; `v0.2.0` is deferred to land with the network IP camera work.
- Commit messages follow the repo's Conventional Commits style (`feat:` / `fix:` / `docs:`).
- Spec: `docs/superpowers/specs/2026-07-02-face-or-body-detection-design.md`.

---

## File Structure

- **Modify:** `Sources/PresenceChecker.swift` — rename `detectFace` → `detectPresence`, swap to two-request `perform`, update the one call site in `runCapture`. The sole camera/Vision touchpoint; the rest of the file (TCC gate, `AVCaptureSession` pulsed capture, `FrameGrabber`, one-shot `finish` guard, retain-cycle breaking) is unchanged.
- **Modify:** `README.md` — update the Privacy line ("face / no-face" → "person present / absent") and the How it works / Behavior notes to say detection is face **or** body rectangle.
- **Modify:** `docs/design-notes.md` § 7 — revise the "Strong side profile — may miss" bullet (now mitigated by body fallback) and the Detector-choice subsection; record the rejected alternatives. § 7 is the natural home ("Presence detection — Apple Vision, and why"); updating it in place is more coherent than a disconnected new section.
- **No new files.** No test files. No `NetworkPresenceChecker` (that is the separate network-camera proposal, `docs/network-camera-design.md`).

---

### Task 1: Implement face-or-body detection in `PresenceChecker`

**Files:**
- Modify: `Sources/PresenceChecker.swift` — the `detectFace(in:finish:)` method (currently lines 126–141) and its call site in `runCapture` (currently line 103).

**Interfaces:**
- Consumes: `PresenceDetecting` protocol (unchanged); `PresenceChecker.Error.captureFailed` (unchanged, reused for `perform` throwing).
- Produces: same `check(completion:)` returning `Result<Bool, Error>`, now with `true` also covering body-rectangle hits. No signature change; downstream consumers (`AppCoordinator`) are unaware.

- [ ] **Step 1: Read the current `detectFace` and call site to confirm line numbers**

Run: `grep -n "detectFace\|detectPresence" Sources/PresenceChecker.swift`
Expected: two matches — the method definition (~line 126) and the call site in `runCapture` (~line 103).

- [ ] **Step 2: Rename the method and replace its body**

In `Sources/PresenceChecker.swift`, replace the entire `detectFace(in:finish:)` method (the `private func detectFace(...)` block including its closing brace) with:

```swift
    private func detectPresence(in pixelBuffer: CVPixelBuffer,
                                finish: @escaping (Result<Bool, Swift.Error>) -> Void) {
        let faceRequest = VNDetectFaceRectanglesRequest()
        let bodyRequest = VNDetectHumanRectanglesRequest()
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up)
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try handler.perform([faceRequest, bodyRequest])
                let hasFace = !(faceRequest.results?.isEmpty ?? true)
                let hasBody = !(bodyRequest.results?.isEmpty ?? true)
                // pixelBuffer drops out of scope here -> discarded.
                finish(.success(hasFace || hasBody))
            } catch {
                finish(.failure(PresenceChecker.Error.captureFailed))
            }
        }
    }
```

Notes for the implementer:
- Switched from the completion-handler form of `VNDetectFaceRectanglesRequest { ... }` to the `perform`-then-read-`.results` form. With two requests, the completion form raises "which callback fired first" ambiguity; `perform([req1, req2])` runs both and lets us read results deterministically.
- `perform` is synchronous, but it runs on the `.userInitiated` background queue, so the main thread is not blocked.
- `faceRequest.results` is `[VNFaceObservation]?`; `bodyRequest.results` is `[VNHumanObservation]?`. We only check emptiness, so we don't need to cast or import additional types.
- `Error.captureFailed` is reused for `perform` throwing — same semantics as today (transient; the coordinator re-arms at the next idle edge).

- [ ] **Step 3: Update the call site in `runCapture`**

In `Sources/PresenceChecker.swift`, in the `grabber.onFirstFrame` closure inside `runCapture`, change the call from `self.detectFace(in:finish:)` to `self.detectPresence(in:finish:)`:

```swift
        grabber.onFirstFrame = { [weak self] pixelBuffer in
            guard let self else { return }
            session.stopRunning()
            self.detectPresence(in: pixelBuffer, finish: finish)
        }
```

- [ ] **Step 4: Verify no other references to `detectFace` remain**

Run: `grep -n "detectFace" Sources/PresenceChecker.swift`
Expected: no output (the old name is gone).

- [ ] **Step 5: Regenerate the Xcode project and build**

Run:
```bash
xcodegen generate
xcodebuild build -scheme Attention -destination 'platform=macOS' -derivedDataPath build/DerivedData
```
Expected: `** BUILD SUCCEEDED **`. If it fails on `VNDetectHumanRectanglesRequest` not found, confirm the import line at the top of the file is `import Vision` (it already is — `VNDetectFaceRectanglesRequest` comes from the same module).

- [ ] **Step 6: Run the existing test suite to confirm no regression**

Run:
```bash
xcodebuild test -scheme Attention -destination 'platform=macOS' -derivedDataPath build/DerivedData
```
Expected: `** TEST SUCCEEDED **` with all existing tests green. The coordinator tests use `MockPresence` injecting `Result<Bool>` and do not touch `PresenceChecker`'s internals, so they must be unaffected — this run verifies that claim. No new tests are added (per spec § 5).

- [ ] **Step 7: Commit**

```bash
git add Sources/PresenceChecker.swift
git commit -m "feat: detect body rectangle as well as face for presence

VNDetectFaceRectanglesRequest is biased to frontal faces, so a side
profile / looking-down posture (reading a phone/book) read as absent
and the screen slept. OR with VNDetectHumanRectanglesRequest in one
VNImageRequestHandler.perform([face, body]) call; a seated user's
torso faces the screen even when their face is turned. Contract
unchanged; coordinator and state machine unaware."
```

---

### Task 2: Update README and design-notes to reflect face-or-body detection

**Files:**
- Modify: `README.md` — the Privacy bullet (line 21) and the How it works bullets (lines 12–14), plus the Behavior notes section.
- Modify: `docs/design-notes.md` § 7 (lines 232–321) — the Detector-choice subsection and the Reliability bullet about side profiles.

**Interfaces:**
- Consumes: none (documentation only).
- Produces: README and design-notes whose wording matches the new runtime behavior (no "face / no-face" claiming only faces count).

- [ ] **Step 1: Update the README How it works bullets**

In `README.md`, the How it works section currently has (lines 9–14):

```
- You're typing / moving the mouse → you're obviously present → the screen stays on, the camera never runs.
- You've been idle and the display is about to sleep → Attention grabs one frame and runs Vision face detection.
- Face present → hold the screen awake a bit longer, then re-check.
- No face → let the system sleep on its normal timer.
```

Replace the four bullets with:

```
- You're typing / moving the mouse → you're obviously present → the screen stays on, the camera never runs.
- You've been idle and the display is about to sleep → Attention grabs one frame and runs Vision detection for a face **or** a body.
- Person detected → hold the screen awake a bit longer, then re-check.
- Nobody there → let the system sleep on its normal timer.
```

This makes "reading a phone/book keeps the screen on" read as designed behavior, not a quirk.

- [ ] **Step 2: Update the README Privacy bullet**

In `README.md`, the Privacy section has (line 21):

```
- The app emits only a `Bool` (face / no-face) — no image data ever reaches the UI or logs.
```

Replace that line with:

```
- The app emits only a `Bool` (person present / absent) — no image data ever reaches the UI or logs.
```

Privacy semantics are unchanged (no image stored, transmitted, or retained; only a `Bool` leaves the detector); this is a wording correction so the doc matches the face-or-body behavior.

- [ ] **Step 3: Add a Behavior note about side-profile / reading**

In `README.md`, in the **Behavior notes** section (after the existing bullets around line 70–73), add a new bullet:

```
- **Reading a phone / book** — counts as present. Detection is face **or** body rectangle, so a side profile or looking-down posture (face not visible to the camera) still holds the screen awake via the body fallback.
```

- [ ] **Step 4: Update design-notes § 7 Detector-choice subsection**

In `docs/design-notes.md`, the § 7 **Detector choice** subsection (around line 234–253) currently says detection uses `VNDetectFaceRectanglesRequest` only. After the existing paragraph that ends "...the app only needs the former." (around line 239), insert a new paragraph:

```
As of 2026-07-02, detection also runs `VNDetectHumanRectanglesRequest` in
the same `VNImageRequestHandler.perform` call, and the two results are
OR-ed (`hasFace || hasBody`). Rationale: `VNDetectFaceRectanglesRequest`
is biased toward frontal faces — a side profile or a looking-down posture
(reading a phone/book) frequently misses, so a present user was judged
absent and the screen slept. A seated user's torso faces the screen even
when the face is turned, so the body rectangle fires as a fallback.
Rejected alternatives: `VNDetectHumanBodyPoseRequest` (more robust to
posture but overkill for "is someone in the chair", and heavier); body
rectangle alone (false-positive risk on posters/mannequins — keeping face
as primary keeps frontal detection sharp).
```

- [ ] **Step 5: Revise the design-notes § 7 Reliability bullet about side profiles**

In `docs/design-notes.md`, the § 7 **Reliability** subsection (around line 260) has this bullet:

```
- **Strong side profile** (>~75° from camera) — may miss. Sitting at a Mac is
  essentially frontal, so rarely an issue.
```

Replace that bullet with:

```
- **Strong side profile / looking down** — face-rectangle detection may miss,
  but the body-rectangle fallback (added 2026-07-02) covers a seated user
  whose torso faces the screen. Only when the body is also out of frame
  (e.g. leaning far back, mostly out of camera) does detection fail.
```

- [ ] **Step 6: Commit the doc updates**

```bash
git add README.md docs/design-notes.md
git commit -m "docs: record face-or-body presence detection

README: 'face / no-face' → 'person present / absent'; note that reading
a phone/book counts as present via the body fallback. design-notes §7:
record the body-rectangle fallback, the root cause it fixes (face
detection biased to frontal faces), and rejected alternatives."
```

---

### Task 3: Manual runtime verification

**Files:** none (runtime check only; no commit unless a defect is found).

- [ ] **Step 1: Launch the built app**

Run:
```bash
open build/DerivedData/Build/Products/Debug/Attention.app
```
Expected: the coffee-cup icon appears in the menu bar.

- [ ] **Step 2: Baseline — frontal presence holds the screen**

Sit facing the screen normally. Leave the mouse/keyboard idle past the `displaysleep` threshold (check the menu's **Display sleep** value; you can shorten it with `sudo pmset -a displaysleep 1` for faster testing, then restore it after).
Expected: at the sleep edge the camera indicator flashes briefly, a face is detected, and the screen stays on. The **Last check** menu line reads "face". This is the v0.1.0 baseline — it must still work.

- [ ] **Step 3: New behavior — side profile / looking down holds the screen**

With the screen still awake, pick up a phone or a book and read it, head turned or down, for longer than the `displaysleep` threshold. No mouse/keyboard input.
Expected: at the sleep edge the camera indicator flashes, and the screen **stays on** (the new behavior — the point of this change). The **Last check** line reads "person" (face or body). If the screen still sleeps here, the body fallback is not firing — re-check lighting (ESP32-CAM / low-light is poor, and the built-in camera in dim light also struggles) and camera angle before treating it as a code defect.

- [ ] **Step 4: Walk-away still sleeps**

Stand up and leave the camera's frame entirely. Wait past the `displaysleep` threshold with no input.
Expected: the screen sleeps on the normal timer. This confirms the body fallback does not over-fire on an empty chair.

- [ ] **Step 5: Restore `displaysleep` if you shortened it**

If you set `sudo pmset -a displaysleep 1` for testing, restore the original value (e.g. `sudo pmset -a displaysleep 10`) or use the menu's **Re-read display sleep setting** after changing it in System Settings.

- [ ] **Step 6: No commit**

This task is verification only. If all three runtime checks pass, the feature is done; `main` carries the unreleased improvement, and `v0.2.0` is deferred to land with the network IP camera work. If a check fails, do not commit a fix blindly — open `docs/superpowers/specs/2026-07-02-face-or-body-detection-design.md` and `Sources/PresenceChecker.swift`, and debug from the observed symptom (the `systematic-debugging` skill).
