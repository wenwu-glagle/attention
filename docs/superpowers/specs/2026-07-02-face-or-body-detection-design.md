# Presence Detection: Face OR Body Rectangle

**Date:** 2026-07-02
**Status:** Approved, pending implementation
**Scope:** `Sources/PresenceChecker.swift` only. No coordinator, state-machine,
power, or UI changes. No new tests.

---

## 1. Problem

`PresenceChecker` uses `VNDetectFaceRectanglesRequest`
(`Sources/PresenceChecker.swift:128`). That API is biased toward frontal faces:
side profiles, looking-down (reading a phone/book), and turned-away postures
have low detection rate. The user reported that sitting in front of the screen
while looking at a phone or a book — clearly present — still lets the screen
sleep. Root cause: the detector, not the timeout or the state machine. Apple's
face-rectangle API simply does not fire on those postures, so `check` returns
`false`, the coordinator releases the assertion, and the screen sleeps.

## 2. Solution

Add `VNDetectHumanRectanglesRequest` (macOS 12+; the project targets macOS 13)
as a fallback and OR the two results. A seated user reading a phone/book has
their torso facing the screen, so the body rectangle fires even when the face
does not.

```
presence = hasFace || hasBody
```

Choice: **face OR body rectangle** (not body pose, not body-only). Rationale:

- Frontal case: face fires (same as v0.1.0 — no perf regression, no semantic
  change for the common case).
- Side/looking-down case: body fires, screen stays on.
- `VNDetectHumanRectanglesRequest` is a pure system framework API, same
  `VNImageRequestHandler` shape as the existing face request, zero
  dependencies.
- Body pose (`VNDetectHumanBodyPoseRequest`) is more robust to posture but
  overkill for "is someone in the chair"; rectangle is cheaper and sufficient.
- Body-only would raise false-positive risk (posters, mannequins); keeping
  face as the primary keeps frontal detection sharp.

## 3. Implementation — `PresenceChecker.detectFace` → `detectPresence`

Single method change in `Sources/PresenceChecker.swift`. Rename
`detectFace(in:finish:)` to `detectPresence(in:finish:)` and run both requests
in one `perform` call:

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
            finish(.success(hasFace || hasBody))
        } catch {
            finish(.failure(PresenceChecker.Error.captureFailed))
        }
    }
}
```

Update the one call site in `runCapture` from `self.detectFace(in:finish:)` to
`self.detectPresence(in:finish:)`. Nothing else in the file changes.

Notes:

- Switched from completion-handler form (`VNDetectFaceRectanglesRequest { ... }`)
  to `perform`-then-read-`.results` form. With two requests, the completion
  form raises "which callback fired first" ambiguity; `perform([req1, req2])`
  runs both and lets us read results deterministically. `perform` is
  synchronous, but it already runs on a background `.userInitiated` queue, so
  the main thread is not blocked.
- `VNDetectHumanRectanglesRequest` requires macOS 12+; project minimum is
  macOS 13 (Ventura) per `README.md`, so no deployment-target issue.
- `Error.captureFailed` is reused for `perform` throwing — same semantics as
  today (transient; the coordinator re-arms at the next edge).

## 4. Contract — unchanged

- `PresenceDetecting` protocol signature: `check(completion: (Result<Bool, Error>) -> Void)` — unchanged.
- `PresenceChecker.Error` cases and `isUnavailable` classification — unchanged.
- `AppCoordinator`, `StateMachine`, power assertion, menu UI — all unaware;
  zero changes. They still receive a `Bool`; the only difference is that
  `true` now covers side-profile / looking-down postures via the body fallback.

## 5. Testing — no new tests

The coordinator-level tests (`Tests/AppCoordinatorTests.swift`) use `MockPresence`
injecting `Result<Bool>`; they verify the coordinator's reaction to a `Bool`,
not the detector. Because the contract is unchanged, those tests stay green
without modification.

The detector itself (`PresenceChecker`'s Vision call) is not unit-tested:
`VNImageRequestHandler` is a system class that requires a real image, Vision
is unreliable in headless CI, and the new OR logic is a single expression
(`hasFace || hasBody`) with no branches worth mocking. Mocking Vision here
would be testing Apple's API, not our logic. Verification is manual (§6).

## 6. Verification (manual)

1. Build: `xcodegen generate && xcodebuild build -scheme Attention -destination 'platform=macOS' -derivedDataPath build/DerivedData` — compiles.
2. Existing tests: `xcodebuild test -scheme Attention -destination 'platform=macOS' -derivedDataPath build/DerivedData` — all green (asserts the "contract unchanged" claim in §4).
3. Runtime:
   - Frontal, facing screen → screen stays on at the sleep edge (baseline, same as v0.1.0).
   - Side profile / looking down at a phone or book → screen stays on at the sleep edge (**new behavior — the point of this change**).
   - Walk away → screen sleeps on the normal timer.

## 7. Documentation updates

- `README.md` Privacy section: "emits only a Bool (face / no-face)" → "emits
  only a Bool (person present / absent)". Privacy semantics unchanged (no
  image stored, transmitted, or retained; only a Bool leaves the detector),
  but the wording must match the new face-or-body behavior.
- `README.md` How it works / Behavior notes: add a sentence that detection is
  face **or** body rectangle, so users know reading a phone/book keeps the
  screen on by design.
- `docs/design-notes.md`: new section recording the root cause (face-rectangle
  API biased to frontal faces), the fix (face OR body rectangle), and the
  rejected alternatives (body pose — overkill; body-only — false-positive
  risk). Match the existing English, numbered-section style.

## 8. Release

Behavior improvement, not a bug fix. Do **not** tag now. Ship as an
unreleased improvement on `main`; tag `v0.2.0` together with the network IP
camera support (`docs/network-camera-design.md`) when that lands.
