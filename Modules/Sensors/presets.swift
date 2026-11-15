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

    public var isAutomatic: Bool { self.name == FanPresets.automaticName }

    public func percent(for fanId: Int) -> Int {
        FanPresets.clamp(self.overrides[fanId] ?? self.percent)
    }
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
        FanPreset(name: "Máximo", percent: 100, overrides: [:])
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
    // No valid CPU/GPU reading -> back to macOS; hottest >= limit -> maximum, once, until Sam
    // chooses again (tripped). It cannot be turned off.
    public static func guardAction(manual: Bool, tripped: Bool, temperatures: [Double], limit: Double) -> FanGuardAction {
        guard manual else { return .none }
        guard let hottest = temperatures.filter({ $0 > 0 }).max() else { return .automatic }
        return hottest >= limit && !tripped ? .maximum : .none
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

    public static func remove(_ name: String, from presets: [FanPreset]) -> [FanPreset] {
        guard name != automaticName else { return presets }
        return presets.filter { $0.name != name }
    }
}
