import Foundation

/// Persistent storage for the interception counter. Abstracted so tests can
/// inject an in-memory fake (UserDefaults itself never throws, but isolating
/// storage keeps the counter unit-testable without touching the suite).
protocol CounterStorage {
    func readCount() -> Int
    func readDate() -> Date?
    func write(count: Int, date: Date)
}

/// UserDefaults-backed implementation. Keys are namespaced under "interception".
final class DefaultsCounterStorage: CounterStorage {
    private let defaults: UserDefaults
    private let countKey = "interception.count"
    private let dateKey = "interception.date"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func readCount() -> Int { defaults.integer(forKey: countKey) }
    func readDate() -> Date? { defaults.object(forKey: dateKey) as? Date }
    func write(count: Int, date: Date) {
        defaults.set(count, forKey: countKey)
        defaults.set(date, forKey: dateKey)
    }
}

/// Counts "sleeps intercepted today" — i.e. times Attention held the screen
/// awake after detecting a face at the sleep edge. Persists across launches
/// (same day) and lazily resets to zero at local midnight, so no timer is
/// needed and a long-running app stays correct across the day boundary.
final class InterceptionCounter {
    private let storage: CounterStorage
    private let now: () -> Date
    private let calendar: Calendar
    private let lock = NSRecursiveLock()

    init(storage: CounterStorage, now: @escaping () -> Date, calendar: Calendar = .current) {
        self.storage = storage
        self.now = now
        self.calendar = calendar
    }

    /// Today's count. Lazily resets to zero if the stored date is not today.
    var todayCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return currentCount()
    }

    /// Record one interception. Lazily resets first if the day rolled over.
    func increment() {
        lock.lock()
        defer { lock.unlock() }
        var count = currentCount()
        count += 1
        storage.write(count: count, date: calendar.startOfDay(for: now()))
    }

    /// Test hook: clear stored count and date.
    func reset() {
        lock.lock()
        defer { lock.unlock() }
        storage.write(count: 0, date: calendar.startOfDay(for: now()))
    }

    /// Read current count, resetting if the stored date isn't today. Caller
    /// holds the lock.
    private func currentCount() -> Int {
        let today = calendar.startOfDay(for: now())
        let storedDay = storage.readDate().map { calendar.startOfDay(for: $0) }
        guard let storedDay, storedDay == today else {
            if storage.readCount() != 0 {
                storage.write(count: 0, date: today)
            }
            return 0
        }
        return storage.readCount()
    }
}
