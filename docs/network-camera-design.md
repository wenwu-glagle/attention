# Attention — Network IP Camera Support (Design Proposal)

**Status:** Proposal / not yet implemented. Hardware unverified.
**Last updated:** 2026-07-02
**Target tag:** future `v0.2.0` (current `v0.1.0` is AVFoundation-only and
stays untouched).

This documents the design for adding a WiFi IP camera (e.g. ESP32-CAM) as a
presence source, alongside the existing AVFoundation path. It is a companion
to [`design-notes.md`](design-notes.md) and the original
[design spec](superpowers/specs/2026-06-29-attention-design.md). Read it
alongside `Sources/PresenceChecker.swift` — that file is the sole camera
touchpoint today and is the reference for the contract this proposal must
preserve.

---

## 1. Motivation

`v0.1.0` works on MacBooks with a built-in camera, and on any Mac with a USB
UVC webcam or Continuity Camera — `AVCaptureDevice.default(for: .video)`
enumerates all locally-attached video devices. But it does **not** cover:

- **Mac mini / Mac Studio** with no camera attached.
- **Headless Macs** (no display, no built-in camera).
- Any case where the camera lives across the room on a WiFi link.

`AVCaptureDevice` does not enumerate network cameras — this is an AVFoundation
design boundary, not a bug. A WiFi IP camera never appears as a capture device,
so the `AVCaptureSession + AVCaptureDeviceInput` path in `PresenceChecker`'s
`runCapture` cannot open it. We need a parallel capture path that pulls a frame
over the network, then hands it to the same Vision detection that already works.

The good news: the detection layer is already decoupled.
`PresenceChecker.detectFace(in:)` (`Sources/PresenceChecker.swift:126`) takes a
`CVPixelBuffer` and does not care where the frame came from. Only the capture
half needs a new implementation.

---

## 2. Hardware: ESP32-CAM is the sweet spot

Attention's requirements happen to land exactly on what an ESP32 camera module
is good at:

- One frame per check, not 30 fps streaming.
- Low resolution is fine — `VNDetectFaceRectangles` cares about *face
  proportion in the frame*, not absolute pixel count. QVGA (320×240) is
  sufficient for a user seated at a desk.
- Hardware JPEG encoding on the ESP32 → MJPEG over HTTP, which is the cheapest
  protocol for the Mac side to consume (pure system frameworks, no FFmpeg).

### 2.1 Candidate modules

| Module | Price | Camera | Notes |
|---|---|---|---|
| **ESP32-CAM (AI-Thinker, OV2640)** | ¥45–60 | 2 MP, HW JPEG | Recommended. Cheapest, most examples. No USB — needs a UART adapter to flash. Tight PSRAM. |
| **ESP32-S3-CAM (OV3660)** | ¥80–105 | 3 MP, 940 nm IR | Next choice. More PSRAM/SRAM, USB-C direct flash. OV3660 has IR sensitivity — better in dim light. |
| **XIAO ESP32S3 Sense** | ~¥90 | OV3660 | Tiny form factor, good for enclosure work. |

### 2.2 Firmware

Don't write from scratch. Two off-the-shelf starting points both expose an
HTTP endpoint:

- **Arduino `CameraWebServer`** example (esp32 board package) — ships
  `/stream` (MJPEG) and `/capture` (single JPEG).
- **espressif/esp-who** `camera_web_server` — same shape.

Firmware responsibilities are just three: join WiFi, init camera, serve HTTP.

### 2.3 Cost (full kit)

| Item | Price |
|---|---|
| ESP32-CAM AI-Thinker (OV2640 + flash baseboard) | ¥50–70 |
| USB-TTL adapter (CH340, for flashing) | ¥10 |
| Dupont wires / enclosure (optional) | ¥10–20 |
| **Total** | **¥70–100** |

---

## 3. Protocol: prefer single-frame `/capture` over streaming

Two HTTP shapes are possible:

| Shape | ESP load | Mac load | Fit for Attention |
|---|---|---|---|
| **`GET /capture` → one JPEG** | Idle between checks | One GET + decode per check | **Preferred.** Matches "rarely, only when about to sleep." |
| `/stream` → multipart MJPEG | Continuous capture | Parse boundary, decode frames | Overkill; keeps the camera hot between checks. |

Attention triggers a check *only at the sleep edge* (see `design-notes.md` §
on the edge-triggered model). The camera should be off the vast majority of
the time. `/capture` makes the ESP serve one JPEG and go quiet — this is the
right shape. Reserve `/stream` only if we later want a "preview" feature in
the menu.

**Frame size:** QVGA (320×240) or VGA (640×480). Do not chase 1080p — it taxes
the ESP32, bloats the JPEG, slows LAN transfer + Mac decode, and tightens the
detection timeout for zero detection benefit at desk distance.

---

## 4. Architecture: a parallel `PresenceDetecting` implementation

The coordinator already depends on the protocol, not the concrete class
(`Sources/AppCoordinator.swift:47`):

