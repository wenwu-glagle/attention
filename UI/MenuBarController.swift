import AppKit
import SwiftUI
import os

final class MenuBarController: NSObject, NSMenuDelegate, NSPopoverDelegate {
    private let statusItem: NSStatusItem
    private let coordinator: AppCoordinator
    private let counter: InterceptionCounter
    private let status = StatusPublisher()
    /// The classic menu. Not attached to the status item permanently — it is
    /// mounted only for the duration of a right-click so the left-click stays
    /// free for the panel. Lazy because building it needs `self` (selectors).
    private lazy var menu: NSMenu = buildMenu()
    private let loginItem = LoginItemManager()
    private var stateItem: NSMenuItem!
    private var lastCheckItem: NSMenuItem!
    private var displaySleepItem: NSMenuItem!
    private var interceptionItem: NSMenuItem!
    private var toggleItem: NSMenuItem!
    private var launchAtLoginItem: NSMenuItem!
    private lazy var popover = makePopover()
    /// When the popover last closed, so the click that closed it (a transient
    /// popover closes on outside mouse-down, then the button still fires on
    /// mouse-up) doesn't immediately reopen it.
    private var popoverClosedAt: Date?
    /// Standalone panel window for the Spotlight/Finder "open" path. Kept so
    /// the window isn't released on close; recreated on each reopen so the
    /// countdown timer dies with it.
    private var panelWindow: NSPanel?

    init(coordinator: AppCoordinator, counter: InterceptionCounter) {
        self.coordinator = coordinator
        self.counter = counter
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        statusItem.button?.image = iconImage()
        // Left-click toggles the panel; right-click opens the classic menu.
        statusItem.button?.target = self
        statusItem.button?.action = #selector(statusItemClicked)
        statusItem.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        coordinator.stateChanged = { [weak self] state in
            // Coordinator posts from various queues; hop to main before touching AppKit.
            DispatchQueue.main.async { self?.handleStateChange(state) }
        }
        coordinator.checkCompleted = { [weak self] outcome in
            DispatchQueue.main.async { self?.handleCheckCompleted(outcome) }
        }
        // A sleep-edge face detection counts as one interception. The callback
        // arrives from the coordinator's lock queue; increment() is internally
        // locked, then hop to main to publish the new count to an open panel.
        coordinator.intercepted = { [weak self] in
            guard let self else { return }
            self.counter.increment()
            let count = self.counter.todayCount
            DispatchQueue.main.async { self.status.interceptionCount = count }
        }
        // Seed the panel's published values before any state change arrives.
        status.displaySleepSeconds = coordinator.currentDisplaySleepSeconds
        status.interceptionCount = counter.todayCount
        // Build the menu now too: handleStateChange touches its item outlets
        // and can run before a first right-click would have forced `menu`.
        _ = menu
    }

    private func buildMenu() -> NSMenu {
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

        return menu
    }

    // MARK: - Click routing

    @objc private func statusItemClicked() {
        if NSApp.currentEvent?.type == .rightMouseUp {
            // Classic pattern: temporarily attach the menu, synthesize a click
            // to open it, then detach so the left-click stays free for the panel.
            statusItem.menu = menu
            statusItem.button?.performClick(nil)
            statusItem.menu = nil
        } else {
            togglePanel()
        }
    }

    private func makePopover() -> NSPopover {
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        return popover
    }

    private func togglePanel() {
        if popover.isShown {
            popover.performClose(nil)
            return
        }
        showPanel()
    }

    /// Open the panel without toggling (no-op if already shown). Entry point
    /// for Spotlight/Finder "open Attention" while the app is running — the
    /// user's way back in when the menu-bar icon is crowded out of sight.
    func showPanel() {
        guard !popover.isShown else { return }
        // Skip the click that just closed the popover (transient close on
        // mouse-down, action fires on mouse-up) so it doesn't bounce back open.
        if let closed = popoverClosedAt, Date().timeIntervalSince(closed) < 0.25 { return }
        // Fresh hosting controller per open: the panel (and its 1 s countdown
        // timer) is released when the popover closes.
        let host = NSHostingController(rootView: PanelView(
            status: status,
            coordinator: coordinator,
            loginItem: loginItem
        ))
        popover.contentViewController = host
        popover.contentSize = NSSize(width: 320, height: host.view.fittingSize.height)
        if let button = statusItem.button {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
    }

    func popoverDidClose(_ notification: Notification) {
        popoverClosedAt = Date()
    }

    /// True when some panel surface is already on screen (menu popover or the
    /// reopen window) — used to decide whether an activation should show one.
    var hasVisiblePanel: Bool {
        popover.isShown || panelWindow?.isVisible == true
    }

    /// Present the panel as a standalone floating window at the top-right of
    /// the main display. Used for the Spotlight/Finder "open" path: the
    /// popover anchors to the status item, which may be crowded out of sight —
    /// a window is always visible. Recreated per open (timer released on close).
    func showPanelWindow() {
        if popover.isShown { popover.performClose(nil) }
        panelWindow?.close()
        let host = NSHostingController(rootView: PanelView(
            status: status,
            coordinator: coordinator,
            loginItem: loginItem
        ))
        let panel = NSPanel(contentViewController: host)
        panel.title = "Attention"
        panel.styleMask = [.titled, .closable]
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.center()
        panelWindow = panel
        // Order front BEFORE activating: activating makes the app key, which
        // fires applicationDidBecomeActive — by then the panel is already
        // visible, so its "show a panel on activation" guard no-ops instead
        // of creating a second window.
        panel.makeKeyAndOrderFront(nil)
        // The user explicitly opened the app — bring it forward and focus.
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    // MARK: - NSMenuDelegate

    /// Re-render when the menu opens so titles are always current.
    func menuNeedsUpdate(_ menu: NSMenu) {
        refreshMenuTitles()
        launchAtLoginItem.state = loginItem.isEnabled ? .on : .off
    }

    // MARK: - State changes

    private func handleStateChange(_ state: AppState) {
        status.update(state: state)
        status.displaySleepSeconds = coordinator.currentDisplaySleepSeconds
        // Update live (the menu may be open during a transition).
        refreshMenuTitles()
    }

    /// Re-render every dynamic menu title (and the bar icon).
    private func refreshMenuTitles() {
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
        status.state.localizedTitle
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
        let relative = Self.relativeFormatter.localizedString(for: date, relativeTo: Date())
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
    /// an eye icon. Falls back to a plain circle if the named symbol is
    /// missing on the running OS instead of trapping.
    private func iconImage() -> NSImage {
        let holding = status.state.holdsAssertion
        let symbolName = holding ? "cup.and.saucer" : "moon"
        let acc = holding
            ? NSLocalizedString("accessibility.awake", comment: "")
            : NSLocalizedString("accessibility.maySleep", comment: "")
        let base = NSImage(systemSymbolName: symbolName, accessibilityDescription: acc)
            ?? NSImage(systemSymbolName: "circle", accessibilityDescription: acc)
            ?? NSImage()
        let configured = base.withSymbolConfiguration(symbolConfig) ?? base
        configured.isTemplate = true
        return configured
    }

    private let symbolConfig = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)
    private static let relativeFormatter = RelativeDateTimeFormatter()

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
