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

        menuController = MenuBarController(coordinator: coordinator)
        Logger.attention.info("Attention launched")
    }

    func applicationWillTerminate(_ notification: Notification) {
        coordinator?.stop()
    }
}
