import XCTest
@testable import Attention

final class SleepControllerTests: XCTestCase {

    final class MockAsserter: Asserter {
        var createCount = 0
        var releaseCount = 0
        var createError: Error?
        func create() throws -> AssertionHandle {
            createCount += 1
            if let createError { throw createError }
            return AssertionHandle(id: IOReturn(createCount))
        }
        func release(_ handle: AssertionHandle) { releaseCount += 1 }
    }

    func test_setHeldTrue_createsAssertionOnce() throws {
        let asserter = MockAsserter()
        let controller = SleepController(asserter: asserter)

        controller.setHeld(true)
        controller.setHeld(true)

        XCTAssertEqual(asserter.createCount, 1)
        XCTAssertEqual(asserter.releaseCount, 0)
        XCTAssertTrue(controller.isHeld)
    }

    func test_setHeldFalse_releasesAssertionOnce() throws {
        let asserter = MockAsserter()
        let controller = SleepController(asserter: asserter)

        controller.setHeld(true)
        controller.setHeld(false)
        controller.setHeld(false)

        XCTAssertEqual(asserter.createCount, 1)
        XCTAssertEqual(asserter.releaseCount, 1)
        XCTAssertFalse(controller.isHeld)
    }

    func test_reHeld_afterRelease_createsAgain() throws {
        let asserter = MockAsserter()
        let controller = SleepController(asserter: asserter)

        controller.setHeld(true)
        controller.setHeld(false)
        controller.setHeld(true)

        XCTAssertEqual(asserter.createCount, 2)
        XCTAssertEqual(asserter.releaseCount, 1)
    }

    func test_createFailure_doesNotHoldAndDoesNotCrash() {
        let asserter = MockAsserter()
        asserter.createError = NSError(domain: "t", code: 1)
        let controller = SleepController(asserter: asserter)

        controller.setHeld(true)  // should log and swallow

        XCTAssertFalse(controller.isHeld)
    }
}
