import AppKit

final class MenuBarController: NSObject, NSMenuDelegate {
    private let statusItem: NSStatusItem
    private let coordinator: AppCoordinator
    private let status = StatusPublisher()
    private var stateItem: NSMenuItem!
    private var lastCheckItem: NSMenuItem!
    private var displaySleepItem: NSMenuItem!
    private var toggleItem: NSMenuItem!

    init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        statusItem.button?.image = iconImage()
        coordinator.stateChanged = { [weak self] state in
            // Coordinator posts from various queues; hop to main before touching AppKit.
            DispatchQueue.main.async { self?.handleStateChange(state) }
        }
        coordinator.checkCompleted = { [weak self] outcome in
            DispatchQueue.main.async { self?.handleCheckCompleted(outcome) }
        }
        buildMenu()
    }

    private func buildMenu() {
        let menu = NSMenu()
        menu.delegate = self

        let stateItem = NSMenuItem(title: stateTitle(), action: nil, keyEquivalent: "")
        menu.addItem(stateItem)
        self.stateItem = stateItem

        let lastCheckItem = NSMenuItem(title: lastCheckTitle(), action: nil, keyEquivalent: "")
        menu.addItem(lastCheckItem)
        self.lastCheckItem = lastCheckItem

        let displaySleepItem = NSMenuItem(title: displaySleepTitle(), action: nil, keyEquivalent: "")
        menu.addItem(displaySleepItem)
        self.displaySleepItem = displaySleepItem

        menu.addItem(.separator())

        let checkNow = NSMenuItem(title: "Run check now",
                                  action: #selector(runCheckNow), keyEquivalent: "r")
        checkNow.target = self
        menu.addItem(checkNow)

        let resleep = NSMenuItem(title: "Re-read display sleep setting",
                                 action: #selector(refreshDisplaySleep), keyEquivalent: "")
        resleep.target = self
        menu.addItem(resleep)

        // Manual checking toggle: label flips based on current state.
        let toggle = NSMenuItem(title: toggleCheckTitle(),
                                action: #selector(toggleChecking), keyEquivalent: "c")
        toggle.target = self
        menu.addItem(toggle)
        self.toggleItem = toggle

        menu.addItem(.separator())

        let quit = NSMenuItem(title: "Quit Attention", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        statusItem.menu = menu
    }

    // MARK: - NSMenuDelegate

    /// Re-render when the menu opens so titles are always current.
    func menuNeedsUpdate(_ menu: NSMenu) {
        stateItem.title = stateTitle()
        lastCheckItem.title = lastCheckTitle()
        displaySleepItem.title = displaySleepTitle()
        toggleItem.title = toggleCheckTitle()
        statusItem.button?.image = iconImage()
    }

    // MARK: - State changes

    private func handleStateChange(_ state: AppState) {
        status.update(state: state)
        // Update live (the menu may be open during a transition).
        stateItem.title = stateTitle()
        lastCheckItem.title = lastCheckTitle()
        displaySleepItem.title = displaySleepTitle()
        toggleItem.title = toggleCheckTitle()
        statusItem.button?.image = iconImage()
    }

    private func handleCheckCompleted(_ outcome: CheckOutcome) {
        status.recordCheck(outcome)
        lastCheckItem.title = lastCheckTitle()
    }

    // MARK: - Titles

    private func stateTitle() -> String {
        switch status.state {
        case .active: return "Active — recent input (assumed present)"
        case .arming: return "Arming — about to check presence"
        case .checking: return "Checking presence…"
        case .holding: return "Holding awake — face detected"
        case .releasing: return "No face detected — grace period"
        case .idle: return "Idle — system may sleep"
        case .inputOnly: return "Camera unavailable — holding on input"
        case .paused: return "Display never sleeps — app idle"
        case .disabled: return "Checking off — system sleeps normally"
        case .screenOff: return "Display off — checks paused"
        }
    }

    /// Toggle item label: shows the action available, not the current state.
    /// When checking is ON, offer to disable; when OFF, offer to enable.
    private func toggleCheckTitle() -> String {
        status.state == .disabled ? "Enable check" : "Disable check"
    }

    private func lastCheckTitle() -> String {
        guard let date = status.lastCheckDate else { return "Last check: —" }
        let faceText: String
        switch status.lastCheckOutcome {
        case .faceDetected: faceText = "face detected ✓"
        case .noFace: faceText = "no face"
        case .inconclusive: faceText = "inconclusive (check failed)"
        case .none: faceText = "—"
        }
        let formatter = RelativeDateTimeFormatter()
        let relative = formatter.localizedString(for: date, relativeTo: Date())
        return "Last check: \(relative) — \(faceText)"
    }

    /// Shows the system display-sleep timeout read from pmset, so the user can
    /// see the threshold the app is counting down to. "never" when disabled.
    private func displaySleepTitle() -> String {
        let seconds = coordinator.currentDisplaySleepSeconds
        if seconds <= 0 { return "Display sleep: never" }
        let minutes = Int((seconds / 60).rounded())
        if minutes >= 1 {
            return "Display sleep: \(minutes) min"
        }
        return "Display sleep: \(Int(seconds)) s"
    }

    /// Menu-bar icon as a monochrome template image (renders white, adapts to
    /// the menu bar appearance — no emoji). Coffee cup = keeping the screen
    /// awake (assertion held), the same convention as Caffeine/Amphetamine;
    /// moon = not holding, system may sleep. Avoids the surveillance feel of
    /// an eye icon.
    private func iconImage() -> NSImage {
        let holding = status.state.holdsAssertion
        let symbolName = holding ? "cup.and.saucer" : "moon"
        let base = NSImage(systemSymbolName: symbolName,
                           accessibilityDescription: holding ? "Attention: keeping awake" : "Attention: may sleep")!
        let configured = base.withSymbolConfiguration(symbolConfig) ?? base
        configured.isTemplate = true
        return configured
    }

    private let symbolConfig = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)

    // MARK: - Actions

    @objc private func runCheckNow() {
        // Only meaningful from active/arming (drives .checking via sleepReached).
        // From other states a forced check is a no-op to avoid harmful side
        // effects (e.g. .inputOnly -> .idle would release the assertion).
        switch status.state {
        case .active, .arming:
            coordinator.process(idleSeconds: coordinator.displaySleepSecondsForcedCheck())
        default:
            break
        }
    }

    @objc private func refreshDisplaySleep() {
        coordinator.refreshDisplaySleep()
    }

    @objc private func toggleChecking() {
        // Flip: if currently disabled, enable; otherwise disable.
        coordinator.setCheckingEnabled(status.state == .disabled)
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
