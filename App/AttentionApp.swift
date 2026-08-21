import AppKit
import AVFoundation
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
        // Re-read pmset on wake: the user may have changed the display-sleep
        // setting while the screen was off (or the app was paused on
        // displaysleep=0). One pmset run per wake is negligible, and it keeps
        // the cached threshold (and the paused self-heal) current without a
        // manual "Re-read display sleep setting".
        coordinator.refreshDisplaySleep()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        Logger.attention.info("App became active")
        // Self-heal after a delayed camera grant: if the user authorized the
        // camera in System Settings while the app was stuck in .inputOnly,
        // re-entering the app emits .cameraBecameAvailable and resumes detection
        // (no relaunch needed). The coordinator no-ops unless the status actually
        // flipped to authorized while it's in .inputOnly.
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        coordinator.reevaluateCameraAuthorization(status)
        // Spotlight/Finder "open Attention" on the already-running app activates
        // it (LSUIElement apps don't get the classic reopen event on this macOS).
        // That activation is the user's way back in when the menu-bar icon is
        // crowded out of sight — show the panel window, unless one is already
        // on screen. Launch-at-login starts the app in the background, so the
        // window does not pop at login.
        if let menuController, !menuController.hasVisiblePanel {
            menuController.showPanelWindow()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        coordinator?.stop()
    }
}
