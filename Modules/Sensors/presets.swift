//
//  presets.swift
//  Sensors
//
//  Fan presets: pure logic only (no AppKit, no Kit) so that
//  Kit/scripts/run-smc-tests.py can compile it on its own.
//

import Foundation

public struct FanPreset: Codable, Equatable {
    public let name: String
    public var percent: Int              // base 0...100 for every fan
    public var overrides: [Int: Int]     // fan id -> 0...100 (optional)
    public var curve: FanCurve? = nil    // when set, the percent follows the temperature

    public var isAutomatic: Bool { self.name == FanPresets.automaticName }

    public func percent(for fanId: Int) -> Int {
        FanPresets.clamp(self.overrides[fanId] ?? self.percent)
    }
}

// Two-point line on the hottest CPU/GPU sensor: minimum up to start, 100 % from max.
public struct FanCurve: Codable, Equatable {
    public var start: Double
    public var max: Double
}

public enum FanGuardAction: Equatable {
    case none, maximum, automatic
}

public enum FanPresets {
    public static let automaticName = "Automático"
    // Hands control back to macOS; its percent is never sent to a fan.
    public static let automatic = FanPreset(name: automaticName, percent: 0, overrides: [:])
    public static let defaults: [FanPreset] = [
        automatic,
        FanPreset(name: "Silencioso", percent: 25, overrides: [:]),
        FanPreset(name: "Medio", percent: 50, overrides: [:]),
        FanPreset(name: "Alto", percent: 75, overrides: [:]),
        FanPreset(name: "Máximo", percent: 100, overrides: [:]),
        FanPreset(name: "Curva", percent: 0, overrides: [:], curve: FanCurve(start: 55, max: 85))
    ]

    public static func clamp(_ percent: Int) -> Int {
        Swift.max(0, Swift.min(100, percent))
    }

    // Single percent->RPM formula, also used by "Synchronize fan's control" in popup.swift.
    public static func rpm(percent: Int, min: Double, max: Double) -> Int {
        ((Int(max - min) * clamp(percent)) / 100) + Int(min)
    }

    public static func target(_ preset: FanPreset, fanId: Int, min: Double, max: Double) -> Int {
        rpm(percent: preset.percent(for: fanId), min: min, max: max)
    }
    
    // Thermal guard: only acts while some fan is under manual control (preset or slider).
    // No valid CPU/GPU reading -> back to macOS; hottest >= limit for `guardHold` seconds in a
    // row (`held`) -> maximum, once, until Sam chooses again (tripped). Short spikes do not
    // count, because Sam prefers silence. It cannot be turned off.
    public static let guardHold: TimeInterval = 10
    
    public static func guardAction(manual: Bool, tripped: Bool, temperatures: [Double], limit: Double, held: TimeInterval) -> FanGuardAction {
        guard manual else { return .none }
        guard let hottest = hottest(temperatures) else { return .automatic }
        return hottest >= limit && held >= guardHold && !tripped ? .maximum : .none
    }
    
    // When the hottest reading reached the limit and has stayed there; nil once it drops or is lost.
    public static func overLimitSince(_ previous: Date?, temperatures: [Double], limit: Double, now: Date) -> Date? {
        guard let hottest = hottest(temperatures), hottest >= limit else { return nil }
        return previous ?? now
    }
    
    // Zero or negative values are failed reads, not temperatures.
    public static func hottest(_ temperatures: [Double]) -> Double? {
        temperatures.filter({ $0 > 0 }).max()
    }
    
    public static func curvePercent(_ curve: FanCurve, temperature: Double) -> Int {
        if temperature >= curve.max { return 100 }
        if temperature <= curve.start || curve.max <= curve.start { return 0 }
        return clamp(Int(((temperature - curve.start) / (curve.max - curve.start) * 100).rounded()))
    }
    
    // Hysteresis: ignore moves under 5 points so the fans do not hunt, but always reach 0 and 100.
    public static func curveStep(last: Int?, new: Int) -> Bool {
        guard let last else { return true }
        guard new != last else { return false }
        return new == 0 || new == 100 || abs(new - last) >= 5
    }
    
    public static func encode(_ presets: [FanPreset]) -> Data? {
        try? JSONEncoder().encode(presets)
    }

