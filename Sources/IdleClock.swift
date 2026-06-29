import Foundation
import CoreGraphics

/// Returns seconds since the last user input (keyboard/mouse). Injectable for tests.
protocol IdleClock {
    func secondsSinceLastInput() -> TimeInterval
}

/// Real impl via CoreGraphics. Reads HID idle time (any input resets it).
///
/// `kCGAnyInputEventType` (value ~0) is the correct event type for "seconds
/// since last input of any kind" per CGEventSource.h, but it is not bridged
/// as a Swift `CGEventType` case, so we construct it from its raw value.
/// Using `.null` is WRONG — it returns a bogus uptime-scale value, not idle time.
final class CGEventIdleClock: IdleClock {
    private static let anyInputEventType = CGEventType(rawValue: ~UInt32(0))!

    func secondsSinceLastInput() -> TimeInterval {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: Self.anyInputEventType)
    }
}