```swift
init(clock: IdleClock, asserter: Asserter, presence: PresenceDetecting, ...)
```

So adding a network source is **additive** — the state machine, power
assertion, timers, and menu UI do not change. We add one new file and change
one assembly point.

```
┌─────────────────┐    WiFi/LAN      ┌──────────────────────┐
│  ESP32-CAM      │ ───────────────▶ │  Mac (Attention)     │
│  OV2640         │  GET /capture    │                      │
│  HW JPEG encode │  → one JPEG      │  NetworkPresence     │
│  HTTP server    │                  │  Checker             │
└─────────────────┘                  │   ↓ GET JPEG         │
        ¥50                          │   ↓ CGImageSource     │
                                     │   ↓ CVPixelBuffer     │
                                     │   ↓ detectFace() ← reused, unmodified
                                     │  → Bool               │
                                     └──────────────────────┘
```

### 4.1 New file: `Sources/NetworkPresenceChecker.swift`

```swift
final class NetworkPresenceChecker: PresenceDetecting {
    // configurable endpoint, e.g. http://192.168.1.42/capture
    let endpoint: URL
    let session: URLSession
    let timeout: TimeInterval  // see §6.1

    func check(completion: @escaping (Result<Bool, Swift.Error>) -> Void) {
        // 1. URLSession GET endpoint → Data (JPEG)
        // 2. CGImageSourceCreateWithData → CGImage
        // 3. CGImage → CVPixelBuffer
        // 4. self.detectFace(in: pixelBuffer, finish:)  ← copied as-is
    }
}
```

`detectFace(in:finish:)` is copied verbatim from `PresenceChecker.swift:126` —
it is pure Vision and has no AVFoundation dependency. (If we want to avoid the
duplication, extract it to a shared `FaceDetector` helper; that refactor is
orthogonal and can happen later.)

### 4.2 The only existing code that changes: the assembly point

Wherever the app currently does `PresenceChecker(...)` and injects it into the
coordinator, add a branch:

- Network camera URL configured → `NetworkPresenceChecker`
- No URL, local camera present → `PresenceChecker` (the `v0.1.0` path, unchanged)
- Neither → state machine's existing `inputOnly` fallback (`Sources/Models.swift:11`)

This keeps `v0.1.0` behavior byte-identical when no network camera is
configured.

---

## 5. Contract alignment: `isUnavailable` must match

`PresenceChecker.Error.isUnavailable` (`PresenceChecker.swift:24`) classifies
errors, and the coordinator branches on it (`AppCoordinator.swift:226`):

```swift
case .noCamera, .authorizationDenied: return true   // permanent → fall back to inputOnly
case .captureFailed, .timeout: return false          // transient → retry next edge
```

`NetworkPresenceChecker` must honor the same semantics so the state machine's
fallback / retry logic applies without modification:

| Network condition | Maps to | `isUnavailable` | Coordinator behavior |
|---|---|---|---|
| Endpoint URL not configured | `.noCamera` | `true` | permanent → `inputOnly` |
| Connection refused / host unreachable | `.noCamera` | `true` | permanent → `inputOnly` (camera is down/off) |
| HTTP timeout / JPEG decode failure / 5xx | `.timeout` / `.captureFailed` | `false` | transient → retry next idle edge |
| Successful frame, no face | success(`false`) | — | `.releasing` |

The one subtlety: "connection refused" is ambiguous — it could mean the camera
is off (permanent) or briefly rebooting (transient). For a first cut, treat
hard connection failures as permanent (the camera is genuinely unreachable);
if real-world telemetry shows spurious flaps, soften to transient with a
retry-count threshold. Note this in `design-notes.md` once we have data.

### 5.1 TCC permissions

`PresenceChecker` gates on `AVCaptureDevice.authorizationStatus(for: .video)`
(`PresenceChecker.swift:53`). A network source does **not** touch AVFoundation,
so it does not need camera TCC permission at all. `NetworkPresenceChecker`
must skip that gate entirely — there is no prompt, no Settings entry to revoke.

---

## 6. Optimizations & integration notes

### 6.1 Widen the timeout

`PresenceChecker` hardcodes `timeout = 6` (`PresenceChecker.swift:36`) sized
for AVCaptureSession cold-start + auto-exposure settle. The network path has
no session cold-start, but adds HTTP RTT + JPEG decode. Use **8–10 s** for
`NetworkPresenceChecker`. Keep it a property, not a magic constant.

### 6.2 Keep the one-shot completion guard

`PresenceChecker.check` uses an `NSLock` + `hasCompleted` guard
(`PresenceChecker.swift:42`) because both the timeout and an in-flight frame
can fire. The network path has the same race (timeout vs. URLSession
completion). Copy the guard verbatim — the coordinator's `apply()` must see
exactly one result.

### 6.3 No streaming, no retention — preserve the privacy story

