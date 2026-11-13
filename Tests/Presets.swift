// Pure-logic tests for Modules/Sensors/presets.swift, run by run-smc-tests.py.
import XCTest

final class PresetsTests: XCTestCase {
    func testPresetsSourceCompiles() {
        XCTAssertNotNil(FanPresets.self)
    }
}
