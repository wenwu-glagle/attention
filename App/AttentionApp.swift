import AppKit
import os

@main
struct AttentionApp {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory) // no Dock icon (LSUIElement also set)
        app.run()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var coordinator: AppCoordinator!
    private var menuController: MenuBarController!

    func applicationDidFinishLaunching(_ notification: Notification) {
        let clock = CGEventIdleClock()
        let asserter = IOKitAsserter()
        let presence = PresenceChecker()

        // Start with a default display-sleep; refresh asynchronously.
        let coordinator = AppCoordinator(
            clock: clock,
            asserter: asserter,
            presence: presence,
            displaySleepSeconds: 300
        )
        coordinator.refreshDisplaySleep()
        coordinator.start()
        self.coordinator = coordinator

        let counter = InterceptionCounter(
            storage: DefaultsCounterStorage(),
            now: { Date() }
        )
        menuController = MenuBarController(coordinator: coordinator, counter: counter)

        // Stop polling/checking while the display is asleep (lid close or
        // display-sleep fired): the camera is covered/pointless in the dark.
        // Resume when the display wakes.
        let workspace = NSWorkspace.shared
        workspace.notificationCenter.addObserver(
            self, selector: #selector(screenDidSleep),
            name: NSWorkspace.screensDidSleepNotification, object: nil)
        workspace.notificationCenter.addObserver(
            self, selector: #selector(screenDidWake),
            name: NSWorkspace.screensDidWakeNotification, object: nil)

        Logger.attention.info("Attention launched")
    }

    @objc private func screenDidSleep() {
        Logger.attention.info("Display slept — pausing checks")
        coordinator.setScreenAwake(false)
    }

    @objc private func screenDidWake() {
        Logger.attention.info("Display woke — resuming")
        coordinator.setScreenAwake(true)
    }

    func applicationWillTerminate(_ notification: Notification) {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        coordinator?.stop()
    }
}
