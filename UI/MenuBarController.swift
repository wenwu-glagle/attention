import AppKit

final class MenuBarController {
    private let statusItem: NSStatusItem
    private let coordinator: AppCoordinator
    private let status = StatusPublisher()

    init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = "👁"

        coordinator.stateChanged = { [weak self] state in
            DispatchQueue.main.async { self?.status.update(state: state) }
        }
        buildMenu()
    }

    private func buildMenu() {
        let menu = NSMenu()

        let stateItem = NSMenuItem(title: stateTitle(), action: nil, keyEquivalent: "")
        stateItem.tag = 100
        menu.addItem(stateItem)

        let lastCheckItem = NSMenuItem(title: "Last check: —", action: nil, keyEquivalent: "")
        lastCheckItem.tag = 101
        menu.addItem(lastCheckItem)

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

    @objc private func runCheckNow() {
        // Force one check regardless of state, show result in menu.
        coordinator.process(idleSeconds: coordinator.displaySleepSecondsForcedCheck())
    }

    @objc private func refreshDisplaySleep() {
        coordinator.refreshDisplaySleep()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
