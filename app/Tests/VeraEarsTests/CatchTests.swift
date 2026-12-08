import CVeraCatch
import Foundation
import XCTest

/// The microphone's last guard: an Objective-C exception from AVFoundation comes back as text instead of aborting.
final class CatchTests: XCTestCase {
    func testCatchesAnObjectiveCException() {
        let text = vera_catch { NSException(name: .invalidArgumentException, reason: "format mismatch").raise() }
        XCTAssertEqual(text, "NSInvalidArgumentException: format mismatch")
    }

    func testNilWhenTheBlockFinishes() {
        var ran = false
        XCTAssertNil(vera_catch { ran = true })
        XCTAssertTrue(ran)
    }
}
