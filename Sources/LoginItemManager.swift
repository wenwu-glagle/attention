import Foundation
import ServiceManagement

/// Wraps `SMAppService.mainApp` so the app can register itself as a
/// launch-at-login item. Thin layer over the macOS 13+ system API.
final class LoginItemManager {

    /// True when the login item is currently registered with the system.
    var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    /// Registers (`enabled == true`) or unregisters (`enabled == false`) the
    /// login item, skipping the call when the system already reports the
    /// desired status. Errors from `SMAppService` propagate to the caller.
    func setEnabled(_ enabled: Bool) throws {
        let service = SMAppService.mainApp
        if enabled {
            guard service.status != .enabled else { return }
            try service.register()
        } else {
            guard service.status == .enabled else { return }
            try service.unregister()
        }
    }
}
