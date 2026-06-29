# Attention — Verification Checklist

**Build:** `1768b76` (Task 9 head; the code the verified `.app` was built from)
**Date:** 2026-06-29
**Machine:** MacBook Pro (Mac17,2), Apple M5, 32 GB — macOS 26.5.1 (kernel 25.5.0)
**Built .app:** `build/DerivedData/Build/Products/Debug/Attention.app`

> **Automated smoke test (done by builder):** the `.app` was built (`** BUILD SUCCEEDED **`),
> launched with `open`, confirmed running (`pgrep -x Attention` → PID alive, stable for ~6s, no
> startup crash), and quit cleanly (`tell application "Attention" to quit` → process exited).
> The app is `LSUIElement` (menu-bar only, no Dock icon). On launch it starts in `.active`, holds
> the IOKit power assertion, and polls idle every 5s; it does **not** touch the camera until idle
> approaches the display-sleep threshold (~5 min), so the brief smoke launch did not trigger any
> camera/TCC prompt.

---

## Functional

> **Manual steps — to be performed by the user.** Check each box after performing it.
> Build the `.app` (`xcodegen generate && xcodebuild build -scheme Attention -destination 'platform=macOS' -derivedDataPath build/DerivedData`),
> then `open build/DerivedData/Build/Products/Debug/Attention.app`. The 👁 menu-bar icon should
> appear; no Dock icon. Use the "Run check now" menu item as the test harness (first use triggers
> the macOS camera permission prompt — approve it).

- [ ] Menu-bar icon appears; no Dock icon.
- [ ] First-run camera prompt appears; approval works.
- [ ] "Run check now" with face → "Holding awake"; screen stays on.
- [ ] No face → "Releasing (grace)" → 60s later "Idle"; screen sleeps on timer.
- [ ] Mouse move during idle → "Active"; no camera activation (no green dot flash).
- [ ] `displaysleep=0` (set via `pmset -a displaysleep 0`) → "Display never sleeps — app idle"; no checks run.

## KPIs (1-hour reading session: sit reading, no input)

> **Manual steps — to be performed by the user.** Over a 1-hour reading session with no input,
> measure the following via Activity Monitor and record the values in the blanks. If any KPI misses
> its target, file the gap as a follow-up — do **not** claim success.

- [ ] RAM (Activity Monitor, Memory tab): active ____ MB (target < 60), idle ____ MB (target < 30).
- [ ] CPU (Activity Monitor, CPU tab): average ____ % (target < 0.1% idle), peak during check ____ % (target < 5%).
- [ ] Energy Impact (Activity Monitor, Energy tab): ____ (target: not "High").
- [ ] Battery: start ____ %, end ____ %, delta ____ % (target < 2% vs baseline).
- [ ] Camera duty cycle: green-dot observed roughly once per ____ min (target: ~once per display-sleep window, i.e. rare).