    // Missing or unreadable data gives the defaults; "Automático" is always first and unique.
    public static func decode(_ data: Data?) -> [FanPreset] {
        guard let data, let presets = try? JSONDecoder().decode([FanPreset].self, from: data) else {
            return defaults
        }
        return [automatic] + presets.filter { !$0.isAutomatic }
    }

    // Editor operations: each returns the new list, or the same list when the edit is refused.
    public static func add(_ name: String, to presets: [FanPreset]) -> [FanPreset] {
        let base = name.trimmingCharacters(in: .whitespaces).isEmpty ? "Nuevo preset" : name.trimmingCharacters(in: .whitespaces)
        var unique = base
        var index = 2
        while presets.contains(where: { $0.name == unique }) {
            unique = "\(base) \(index)"
            index += 1
        }
        return presets + [FanPreset(name: unique, percent: 50, overrides: [:])]
    }
    
    public static func rename(_ name: String, to newName: String, in presets: [FanPreset]) -> [FanPreset] {
        let newName = newName.trimmingCharacters(in: .whitespaces)
        guard name != automaticName, !newName.isEmpty, newName != automaticName,
              !presets.contains(where: { $0.name == newName }),
              let index = presets.firstIndex(where: { $0.name == name }) else { return presets }
        var result = presets
        result[index] = FanPreset(name: newName, percent: presets[index].percent, overrides: presets[index].overrides, curve: presets[index].curve)
        return result
    }
    
    // Base percent for every fan; per-fan adjustments are dropped so all fans follow it.
    public static func setPercent(_ percent: Int, of name: String, in presets: [FanPreset]) -> [FanPreset] {
        guard name != automaticName, let index = presets.firstIndex(where: { $0.name == name }) else { return presets }
        var result = presets
        result[index].percent = clamp(percent)
        result[index].overrides = [:]
        return result
    }
    
    public static func setPercent(_ percent: Int, fanId: Int, of name: String, in presets: [FanPreset]) -> [FanPreset] {
        guard name != automaticName, let index = presets.firstIndex(where: { $0.name == name }) else { return presets }
        var result = presets
        result[index].overrides[fanId] = clamp(percent)
        return result
    }
    
    public static func setCurve(_ curve: FanCurve, of name: String, in presets: [FanPreset]) -> [FanPreset] {
        guard name != automaticName, let index = presets.firstIndex(where: { $0.name == name }) else { return presets }
        var result = presets
        result[index].curve = curve
        return result
    }
    
    // Thermal guard limit chosen in the curve chart: it can move but never turns the guard off.
    // Default 100 °C: the M4 Pro runs above 90 °C under load and protects itself near 105 °C.
    public static let defaultGuardLimit = 100
    
    public static func guardLimit(_ value: Int) -> Int {
        Swift.max(75, Swift.min(100, value))
    }
    
    // Curve chart: temperatures from 30 to 100 °C across the width, in whole degrees.
    public static let chartRange: ClosedRange<Double> = 30...100
    
    public static func chartFraction(_ temperature: Double) -> Double {
        (temperature - chartRange.lowerBound) / (chartRange.upperBound - chartRange.lowerBound)
    }
    
    public static func chartTemperature(_ fraction: Double) -> Double {
        let value = chartRange.lowerBound + fraction * (chartRange.upperBound - chartRange.lowerBound)
        return Swift.max(chartRange.lowerBound, Swift.min(chartRange.upperBound, value.rounded()))
    }
    
    // Curve sliders: the one being moved stops 1 °C before the other, so the curve never becomes a step.
    public static func moveCurve(_ curve: FanCurve, start: Double) -> FanCurve {
        FanCurve(start: Swift.min(start, curve.max - 1), max: curve.max)
    }
    
    public static func moveCurve(_ curve: FanCurve, max: Double) -> FanCurve {
        FanCurve(start: curve.start, max: Swift.max(max, curve.start + 1))
    }
    
    // The active percent preset, when an edit changed it, so the fans follow the edit.
    // Curves re-target on every reading and Automático sends nothing, so neither needs it.
    public static func reapply(active: String?, old: [FanPreset], new: [FanPreset]) -> FanPreset? {
        guard let active, active != automaticName,
              let preset = new.first(where: { $0.name == active }), preset.curve == nil,
              old.first(where: { $0.name == active }) != preset else { return nil }
        return preset
    }
    
    public static func remove(_ name: String, from presets: [FanPreset]) -> [FanPreset] {
        guard name != automaticName else { return presets }
        return presets.filter { $0.name != name }
    }
}
