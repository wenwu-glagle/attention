import AppKit

final class MenuBarController: NSObject, NSMenuDelegate {
    private let statusItem: NSStatusItem
    private let coordinator: AppCoordinator
    private let status = StatusPublisher()
    private var stateItem: NSMenuItem!
    private var lastCheckItem: NSMenuItem!

    init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        statusItem.button?.title = iconTitle()
        coordinator.stateChanged = { [weak self] state in
            // Coordinator posts from various queues; hop to main before touching AppKit.
            DispatchQueue.main.async { self?.handleStateChange(state) }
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

        menu.addItem(.separator())

        let checkNow = NSMenuItem(title: "Run check now",
                                  action: #selector(runCheckNow), keyEquivalent: "r")
        checkNow.target = self
        menu.addItem(checkNow)

        let resleep = NSMenuItem(title: "Re-read display sleep setting",
                                 action: #selector(refreshDisplaySleep), keyEquivalent: "")
        resleep.target = self
        menu.addItem(resleep)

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
        statusItem.button?.title = iconTitle()
    }

    // MARK: - State changes

    private func handleStateChange(_ state: AppState) {
        // A check just completed when we enter holding (face) or releasing (no face).
        if state == .holding {
            status.recordCheck(faceDetected: true)
        } else if state == .releasing {
            status.recordCheck(faceDetected: false)
        }
        status.update(state: state)
        // Update live (the menu may be open during a transition).
        stateItem.title = stateTitle()
        lastCheckItem.title = lastCheckTitle()
        statusItem.button?.title = iconTitle()
    }

    // MARK: - Titles

    private func stateTitle() -> String {
        switch status.state {
        case .active: return "Active — user present"
        case .arming: return "Arming — about to check"
        case .checking: return "Checking presence…"
        case .holding: return "Holding awake — face detected"
        case .releasing: return "Releasing — no face (grace)"
        case .idle: return "Idle — system may sleep"
        case .inputOnly: return "Camera unavailable — holding on input"
        case .paused: return "Display never sleeps — app idle"
        }
    }

    private func lastCheckTitle() -> String {
        guard let date = status.lastCheckDate else { return "Last check: —" }
        let faceText = (status.lastCheckFaceDetected == true) ? "face detected ✓" : "no face"
        let formatter = RelativeDateTimeFormatter()
        let relative = formatter.localizedString(for: date, relativeTo: Date())
        return "Last check: \(relative) — \(faceText)"
    }

    private func iconTitle() -> String {
        // active/standby per spec: dimmed when the assertion is released.
        switch status.state {
        case .idle, .paused: return "·"
        default: return "👁"
        }
    }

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

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