The README's privacy section ("a single video frame ... discarded
immediately ... never sent anywhere") is currently accurate for the local
path. The network path changes one thing: **the frame transits the LAN from
the ESP32 to the Mac**. For a self-hosted camera on a private network this is
acceptable, but the README wording must be updated honestly — it cannot claim
"never sent anywhere" when the frame crosses a network link. The
*discarded-immediately / never-written-to-disk / emits-only-Bool* properties
still hold and should be kept as the core of the privacy claim.

### 6.4 Configuration surface

The menu currently has no settings. We need somewhere to put the camera URL.
Options, in increasing complexity:

1. **UserDefaults + a menu text field** — simplest, good enough for v0.2.0.
2. A small settings window.
3. A config file.

Recommend (1) for the first cut. Store `networkCameraURL: String?` in
UserDefaults; the menu gets a "Set network camera…" item that prompts for a
URL. Empty/invalid → fall back to local camera.

### 6.5 Lighting — the most likely real-world failure

ESP32-CAM's OV2640 is poor in low light, and "screen about to sleep" often
coincides with low ambient light (watching video with lights off). If the
camera can't see a face, attention will misjudge "no one present" and release
the assertion — the screen sleeps while you're still watching. Mitigations:

- Prefer OV3660 (940 nm IR sensitivity) over OV2640 for dim environments.
- Consider a module with IR LED fill light if the use case is regularly dark.
- This is a hardware property, not fixable in software — document it as a
  known limitation, don't try to "fix" it in the detector.

### 6.6 WiFi reliability

ESP32-CAM WiFi antennas are notoriously weak (cheap modules without shielding
flap on distance). Symptom: occasional `timeout` → "Last check: inconclusive"
in the menu. Not fatal (state machine retries), but degrades UX. Buy a
shielded module; place the camera within solid signal range of the AP.

### 6.7 Power

ESP32-CAM peaks ~200 mA+ while capturing. A weak USB supply causes resets.
Use a known-good USB port or dedicated 5 V supply. Not a software concern.

### 6.8 BLE is unused

ESP32-CAM has Bluetooth, but this design is Mac-pulled over HTTP/WiFi. BLE
bandwidth is insufficient for image transfer and adds nothing here. Ignore it
unless we later want BLE-based WiFi provisioning (out of scope for v0.2.0).

---

## 7. Implementation plan (when hardware is ready)

1. **Hardware validation (no attention code).** Buy one ESP32-CAM, flash
   `CameraWebServer`, confirm `http://<ip>/capture` returns a JPEG and
   `/stream` works in a browser. Decide QVGA vs VGA by eyeballing face size
   at desk distance.
2. **Write `NetworkPresenceChecker.swift`** behind `PresenceDetecting`, with
   the `isUnavailable` contract from §5. Use TDD — the protocol makes this
   cleanly testable with a mock URLSession.
3. **Wire the assembly point** (§4.2) with a UserDefaults-backed URL.
4. **Add the menu item** for setting the URL (§6.4).
5. **Update README privacy wording** (§6.3) and Requirements.
6. **End-to-end verify**: face in frame at the sleep edge → screen holds; walk
   away → screen sleeps on the normal timer. Check the "Sleeps intercepted"
   counter increments.
7. Tag `v0.2.0`.

Brainstorming (per the project's superpowers workflow) should precede step 2 —
there are open choices (single-frame `/capture` vs `/stream`, URL config UI,
fallback ordering) worth pinning down before writing code.

---

## 8. Open questions

- **Multiple network cameras?** Out of scope for v0.2.0. The protocol allows
  it later by making `endpoint` a list and picking the first reachable.
- **Auth on the camera endpoint?** ESP32 `CameraWebServer` has none by
  default. On a private LAN this is fine; if exposed further, add HTTP basic
  auth — `URLSession` handles it natively. Defer until asked.
- **mDNS instead of IP?** `esp32-cam.local` would survive DHCP IP changes.
  ESP32 supports mDNS; cheap robustness win, low effort. Candidate for v0.2.0
  if time allows.

---

## 9. References

### ESP32 firmware / drivers
- `CameraWebServer` Arduino example (ships `/capture` + `/stream`):
  https://github.com/espressif/arduino-esp32/tree/master/libraries/ESP32/examples/Camera/CameraWebServer
- `esp-who` official vision examples (`camera_web_server`):
  https://github.com/espressif/esp-who
- `esp32-camera` driver library (OV2640 / OV3660 support):
  https://github.com/espressif/esp32-camera

### Apple frameworks (Mac side)
- `VNDetectFaceRectanglesRequest` (reused as-is from `PresenceChecker`):
  https://developer.apple.com/documentation/vision/vndetectfacerectanglesrequest
- `CGImageSourceCreateWithData` (JPEG → `CGImage`):
  https://developer.apple.com/documentation/imageio/1464978-cgimagesourcecreatewithdata
- `CVPixelBufferCreateWithBytes` (`CGImage` → `CVPixelBuffer` for Vision):
  https://developer.apple.com/documentation/corevideo/1465068-cvpixelbuffercreatewithbytes
