import XCTest
@testable import Attention

final class InterceptionCounterTests: XCTestCase {

    /// In-memory storage capturing writes so tests can assert persistence calls.
    final class FakeStorage: CounterStorage {
        var count = 0
        var date: Date?
        var writes: [(count: Int, date: Date)] = []

        func readCount() -> Int { count }
        func readDate() -> Date? { date }
        func write(count: Int, date: Date) {
            self.count = count
            self.date = date
            writes.append((count, date))
        }
    }

    private func makeDay(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 10) -> Date {
        var comps = DateComponents()
        comps.year = year; comps.month = month; comps.day = day; comps.hour = hour
        return Calendar(identifier: .gregorian).date(from: comps)!
    }

    func test_firstRead_isZero() {
        let storage = FakeStorage()
        let counter = InterceptionCounter(storage: storage, now: { self.makeDay(2026, 6, 30) })

        XCTAssertEqual(counter.todayCount, 0)
    }

    func test_increment_accumulatesSameDay() {
        let day = makeDay(2026, 6, 30)
        let storage = FakeStorage()
        let counter = InterceptionCounter(storage: storage, now: { day })

        counter.increment()
        counter.increment()
        counter.increment()

        XCTAssertEqual(counter.todayCount, 3)
        XCTAssertEqual(storage.count, 3)
        XCTAssertEqual(storage.writes.count, 3)
    }

    func test_increment_persistsDateForNextRead() {
        let day = makeDay(2026, 6, 30)
        let storage = FakeStorage()
        let counter = InterceptionCounter(storage: storage, now: { day })

        counter.increment()

        // New counter reading the same storage (simulates app restart same day).
        let restarted = InterceptionCounter(storage: storage, now: { day })
        XCTAssertEqual(restarted.todayCount, 1)
    }

    func test_crossingMidnight_resetsToZero() {
        let storage = FakeStorage()
        let day1 = makeDay(2026, 6, 30)
        let counter = InterceptionCounter(storage: storage, now: { day1 })
        counter.increment()
        counter.increment()
        XCTAssertEqual(counter.todayCount, 2)

        // Next day: reading should be reset.
        let day2 = makeDay(2026, 7, 1)
        let nextDay = InterceptionCounter(storage: storage, now: { day2 })
        XCTAssertEqual(nextDay.todayCount, 0)
    }

    func test_increment_afterMidnight_startsFreshFromOne() {
        let storage = FakeStorage()
        let day1 = makeDay(2026, 6, 30)
        let counter1 = InterceptionCounter(storage: storage, now: { day1 })
        counter1.increment()
        counter1.increment()

        let day2 = makeDay(2026, 7, 1)
        let counter2 = InterceptionCounter(storage: storage, now: { day2 })
        counter2.increment()

        XCTAssertEqual(counter2.todayCount, 1)
        XCTAssertEqual(storage.count, 1)
    }

    func test_increment_thenRead_nextDayOnSameInstance_resetsLazily() {
        var now = makeDay(2026, 6, 30, 23)
        let storage = FakeStorage()
        let counter = InterceptionCounter(storage: storage, now: { now })

        counter.increment()
        XCTAssertEqual(counter.todayCount, 1)

        now = makeDay(2026, 7, 1, 1)   // cross midnight on the same running instance
        XCTAssertEqual(counter.todayCount, 0)
    }
}
