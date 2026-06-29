import Foundation
import CoreGraphics

/// Returns seconds since the last user input (keyboard/mouse). Injectable for tests.
protocol IdleClock {
    func secondsSinceLastInput() -> TimeInterval
}

/// Real impl via CoreGraphics. Reads HID idle time (any input resets it).
final class CGEventIdleClock: IdleClock {
    func secondsSinceLastInput() -> TimeInterval {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .null)
    }
}
