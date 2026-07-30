import AppKit
import os

final class MenuBarController: NSObject, NSMenuDelegate {
    private let statusItem: NSStatusItem
    private let coordinator: AppCoordinator
    private let counter: InterceptionCounter
    private let status = StatusPublisher()
    private var stateItem: NSMenuItem!
    private var lastCheckItem: NSMenuItem!
    private var displaySleepItem: NSMenuItem!
    private var interceptionItem: NSMenuItem!
    private var toggleItem: NSMenuItem!
    private var launchAtLoginItem: NSMenuItem!
    private let loginItem = LoginItemManager()

    init(coordinator: AppCoordinator, counter: InterceptionCounter) {
        self.coordinator = coordinator
        self.counter = counter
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
        // A sleep-edge face detection counts as one interception. The callback
        // arrives from the coordinator's lock queue; increment() is internally
        // locked, so no main hop is needed. The menu title refreshes the next
        // time the menu opens (menuNeedsChange) — no live push required.
        coordinator.intercepted = { [weak self] in self?.counter.increment() }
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

        let interceptionItem = NSMenuItem(title: interceptionTitle(), action: nil, keyEquivalent: "")
        menu.addItem(interceptionItem)
        self.interceptionItem = interceptionItem

        menu.addItem(.separator())

        let checkNow = NSMenuItem(title: NSLocalizedString("menu.runCheckNow", comment: ""),
                                  action: #selector(runCheckNow), keyEquivalent: "r")
        checkNow.target = self
        menu.addItem(checkNow)

        let resleep = NSMenuItem(title: NSLocalizedString("menu.rereadDisplaySleep", comment: ""),
                                 action: #selector(refreshDisplaySleep), keyEquivalent: "")
        resleep.target = self
        menu.addItem(resleep)

        // Manual checking toggle: label flips based on current state.
        let toggle = NSMenuItem(title: toggleCheckTitle(),
                                action: #selector(toggleChecking), keyEquivalent: "c")
        toggle.target = self
        menu.addItem(toggle)
        self.toggleItem = toggle

        // Launch-at-login toggle: a checkmark menu item reflecting SMAppService.
        let launchAtLogin = NSMenuItem(title: NSLocalizedString("menu.launchAtLogin", comment: ""),
                                       action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        launchAtLogin.target = self
        menu.addItem(launchAtLogin)
        self.launchAtLoginItem = launchAtLogin

        menu.addItem(.separator())

        let quit = NSMenuItem(title: NSLocalizedString("menu.quit", comment: ""),
                              action: #selector(quit), keyEquivalent: "q")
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
        interceptionItem.title = interceptionTitle()
        toggleItem.title = toggleCheckTitle()
        launchAtLoginItem.state = loginItem.isEnabled ? .on : .off
        statusItem.button?.image = iconImage()
    }

    // MARK: - State changes

    private func handleStateChange(_ state: AppState) {
        status.update(state: state)
        // Update live (the menu may be open during a transition).
        stateItem.title = stateTitle()
        lastCheckItem.title = lastCheckTitle()
        displaySleepItem.title = displaySleepTitle()
        interceptionItem.title = interceptionTitle()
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
        case .active: return NSLocalizedString("state.active", comment: "")
        case .arming: return NSLocalizedString("state.arming", comment: "")
        case .checking: return NSLocalizedString("state.checking", comment: "")
        case .holding: return NSLocalizedString("state.holding", comment: "")
        case .releasing: return NSLocalizedString("state.releasing", comment: "")
        case .idle: return NSLocalizedString("state.idle", comment: "")
        case .inputOnly: return NSLocalizedString("state.inputOnly", comment: "")
        case .paused: return NSLocalizedString("state.paused", comment: "")
        case .disabled: return NSLocalizedString("state.disabled", comment: "")
        case .screenOff: return NSLocalizedString("state.screenOff", comment: "")
        }
    }

    /// Toggle item label: shows the action available, not the current state.
    /// When checking is ON, offer to disable; when OFF, offer to enable.
    private func toggleCheckTitle() -> String {
        status.state == .disabled
            ? NSLocalizedString("menu.enableCheck", comment: "")
            : NSLocalizedString("menu.disableCheck", comment: "")
    }

    private func lastCheckTitle() -> String {
        guard let date = status.lastCheckDate else {
            return NSLocalizedString("lastCheck.none", comment: "")
        }
        let faceText: String
        switch status.lastCheckOutcome {
        case .faceDetected: faceText = NSLocalizedString("lastCheck.faceDetected", comment: "")
        case .noFace: faceText = NSLocalizedString("lastCheck.noFace", comment: "")
        case .inconclusive: faceText = NSLocalizedString("lastCheck.inconclusive", comment: "")
        case .none: faceText = "—"
        }
        let formatter = RelativeDateTimeFormatter()
        let relative = formatter.localizedString(for: date, relativeTo: Date())
        return String(format: NSLocalizedString("lastCheck.format", comment: ""), relative, faceText)
    }

    /// Shows the system display-sleep timeout read from pmset, so the user can
    /// see the threshold the app is counting down to. "never" when disabled.
    private func displaySleepTitle() -> String {
        let seconds = coordinator.currentDisplaySleepSeconds
        if seconds <= 0 { return NSLocalizedString("displaySleep.never", comment: "") }
        let minutes = Int(seconds / 60)
        if minutes >= 1 {
            return String(format: NSLocalizedString("displaySleep.minutes", comment: ""), minutes)
        }
        return String(format: NSLocalizedString("displaySleep.seconds", comment: ""), Int(seconds))
    }

    /// Today's interception count. Reads the counter (which lazily resets at
    /// local midnight), so this line both displays and rolls over the count.
    private func interceptionTitle() -> String {
        String(format: NSLocalizedString("interception.format", comment: ""), counter.todayCount)
    }

    /// Menu-bar icon as a monochrome template image (renders white, adapts to
    /// the menu bar appearance — no emoji). Coffee cup = keeping the screen
    /// awake (assertion held), the same convention as Caffeine/Amphetamine;
    /// moon = not holding, system may sleep. Avoids the surveillance feel of
    /// an eye icon.
    private func iconImage() -> NSImage {
        let holding = status.state.holdsAssertion
        let symbolName = holding ? "cup.and.saucer" : "moon"
        let acc = holding
            ? NSLocalizedString("accessibility.awake", comment: "")
            : NSLocalizedString("accessibility.maySleep", comment: "")
        let base = NSImage(systemSymbolName: symbolName, accessibilityDescription: acc)!
        let configured = base.withSymbolConfiguration(symbolConfig) ?? base
        configured.isTemplate = true
        return configured
    }

    private let symbolConfig = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)

    // MARK: - Actions

    @objc private func runCheckNow() {
        // Forces a check from any pollable state (.active/.arming/.holding/
        // .releasing/.idle); a no-op where the camera can't run (.inputOnly/
        // .disabled/.screenOff/.paused) or a check is already in flight
        // (.checking). The state machine owns the gating — see StateMachine's
        // .forceCheck arms. Previously this only fired from .active/.arming,
        // so a second click after a face was found (.holding) was a silent
        // no-op.
        coordinator.forceCheck()
    }

    @objc private func refreshDisplaySleep() {
        coordinator.refreshDisplaySleep()
    }

    @objc private func toggleChecking() {
        // Flip: if currently disabled, enable; otherwise disable.
        coordinator.setCheckingEnabled(status.state == .disabled)
    }

    @objc private func toggleLaunchAtLogin() {
        // Flip the launch-at-login registration via SMAppService. On failure the
        // checkmark is left reflecting the real status (re-rendered on next open).
        do {
            try loginItem.setEnabled(!loginItem.isEnabled)
        } catch {
            Logger.attention.error("Failed to toggle launch at login: \(error.localizedDescription, privacy: .public)")
        }
        launchAtLoginItem.state = loginItem.isEnabled ? .on : .off
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
