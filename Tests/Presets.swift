// Pure-logic tests for Modules/Sensors/presets.swift, run by run-smc-tests.py.
import XCTest

final class PresetsTests: XCTestCase {
    func testRPMIsPercentOfRange() {
        XCTAssertEqual(FanPresets.rpm(percent: 50, min: 1200, max: 5800), 3500)
        XCTAssertEqual(FanPresets.rpm(percent: 0, min: 1200, max: 5800), 1200)
        XCTAssertEqual(FanPresets.rpm(percent: 100, min: 1200, max: 5800), 5800)
    }

    func testRPMClampsPercent() {
        XCTAssertEqual(FanPresets.rpm(percent: 120, min: 1200, max: 5800), 5800)
        XCTAssertEqual(FanPresets.rpm(percent: -5, min: 1200, max: 5800), 1200)
    }

    func testRPMMatchesStatsSyncFormula() {
        // Same integer arithmetic popup.swift used before T3, so sync keeps its RPM.
        for (min, max) in [(1200.0, 5800.0), (1000.7, 4999.3), (0.0, 6550.0)] {
            for percent in 0...100 {
                let old = ((Int(max - min) * percent) / 100) + Int(min)
                XCTAssertEqual(FanPresets.rpm(percent: percent, min: min, max: max), old)
            }
        }
    }

    func testFanWithoutOverrideUsesBase() {
        let preset = FanPreset(name: "Mixto", percent: 40, overrides: [0: 30, 1: 120])
        XCTAssertEqual(preset.percent(for: 0), 30)
        XCTAssertEqual(preset.percent(for: 1), 100)
        XCTAssertEqual(preset.percent(for: 2), 40)
    }

    func testDefaults() {
        XCTAssertEqual(FanPresets.defaults.map { $0.name },
                       [FanPresets.automaticName, "Silencioso", "Medio", "Alto", "Máximo"])
        XCTAssertEqual(FanPresets.defaults.dropFirst().map { $0.percent }, [25, 50, 75, 100])
        XCTAssertTrue(FanPresets.defaults[0].isAutomatic)
    }

    func testJSONRoundTrip() {
        let presets = FanPresets.defaults + [FanPreset(name: "Render", percent: 70, overrides: [1: 90])]
        XCTAssertEqual(FanPresets.decode(FanPresets.encode(presets)), presets)
    }

    func testDecodeAlwaysKeepsAutomaticFirst() {
        let manual = [FanPreset(name: "Render", percent: 70, overrides: [:])]
        let decoded = FanPresets.decode(FanPresets.encode(manual))
        XCTAssertEqual(decoded.first, FanPresets.automatic)
        XCTAssertEqual(decoded.count, 2)

        let disguised = [FanPreset(name: "Render", percent: 70, overrides: [:]),
                         FanPreset(name: FanPresets.automaticName, percent: 100, overrides: [:])]
        XCTAssertEqual(FanPresets.decode(FanPresets.encode(disguised)),
                       [FanPresets.automatic, disguised[0]])
    }

    func testDecodeMissingOrCorruptGivesDefaults() {
        XCTAssertEqual(FanPresets.decode(nil), FanPresets.defaults)
        XCTAssertEqual(FanPresets.decode(Data("no es json".utf8)), FanPresets.defaults)
    }

    func testAutomaticCannotBeRemoved() {
        let presets = FanPresets.defaults
        XCTAssertEqual(FanPresets.remove(FanPresets.automaticName, from: presets), presets)
        XCTAssertEqual(FanPresets.remove("Medio", from: presets).map { $0.name },
                       [FanPresets.automaticName, "Silencioso", "Alto", "Máximo"])
    }
}
