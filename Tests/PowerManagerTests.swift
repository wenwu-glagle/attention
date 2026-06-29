import XCTest
@testable import Attention

final class PowerManagerTests: XCTestCase {

    func test_parsesDisplaysleepLine() {
        // `pmset -g` output contains a line like "displaysleep 5".
        let output = """
        Active Profiles:
        Battery Power       -1
        AC Power        -1*
        Currently in use:
        standbydelay         10800
        displaysleep         5
        sleep                1
        """
        XCTAssertEqual(PowerManager.parseDisplaysleep(from: output), 300)
    }

    func test_parsesDisplaysleepZero() {
        let output = "displaysleep\t0\n"
        XCTAssertEqual(PowerManager.parseDisplaysleep(from: output), 0)
    }

    func test_returnsNilWhenAbsent() {
        let output = "sleep 1\n"
        XCTAssertNil(PowerManager.parseDisplaysleep(from: output))
    }

    func test_returnsNilForGarbage() {
        XCTAssertNil(PowerManager.parseDisplaysleep(from: "displaysleep abc"))
    }
}
