# Attention

A macOS menu-bar app that keeps your screen awake **only when you're actually in front of it**.

**Built for vibe coding.** When you pair with an AI coding agent, you spend long stretches reading diffs, watching it work, and thinking about your next prompt — hands off the keyboard. macOS reads that as "idle" and sleeps the display right in the middle of a generation. Attention sees your face and keeps the screen on; walk away and it lets the Mac sleep on schedule. It is the missing presence layer between you and your agent.

Unlike Caffeine or Amphetamine (which hold the screen awake unconditionally), Attention detects your presence with the camera and lets the system sleep when nobody is there — saving energy without making you remember to toggle anything.

## How it works

**It does not poll the camera.** Attention watches the system idle time and triggers a single-frame camera face-detection check **only at the edge of display sleep**:

- You're typing / moving the mouse → you're obviously present → the screen stays on, the camera never runs.
- You've been idle and the display is about to sleep → Attention grabs one frame and runs Vision detection for a face **or** a body.
- Person detected → hold the screen awake a bit longer, then re-check.
- Nobody there → let the system sleep on its normal timer.

This collapses camera usage from "every N seconds" to "rarely, only when about to sleep" — which keeps CPU/energy low and makes the camera-indicator flashing nearly imperceptible.

## Privacy

- A single video frame is grabbed, handed to the Vision framework, and **discarded immediately**. It is **never written to disk, never sent anywhere, never retained** beyond the ~hundreds-of-milliseconds detection window.
- The app emits only a `Bool` (person present / absent) — no image data ever reaches the UI or logs.
- `PresenceChecker` (`Sources/PresenceChecker.swift`) is the sole camera touchpoint and is short enough to audit by reading it.
- Camera access requires the standard macOS TCC prompt; you can revoke it any time in System Settings → Privacy & Security → Camera.

## Requirements

- macOS 13.0 (Ventura) or later
- A built-in or external camera
- Xcode 26 (to build from source) — or just download a release `.app`

## Build from source

This project uses [XcodeGen](https://github.com/yonaskolb/XcodeGen) — the `.xcodeproj` is generated, not checked in.

```bash
brew install xcodegen        # if you don't have it
xcodegen generate            # generates Attention.xcodeproj from project.yml
open Attention.xcodeproj     # build & run in Xcode
```

Or from the command line:

```bash
xcodegen generate
xcodebuild build -scheme Attention -destination 'platform=macOS' -derivedDataPath build/DerivedData
open build/DerivedData/Build/Products/Debug/Attention.app
```

## Run the tests

```bash
xcodebuild test -scheme Attention -destination 'platform=macOS' -derivedDataPath build/DerivedData
```

## Panel & menu

**Left-click** the menu-bar icon to open the panel (opening the app again — e.g. via Spotlight — shows it too, handy when the icon is crowded out of a full menu bar):

- Current state with a plain-language description and a status dot
- Live countdown — time until the system display-sleep timer fires (or, while a face is being held awake, time until the next re-check)
- **Last check** (when + result), **display sleep** threshold, **sleeps intercepted today**
- **Run check now**, presence-checking toggle, launch-at-login toggle

**Right-click** for the classic menu:

- **Status line** — current state (Active / Holding awake — face detected / Idle / …)
- **Last check** — when the last presence check ran and its result (face / no-face / inconclusive)
- **Display sleep** — the system `displaysleep` timeout read from `pmset`
- **Sleeps intercepted today** — how many times Attention held the screen awake after detecting a face at the sleep edge today (resets at local midnight)
- **Run check now** (`⌘R`) — force a single presence check (the dev/test harness)
- **Re-read display sleep setting** — refresh the cached `displaysleep` value
- **Disable check** / **Enable check** (`⌘C`) — temporarily turn presence checking off (the system then sleeps normally; the lid-close / display-sleep behavior is unaffected)
- **Launch at login** — register/unregister the app as a macOS login item (SMAppService); when on, it appears in System Settings → General → Login Items
- **Quit** (`⌘Q`)

The menu-bar icon is a coffee cup (keeping awake) or a moon (may sleep) — monochrome SF Symbol template images.

## Behavior notes

- **Lid close / clamshell** — sleeps normally. The app holds an idle-class power assertion (`PreventUserIdleDisplaySleep`) which does not block clamshell sleep.
- **Display asleep (no lid)** — checks pause: no polling, no camera. The camera is pointless in the dark. Resumes when the display wakes.
- **Manual disable** — releases the assertion; the system sleeps on its normal timers.
- **Camera unavailable** (denied / no hardware) — falls back to "input-only": holds the screen awake while you're actively inputting, releases on real idle.
- **Reading a phone / book — partial.** Detection is face **or** body rectangle. A side profile or head turned to talk still fires the body fallback, so the screen stays on. But head-down reading at the built-in camera puts only head-and-shoulders in frame — the torso is out of frame, so body detection misses too, and the screen may still sleep. (An external or angled camera would fix this.)

See [`docs/design-notes.md`](docs/design-notes.md) for the full design decisions, root-cause fixes, and verified runtime behavior.

## Configuration

Timing constants live in `Sources/Models.swift` (`Timing`):

| Constant | Default | Meaning |
|----------|---------|---------|
| `idlePollInterval` | 5s | Short poll interval near the sleep edge |
| `longPollInterval` | 30s | Long poll interval when idle is far from the edge |
| `sleepLeadTime` | 20s | How far before the display-sleep threshold to arm |
| `reassessInterval` | 120s | How long to hold awake after a face, then re-check |
| `noFaceGrace` | 0s | Grace before releasing on no-face (0 = release immediately) |

## Project layout

```
App/        — @main NSApplicationDelegate, LSUIElement app, Info.plist (via project.yml)
Sources/    — State machine, coordinator, idle/camera/power modules (all behind protocols)
UI/         — Menu-bar controller + status publisher (AppKit)
Tests/      — XCTest unit tests (state machine, idle, sleep, power, coordinator)
docs/       — design spec, design notes, verification checklist
project.yml — XcodeGen spec (source of truth for the .xcodeproj)
```

## Status

Early / demand-validation. Not signed or notarized — see [Install from a release](#install-from-a-release) below. Not on the App Store.

## Install from a release

Download the latest `.dmg` from [Releases](../../releases), drag `Attention.app` to `/Applications`.

> **First launch (unsigned build):** because the release is not notarized, macOS Gatekeeper will warn "cannot be opened because the developer cannot be verified." To open it:
> - In Finder, right-click `Attention.app` → **Open** → in the dialog, click **Open**.
> - Or in Terminal: `xattr -d com.apple.quarantine /Applications/Attention.app`
>
> This is a one-time step; subsequent opens work normally. (Notarized builds will remove this friction in the future.)

## License

[MIT](LICENSE)
