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

    func test_ignoresSimilarPrefixedKey() {
        // `displaysleepmode` shares the prefix; the old hasPrefix() parse
        // mis-read it, the anchored regex must not.
        XCTAssertNil(PowerManager.parseDisplaysleep(from: "displaysleepmode 1\n"))
    }

    func test_parsesIndentedLine() {
        // Real pmset output indents keys with leading whitespace; a stray,
        // non-indented `displaysleep` mention must not be picked up instead.
        let output = "note: displaysleep mentioned above\nCurrently in use:\n  displaysleep 10\n"
        XCTAssertEqual(PowerManager.parseDisplaysleep(from: output), 600)
    }
}
