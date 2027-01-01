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

    func testTargetUsesPresetPercentPerFan() {
        let medio = FanPreset(name: "Medio", percent: 50, overrides: [:])
        XCTAssertEqual(FanPresets.target(medio, fanId: 0, min: 1200, max: 5800), 3500)
        let mixto = FanPreset(name: "Mixto", percent: 50, overrides: [0: 30, 1: 70])
        XCTAssertEqual(FanPresets.target(mixto, fanId: 0, min: 1000, max: 6000), 2500)
        XCTAssertEqual(FanPresets.target(mixto, fanId: 1, min: 1000, max: 6000), 4500)
        XCTAssertEqual(FanPresets.target(mixto, fanId: 2, min: 1000, max: 6000), 3500)
    }
    
    func testTargetStaysInsideReportedRange() {
        let maximo = FanPreset(name: "Máximo", percent: 100, overrides: [:])
        // A bad reading with max below min still lands between both values.
        XCTAssertEqual(FanPresets.target(maximo, fanId: 0, min: 5000, max: 1000), 1000)
        let quiet = FanPreset(name: "Q", percent: 0, overrides: [:])
        XCTAssertEqual(FanPresets.target(quiet, fanId: 0, min: 5000, max: 1000), 5000)
    }
    
    func testFanWithoutOverrideUsesBase() {
        let preset = FanPreset(name: "Mixto", percent: 40, overrides: [0: 30, 1: 120])
        XCTAssertEqual(preset.percent(for: 0), 30)
        XCTAssertEqual(preset.percent(for: 1), 100)
        XCTAssertEqual(preset.percent(for: 2), 40)
    }

    func testDefaults() {
        XCTAssertEqual(FanPresets.defaults.map { $0.name },
                       [FanPresets.automaticName, "Silencioso", "Medio", "Alto", "Máximo", "Curva"])
        XCTAssertEqual(FanPresets.defaults.dropFirst().dropLast().map { $0.percent }, [25, 50, 75, 100])
        XCTAssertEqual(FanPresets.defaults.last?.curve, FanPresets.defaultCurve)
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
                       [FanPresets.automaticName, "Silencioso", "Alto", "Máximo", "Curva"])
    }
    
    func testGuardBelowLimitDoesNothing() {
        XCTAssertEqual(FanPresets.guardAction(manual: true, tripped: false, temperatures: [60, 89], limit: 90, held: FanPresets.guardHold), .none)
    }
    
    func testGuardAtLimitGoesToMaximum() {
        XCTAssertEqual(FanPresets.guardAction(manual: true, tripped: false, temperatures: [60, 90], limit: 90, held: FanPresets.guardHold), .maximum)
    }
    
    func testGuardWithoutReadingGoesToAutomatic() {
        XCTAssertEqual(FanPresets.guardAction(manual: true, tripped: false, temperatures: [], limit: 90, held: FanPresets.guardHold), .automatic)
        // Zero or negative values are failed reads, not temperatures.
        XCTAssertEqual(FanPresets.guardAction(manual: true, tripped: false, temperatures: [0, -1], limit: 90, held: FanPresets.guardHold), .automatic)
    }
    
    func testGuardIgnoresAutomatic() {
        XCTAssertEqual(FanPresets.guardAction(manual: false, tripped: false, temperatures: [99], limit: 90, held: FanPresets.guardHold), .none)
        XCTAssertEqual(FanPresets.guardAction(manual: false, tripped: false, temperatures: [], limit: 90, held: FanPresets.guardHold), .none)
    }
    
    func testGuardStaysAtMaximumOnceTripped() {
        XCTAssertEqual(FanPresets.guardAction(manual: true, tripped: true, temperatures: [95], limit: 90, held: FanPresets.guardHold), .none)
        XCTAssertEqual(FanPresets.guardAction(manual: true, tripped: true, temperatures: [50], limit: 90, held: FanPresets.guardHold), .none)
        XCTAssertEqual(FanPresets.guardAction(manual: true, tripped: true, temperatures: [], limit: 90, held: FanPresets.guardHold), .automatic)
    }
    
    func testAddGivesUniqueNames() {
        var presets = FanPresets.add("Render", to: FanPresets.defaults)
        presets = FanPresets.add("Render", to: presets)
        presets = FanPresets.add("  ", to: presets)
        XCTAssertEqual(presets.suffix(3).map { $0.name }, ["Render", "Render 2", "Nuevo preset"])
        XCTAssertEqual(presets.last?.percent, 50)
        XCTAssertEqual(FanPresets.add(FanPresets.automaticName, to: FanPresets.defaults).last?.name, "\(FanPresets.automaticName) 2")
    }
    
    func testRenameProtectsAutomaticAndDuplicates() {
        let presets = FanPresets.defaults
        XCTAssertEqual(FanPresets.rename("Medio", to: " Render ", in: presets)[2].name, "Render")
        XCTAssertEqual(FanPresets.rename("Medio", to: "Render", in: presets)[2].percent, 50)
        XCTAssertEqual(FanPresets.rename(FanPresets.automaticName, to: "X", in: presets), presets)
        XCTAssertEqual(FanPresets.rename("Medio", to: FanPresets.automaticName, in: presets), presets)
        XCTAssertEqual(FanPresets.rename("Medio", to: "Alto", in: presets), presets)
        XCTAssertEqual(FanPresets.rename("Medio", to: "", in: presets), presets)
    }
    
    func testEditedPercentsAreClamped() {
        var presets = [FanPresets.automatic, FanPreset(name: "R", percent: 40, overrides: [0: 30])]
        presets = FanPresets.setPercent(150, of: "R", in: presets)
        XCTAssertEqual(presets[1], FanPreset(name: "R", percent: 100, overrides: [:]))
        presets = FanPresets.setPercent(-5, fanId: 1, of: "R", in: presets)
        XCTAssertEqual(presets[1].overrides, [1: 0])
        XCTAssertEqual(FanPresets.setPercent(70, of: FanPresets.automaticName, in: presets), presets)
    }
    
    func testCurveIsLinearBetweenStartAndMax() {
        let curve = FanCurve(start: 55, max: 85)
        XCTAssertEqual(FanPresets.curvePercent(curve, temperature: 40), 0)
        XCTAssertEqual(FanPresets.curvePercent(curve, temperature: 55), 0)
        XCTAssertEqual(FanPresets.curvePercent(curve, temperature: 70), 50)
        XCTAssertEqual(FanPresets.curvePercent(curve, temperature: 79), 80)
        XCTAssertEqual(FanPresets.curvePercent(curve, temperature: 85), 100)
        XCTAssertEqual(FanPresets.curvePercent(curve, temperature: 99), 100)
    }
    
    func testCurveWithStartAboveMaxIsAStep() {
        let curve = FanCurve(start: 80, max: 60)
        XCTAssertEqual(FanPresets.curvePercent(curve, temperature: 59), 0)
        XCTAssertEqual(FanPresets.curvePercent(curve, temperature: 60), 100)
    }
    
    func testCurveHysteresis() {
        XCTAssertTrue(FanPresets.curveStep(last: nil, new: 30))
        XCTAssertFalse(FanPresets.curveStep(last: 30, new: 33))
        XCTAssertTrue(FanPresets.curveStep(last: 30, new: 35))
        XCTAssertTrue(FanPresets.curveStep(last: 30, new: 25))
        XCTAssertTrue(FanPresets.curveStep(last: 3, new: 0))
        XCTAssertTrue(FanPresets.curveStep(last: 98, new: 100))
        XCTAssertFalse(FanPresets.curveStep(last: 100, new: 100))
    }
    
    func testOldPresetJSONWithoutCurveStillDecodes() {
        let json = Data(#"[{"name":"Render","percent":70,"overrides":{}}]"#.utf8)
        XCTAssertEqual(FanPresets.decode(json), [FanPresets.automatic, FanPreset(name: "Render", percent: 70, overrides: [:])])
    }
    
    func testRenameAndEditKeepTheCurve() {
        let renamed = FanPresets.rename("Curva", to: "Juegos", in: FanPresets.defaults)
        XCTAssertEqual(renamed.last?.curve, FanPresets.defaultCurve)
        let edited = FanPresets.setCurve(FanCurve(start: 50, max: 80), of: "Juegos", in: renamed)
        XCTAssertEqual(edited.last?.curve, FanCurve(start: 50, max: 80))
        XCTAssertEqual(FanPresets.setCurve(FanCurve(start: 1, max: 2), of: FanPresets.automaticName, in: edited), edited)
    }
    
    func testEditingTheActivePresetReappliesIt() {
        let edited = FanPresets.setPercent(60, of: "Medio", in: FanPresets.defaults)
        XCTAssertEqual(FanPresets.reapply(active: "Medio", old: FanPresets.defaults, new: edited)?.percent, 60)
    }
    
    func testReapplyIgnoresOtherPresetsAutomaticCurvesAndNoChange() {
        let edited = FanPresets.setPercent(60, of: "Alto", in: FanPresets.defaults)
        XCTAssertNil(FanPresets.reapply(active: "Medio", old: FanPresets.defaults, new: edited))
        XCTAssertNil(FanPresets.reapply(active: nil, old: FanPresets.defaults, new: edited))
        XCTAssertNil(FanPresets.reapply(active: FanPresets.automaticName, old: FanPresets.defaults, new: edited))
        XCTAssertNil(FanPresets.reapply(active: "Medio", old: FanPresets.defaults, new: FanPresets.defaults))
        let curve = FanPresets.setCurve(FanCurve(start: 50, max: 80), of: "Curva", in: FanPresets.defaults)
        XCTAssertNil(FanPresets.reapply(active: "Curva", old: FanPresets.defaults, new: curve))
    }
    
    func testOldCurveJSONBecomesTwoPoints() {
        let json = Data(#"[{"name":"Curva","percent":0,"overrides":{},"curve":{"start":38,"max":96}}]"#.utf8)
        XCTAssertEqual(FanPresets.decode(json).last?.curve?.points, [CurvePoint(38, 0), CurvePoint(96, 100)])
    }
    
    func testUneditedOldDefaultCurveBecomesTheNewDefault() {
        let json = Data(#"[{"name":"Curva","percent":0,"overrides":{},"curve":{"start":55,"max":85}}]"#.utf8)
        XCTAssertEqual(FanPresets.decode(json).last?.curve, FanPresets.defaultCurve)
    }
    
    func testCurveRoundTripsAsPoints() {
        let presets = FanPresets.defaults
        XCTAssertEqual(FanPresets.decode(FanPresets.encode(presets)), presets)
    }
    
    func testDefaultCurveIsQuietAndProgressive() {
        let curve = FanPresets.defaultCurve
        XCTAssertEqual(FanPresets.curvePercent(curve, temperature: 60), 0)
        XCTAssertEqual(FanPresets.curvePercent(curve, temperature: 70), 0)
        XCTAssertEqual(FanPresets.curvePercent(curve, temperature: 95), 100)
        XCTAssertEqual(FanPresets.curvePercent(curve, temperature: 100), 100)
        // Slow at first, stronger at the end: below the straight line from 70 to 95.
        XCTAssertLessThan(FanPresets.curvePercent(curve, temperature: 82.5), 50)
    }
    
    func testSmoothCurveNeverGoesDownAsTemperatureRises() {
        let curves = [
            FanPresets.defaultCurve,
            FanCurve(points: [CurvePoint(40, 0), CurvePoint(50, 60), CurvePoint(55, 62), CurvePoint(90, 100)]),
            FanCurve(points: [CurvePoint(30, 10), CurvePoint(60, 10), CurvePoint(61, 90), CurvePoint(100, 100)])
        ]
        for curve in curves {
            var last = -1.0
            for tenth in 300...1000 {
                let value = FanPresets.curveValue(curve, temperature: Double(tenth) / 10)
                XCTAssertGreaterThanOrEqual(value, last - 1e-9)
                XCTAssertTrue((0...100).contains(value))
                last = value
            }
        }
    }
    
    func testCurveValuesMatchesOnePointAtATime() {
        let curve = FanCurve(points: [CurvePoint(40, 0), CurvePoint(55, 30), CurvePoint(70, 35), CurvePoint(92, 100)])
        let temperatures = stride(from: 30.0, through: 100, by: 0.5).map { $0 }
        let batch = FanPresets.curveValues(curve, temperatures: temperatures)
        for (t, value) in zip(temperatures, batch) {
            XCTAssertEqual(value, FanPresets.curveValue(curve, temperature: t), accuracy: 1e-12)
        }
    }
    
    func testCurvePassesThroughItsPoints() {
        let curve = FanCurve(points: [CurvePoint(50, 0), CurvePoint(70, 40), CurvePoint(90, 100)])
        XCTAssertEqual(FanPresets.curveValue(curve, temperature: 70), 40, accuracy: 1e-9)
        XCTAssertEqual(FanPresets.curveValue(curve, temperature: 40), 0)
        XCTAssertEqual(FanPresets.curveValue(curve, temperature: 99), 100)
    }
    
    func testPointsAreSortedAndNeverGoDown() {
        let curve = FanCurve(points: [CurvePoint(90, 50), CurvePoint(50, 80), CurvePoint(70, 20)])
        XCTAssertEqual(curve.points.map { $0.temperature }, [50, 70, 90])
        XCTAssertEqual(curve.points.map { $0.percent }, [80, 80, 80])
    }
    
    func testAddPointOnTheCurveUpToSix() {
        var curve = FanCurve(start: 40, max: 100)
        curve = FanPresets.addPoint(curve, temperature: 70)
        XCTAssertEqual(curve.points.count, 3)
        XCTAssertEqual(curve.points[1], CurvePoint(70, 50))
        // Too close to an existing point: ignored.
        XCTAssertEqual(FanPresets.addPoint(curve, temperature: 71), curve)
        for t in [50.0, 60, 80, 90] { curve = FanPresets.addPoint(curve, temperature: t) }
        XCTAssertEqual(curve.points.count, FanPresets.maxCurvePoints)
    }
    
    func testMovePointStaysBetweenItsNeighbours() {
        let curve = FanCurve(points: [CurvePoint(50, 0), CurvePoint(70, 40), CurvePoint(90, 100)])
        let moved = FanPresets.movePoint(curve, index: 1, temperature: 95, percent: 120)
        XCTAssertEqual(moved.points[1], CurvePoint(88, 100))
        let low = FanPresets.movePoint(curve, index: 1, temperature: 10, percent: -5)
        XCTAssertEqual(low.points[1], CurvePoint(52, 0))
        XCTAssertEqual(FanPresets.movePoint(curve, index: 0, temperature: 10, percent: 0).points[0], CurvePoint(30, 0))
    }
    
    func testMoveReordersPresetsKeepingAutomaticFirst() {
        let names = { (presets: [FanPreset]) in presets.map { $0.name } }
        // "Curva" (index 5) to the top of the movable list: right after Automático.
        XCTAssertEqual(names(FanPresets.move(from: 5, to: 1, in: FanPresets.defaults)),
                       [FanPresets.automaticName, "Curva", "Silencioso", "Medio", "Alto", "Máximo"])
        // "Silencioso" (index 1) down to the end.
        XCTAssertEqual(names(FanPresets.move(from: 1, to: 5, in: FanPresets.defaults)),
                       [FanPresets.automaticName, "Medio", "Alto", "Máximo", "Curva", "Silencioso"])
        // Automático never moves and nothing goes above it; bad indexes change nothing.
        XCTAssertEqual(FanPresets.move(from: 0, to: 3, in: FanPresets.defaults), FanPresets.defaults)
        XCTAssertEqual(names(FanPresets.move(from: 3, to: 0, in: FanPresets.defaults)).first, FanPresets.automaticName)
        XCTAssertEqual(FanPresets.move(from: 9, to: 1, in: FanPresets.defaults), FanPresets.defaults)
        XCTAssertEqual(FanPresets.move(from: 2, to: 2, in: FanPresets.defaults), FanPresets.defaults)
    }
    
    func testGoesBackToTheChosenPresetAndCurvaByDefault() {
        XCTAssertEqual(FanPresets.chosen("Medio", in: FanPresets.defaults).name, "Medio")
        XCTAssertTrue(FanPresets.chosen(FanPresets.automaticName, in: FanPresets.defaults).isAutomatic)
        // Nothing saved, or a preset deleted since.
        XCTAssertEqual(FanPresets.chosen(nil, in: FanPresets.defaults).name, "Curva")
        XCTAssertEqual(FanPresets.chosen("Render", in: FanPresets.defaults).name, "Curva")
        // Curva renamed: any preset with a curve; none left: macOS.
        let renamed = FanPresets.rename("Curva", to: "Mía", in: FanPresets.defaults)
        XCTAssertEqual(FanPresets.chosen(nil, in: renamed).name, "Mía")
        XCTAssertTrue(FanPresets.chosen(nil, in: [FanPresets.automatic]).isAutomatic)
    }
    
    func testFanPercentIsTheFastestFanInItsRange() {
        XCTAssertEqual(FanPresets.fanPercent([(rpm: 1000, min: 1000, max: 5000), (rpm: 3000, min: 1000, max: 5000)]), 50)
        // Stopped fans (0 rpm, under min) read as 0 %, never negative; over max reads 100 %.
        XCTAssertEqual(FanPresets.fanPercent([(rpm: 0, min: 1000, max: 5000)]), 0)
        XCTAssertEqual(FanPresets.fanPercent([(rpm: 6000, min: 1000, max: 5000)]), 100)
        // No fan, or a fan without a usable range, gives no reading.
        XCTAssertNil(FanPresets.fanPercent([]))
        XCTAssertNil(FanPresets.fanPercent([(rpm: 2000, min: 0, max: 0)]))
    }
    
    func testRemovePointKeepsAtLeastTwo() {
        let curve = FanCurve(points: [CurvePoint(50, 0), CurvePoint(70, 40), CurvePoint(90, 100)])
        let two = FanPresets.removePoint(curve, index: 1)
        XCTAssertEqual(two.points, [CurvePoint(50, 0), CurvePoint(90, 100)])
        XCTAssertEqual(FanPresets.removePoint(two, index: 0), two)
    }
    
    func testGuardLimitStaysBetween75And100() {
        XCTAssertEqual(FanPresets.defaultGuardLimit, 100)
        XCTAssertEqual(FanPresets.guardLimit(90), 90)
        XCTAssertEqual(FanPresets.guardLimit(100), 100)
        XCTAssertEqual(FanPresets.guardLimit(60), 75)
        XCTAssertEqual(FanPresets.guardLimit(120), 100)
    }
    
    func testGuardIgnoresShortSpikes() {
        XCTAssertEqual(FanPresets.guardHold, 10)
        XCTAssertEqual(FanPresets.guardAction(manual: true, tripped: false, temperatures: [100], limit: 100, held: 0), .none)
        XCTAssertEqual(FanPresets.guardAction(manual: true, tripped: false, temperatures: [100], limit: 100, held: 9.9), .none)
        XCTAssertEqual(FanPresets.guardAction(manual: true, tripped: false, temperatures: [100], limit: 100, held: 10), .maximum)
    }
    
    func testGuardGoesBackToThePresetAfter30sFiveDegreesBelow() {
        XCTAssertEqual(FanPresets.guardReleaseMargin, 5)
        XCTAssertEqual(FanPresets.guardReleaseHold, 30)
        // Tripped and cooled 5 °C under the limit: back only after 30 s in a row.
        XCTAssertEqual(FanPresets.guardAction(manual: true, tripped: true, temperatures: [90], limit: 95, held: 0, cooled: 29), .none)
        XCTAssertEqual(FanPresets.guardAction(manual: true, tripped: true, temperatures: [90], limit: 95, held: 0, cooled: 30), .restore)
        // Not tripped: nothing to restore.
        XCTAssertEqual(FanPresets.guardAction(manual: true, tripped: false, temperatures: [70], limit: 95, held: 0, cooled: 60), .none)
    }
    
    func testCoolingTimerNeedsFiveDegreesUnderTheLimit() {
        let t0 = Date(timeIntervalSince1970: 1000)
        let t9 = t0.addingTimeInterval(9)
        XCTAssertEqual(FanPresets.cooledSince(nil, temperatures: [90], limit: 95, now: t0), t0)
        XCTAssertEqual(FanPresets.cooledSince(t0, temperatures: [80], limit: 95, now: t9), t0)
        // 91 °C is under the limit but inside the margin: the wait starts over.
        XCTAssertNil(FanPresets.cooledSince(t0, temperatures: [91], limit: 95, now: t9))
        XCTAssertNil(FanPresets.cooledSince(t0, temperatures: [], limit: 95, now: t9))
    }
    
    func testChoosingAPresetDuringProtectionOverridesItWhileHot() {
        // Overridden: even 60 s over the limit does not force the maximum again.
        XCTAssertEqual(FanPresets.guardAction(manual: true, tripped: false, overridden: true, temperatures: [97], limit: 95, held: 60), .none)
        // The override never hides a lost reading.
        XCTAssertEqual(FanPresets.guardAction(manual: true, tripped: false, overridden: true, temperatures: [], limit: 95, held: 0), .automatic)
        // It lasts while hot and ends once the temperature drops under the limit.
        XCTAssertTrue(FanPresets.overrideLasts(temperatures: [95], limit: 95))
        XCTAssertFalse(FanPresets.overrideLasts(temperatures: [94], limit: 95))
        XCTAssertFalse(FanPresets.overrideLasts(temperatures: [], limit: 95))
    }
    
    // GuardState: the whole guard, step by step, as Sensors runs it on every reading.
    private func run(_ state: inout GuardState, _ readings: [(second: Double, hottest: Double?)], manual: Bool = true, limit: Double = 95) -> [FanGuardAction] {
        let t0 = Date(timeIntervalSince1970: 1000)
        return readings.map { state.step(manual: manual, temperatures: $0.hottest.map { [$0] } ?? [], limit: limit, now: t0.addingTimeInterval($0.second)) }
    }
    
    func testGuardStateTripsAfter10sAndIgnoresAShortSpike() {
        var state = GuardState()
        XCTAssertEqual(run(&state, [(0, 96), (5, 97), (6, 90), (7, 96), (12, 96)]), [.none, .none, .none, .none, .none])
        XCTAssertFalse(state.tripped)
        XCTAssertEqual(run(&state, [(17, 96)]), [.maximum])
        XCTAssertTrue(state.tripped)
        // Once tripped it does not send the maximum again.
        XCTAssertEqual(run(&state, [(30, 99)]), [.none])
    }
    
    func testGuardStateRestoresAfter30sFiveDegreesBelow() {
        var state = GuardState()
        _ = run(&state, [(0, 96), (10, 96)])
        XCTAssertTrue(state.tripped)
        // 92 °C is under the limit but inside the margin: no countdown yet.
        XCTAssertEqual(run(&state, [(20, 92), (60, 92)]), [.none, .none])
        XCTAssertEqual(run(&state, [(70, 90), (99, 89), (100, 88)]), [.none, .none, .restore])
        XCTAssertFalse(state.tripped)
    }
    
    func testGuardStateUserChoiceOverridesUntilBelowTheLimit() {
        var state = GuardState()
        _ = run(&state, [(0, 96), (10, 96)])
        state.userChose()
        XCTAssertFalse(state.tripped)
        XCTAssertTrue(state.overridden)
        // Still hot for a minute: the user's preset wins.
        XCTAssertEqual(run(&state, [(20, 97), (50, 97), (80, 97)]), [.none, .none, .none])
        // Under the limit the override ends; hot again for 10 s trips once more.
        XCTAssertEqual(run(&state, [(90, 94)]), [.none])
        XCTAssertFalse(state.overridden)
        XCTAssertEqual(run(&state, [(100, 96), (110, 96)]), [.none, .maximum])
    }
    
    func testGuardStateChoosingWithoutTripDoesNotOverride() {
        var state = GuardState()
        state.userChose()
        XCTAssertFalse(state.overridden)
    }
    
    func testGuardStateLostReadingGoesAutomaticEvenOverridden() {
        var state = GuardState()
        _ = run(&state, [(0, 96), (10, 96)])
        state.userChose()
        XCTAssertEqual(run(&state, [(20, nil)]), [.automatic])
    }
    
    func testGuardStateAutomaticFansResetEverything() {
        var state = GuardState()
        _ = run(&state, [(0, 96), (10, 96)])
        XCTAssertEqual(run(&state, [(20, 99)], manual: false), [.none])
        XCTAssertFalse(state.tripped)
        // It stayed hot the whole time: back under manual control it trips right away.
        XCTAssertEqual(run(&state, [(25, 96), (30, 96)]), [.maximum, .none])
    }
    
    func testGuardTimerStartsAtTheLimitAndResetsBelowIt() {
        let t0 = Date(timeIntervalSince1970: 1000)
        let t5 = t0.addingTimeInterval(5)
        // Starts on the first reading at or over the limit, and keeps that start while it stays there.
        XCTAssertEqual(FanPresets.overLimitSince(nil, temperatures: [70, 100], limit: 100, now: t0), t0)
        XCTAssertEqual(FanPresets.overLimitSince(t0, temperatures: [101], limit: 100, now: t5), t0)
        // A reading under the limit, or no reading, starts over.
        XCTAssertNil(FanPresets.overLimitSince(t0, temperatures: [99], limit: 100, now: t5))
        XCTAssertNil(FanPresets.overLimitSince(t0, temperatures: [0, -1], limit: 100, now: t5))
        // A spike that drops before 10 s never adds up to the hold time.
        var since: Date? = nil
        var held: TimeInterval = 0
        for (second, temperature) in [(0, 100.0), (4, 101.0), (5, 96.0), (6, 100.0), (12, 100.0)] {
            let now = t0.addingTimeInterval(TimeInterval(second))
            since = FanPresets.overLimitSince(since, temperatures: [temperature], limit: 100, now: now)
            held = since.map { now.timeIntervalSince($0) } ?? 0
        }
        XCTAssertEqual(held, 6)
        XCTAssertEqual(FanPresets.guardAction(manual: true, tripped: false, temperatures: [100], limit: 100, held: held), .none)
    }
    
    func testChartMapsTemperatureBothWays() {
        XCTAssertEqual(FanPresets.chartFraction(30), 0)
        XCTAssertEqual(FanPresets.chartFraction(100), 1)
        XCTAssertEqual(FanPresets.chartFraction(65), 0.5)
        XCTAssertEqual(FanPresets.chartTemperature(0.5), 65)
        XCTAssertEqual(FanPresets.chartTemperature(0.503), 65)
        XCTAssertEqual(FanPresets.chartTemperature(-0.2), 30)
        XCTAssertEqual(FanPresets.chartTemperature(1.4), 100)
    }
    
    func testHottestIgnoresFailedReads() {
        XCTAssertEqual(FanPresets.hottest([0, 61, -1, 58]), 61)
        XCTAssertNil(FanPresets.hottest([0, -3]))
    }
}
