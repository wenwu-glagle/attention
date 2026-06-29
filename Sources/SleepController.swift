import Foundation
import os

/// Idempotently holds or releases the power assertion based on the desired state.
/// Tracks a single live handle; setHeld(true) when already held is a no-op.
final class SleepController {
    private let asserter: Asserter
    private var handle: AssertionHandle?

    init(asserter: Asserter) {
        self.asserter = asserter
    }

    var isHeld: Bool { handle != nil }

    /// Set whether the power assertion should be held. Idempotent.
    func setHeld(_ held: Bool) {
        if held {
            guard handle == nil else { return }
            do {
                handle = try asserter.create()
                Logger.attention.info("Power assertion held")
            } catch {
                Logger.attention.error("Failed to create power assertion: \(error.localizedDescription, privacy: .public)")
                handle = nil
            }
        } else {
            guard let h = handle else { return }
            asserter.release(h)
            handle = nil
            Logger.attention.info("Power assertion released")
        }
    }
}
