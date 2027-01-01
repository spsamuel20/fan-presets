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

// One anchor of a curve: fan percent at a temperature of the hottest CPU/GPU sensor.
public struct CurvePoint: Codable, Equatable {
    public var temperature: Double
    public var percent: Double
    
    public init(_ temperature: Double, _ percent: Double) {
        self.temperature = temperature
        self.percent = percent
    }
}

// Smooth curve through 2 to 6 points, sorted by temperature and never going down
// (hotter never means slower fans). Flat before the first point and after the last.
public struct FanCurve: Codable, Equatable {
    public private(set) var points: [CurvePoint]
    
    public init(points: [CurvePoint]) {
        var sorted: [CurvePoint] = []
        for point in points.sorted(by: { $0.temperature < $1.temperature }).prefix(FanPresets.maxCurvePoints) {
            guard sorted.last.map({ point.temperature > $0.temperature }) ?? true else { continue }
            let floor = sorted.last?.percent ?? 0
            sorted.append(CurvePoint(point.temperature, Swift.max(floor, point.percent.clamped(0...100))))
        }
        self.points = sorted
    }
    
    // Two-point line, as presets saved before the multi-point curve: 0 % up to start, 100 % from max.
    public init(start: Double, max: Double) {
        self.init(points: [CurvePoint(Swift.min(start, max - 1), 0), CurvePoint(max, 100)])
    }
    
    private enum CodingKeys: String, CodingKey {
        case points, start, max
    }
    
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let points = try container.decodeIfPresent([CurvePoint].self, forKey: .points) {
            self.init(points: points)
        } else {
            self.init(start: try container.decode(Double.self, forKey: .start), max: try container.decode(Double.self, forKey: .max))
        }
    }
    
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(self.points, forKey: .points)
    }
}

public enum FanGuardAction: Equatable {
    case none, maximum, automatic
    case restore // cooled down after tripping: back to the preset chosen before
}

// The thermal guard as one state machine, stepped on every reading (FanPresets.guardAction has
// the rules). Sensors owns one; the popup only shows `tripped`.
public struct GuardState: Equatable {
    public private(set) var tripped: Bool = false
    public private(set) var overridden: Bool = false // Sam chose a preset while tripped (D8)
    private var overLimitSince: Date? = nil
    private var cooledSince: Date? = nil
    
    public init() {}
    
    public mutating func step(manual: Bool, temperatures: [Double], limit: Double, now: Date) -> FanGuardAction {
        if !manual {
            self.tripped = false
        }
        if self.overridden && !FanPresets.overrideLasts(temperatures: temperatures, limit: limit) {
            self.overridden = false
        }
        self.overLimitSince = FanPresets.overLimitSince(self.overLimitSince, temperatures: temperatures, limit: limit, now: now)
        self.cooledSince = FanPresets.cooledSince(self.cooledSince, temperatures: temperatures, limit: limit, now: now)
        let action = FanPresets.guardAction(
            manual: manual, tripped: self.tripped, overridden: self.overridden, temperatures: temperatures, limit: limit,
            held: self.overLimitSince.map { now.timeIntervalSince($0) } ?? 0,
            cooled: self.cooledSince.map { now.timeIntervalSince($0) } ?? 0
        )
        if action == .maximum {
            self.tripped = true
        } else if action == .restore {
            self.tripped = false
        }
        return action
    }
    
    // Sam chose a preset or moved a fan: while tripped, that overrides the guard (D8).
    public mutating func userChose() {
        if self.tripped {
            self.overridden = true
        }
        self.tripped = false
    }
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
        FanPreset(name: "Curva", percent: 0, overrides: [:], curve: defaultCurve)
    ]
    
    // Quiet like macOS: minimum up to 70 °C, a slow rise, then strong to 100 % at 95 °C.
    public static let defaultCurve = FanCurve(points: [CurvePoint(70, 0), CurvePoint(86, 30), CurvePoint(95, 100)])
    // The curve shipped before; a preset still holding it was never edited.
    private static let oldDefaultCurve = FanCurve(start: 55, max: 85)
    public static let maxCurvePoints = 6
    private static let curvePointGap = 2.0 // °C between neighbouring points

    public static func clamp(_ percent: Int) -> Int {
        percent.clamped(0...100)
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
    
    // Once tripped, it gives the fans back when the hottest stays `guardReleaseMargin` under the
    // limit for `guardReleaseHold` seconds (`cooled`); the margin keeps it from flapping.
    // Choosing a preset while tripped overrides it (`overridden`) until the temperature drops
    // under the limit (see overrideLasts): Sam sometimes prefers silence over cooling.
    public static let guardReleaseMargin = 5.0
    public static let guardReleaseHold: TimeInterval = 30
    
    public static func guardAction(manual: Bool, tripped: Bool, overridden: Bool = false, temperatures: [Double], limit: Double,
                                   held: TimeInterval, cooled: TimeInterval = 0) -> FanGuardAction {
        guard manual else { return .none }
        guard let hottest = hottest(temperatures) else { return .automatic }
        if tripped {
            return cooled >= guardReleaseHold ? .restore : .none
        }
        return hottest >= limit && held >= guardHold && !overridden ? .maximum : .none
    }
    
    // When the hottest reading went `guardReleaseMargin` under the limit and has stayed there.
    public static func cooledSince(_ previous: Date?, temperatures: [Double], limit: Double, now: Date) -> Date? {
        guard let hottest = hottest(temperatures), hottest <= limit - guardReleaseMargin else { return nil }
        return previous ?? now
    }
    
    public static func overrideLasts(temperatures: [Double], limit: Double) -> Bool {
        guard let hottest = hottest(temperatures) else { return false }
        return hottest >= limit
    }
    
    // When the hottest reading reached the limit and has stayed there; nil once it drops or is lost.
    public static func overLimitSince(_ previous: Date?, temperatures: [Double], limit: Double, now: Date) -> Date? {
        guard let hottest = hottest(temperatures), hottest >= limit else { return nil }
        return previous ?? now
    }
    
    // Where the fans are now, as the chart's percent: the fastest fan within its min...max range.
    public static func fanPercent(_ fans: [(rpm: Double, min: Double, max: Double)]) -> Double? {
        fans.filter({ $0.max > $0.min }).map({ (($0.rpm - $0.min) / ($0.max - $0.min) * 100).clamped(0...100) }).max()
    }
    
    // Zero or negative values are failed reads, not temperatures.
    public static func hottest(_ temperatures: [Double]) -> Double? {
        temperatures.filter({ $0 > 0 }).max()
    }
    
    public static func curvePercent(_ curve: FanCurve, temperature: Double) -> Int {
        clamp(Int(curveValue(curve, temperature: temperature).rounded()))
    }
    
    // Monotone cubic (Fritsch-Butland PCHIP): smooth through every point, never overshooting,
    // so the fans never slow down while the temperature rises.
    public static func curveValue(_ curve: FanCurve, temperature: Double) -> Double {
        curveValues(curve, temperatures: [temperature])[0]
    }
    
    // Same curve at many temperatures (the chart draws ~140): the slopes are worked out once.
    public static func curveValues(_ curve: FanCurve, temperatures: [Double]) -> [Double] {
        let p = curve.points
        guard let first = p.first, let last = p.last else { return temperatures.map { _ in 0 } }
        let n = p.count
        guard n > 1 else { return temperatures.map { _ in first.percent } }
        let h = (0..<n - 1).map { p[$0 + 1].temperature - p[$0].temperature }
        let d = (0..<n - 1).map { (p[$0 + 1].percent - p[$0].percent) / h[$0] }
        var m = [Double](repeating: 0, count: n)
        m[0] = d[0]
        m[n - 1] = d[n - 2]
        for i in 1..<n - 1 where d[i - 1] > 0 && d[i] > 0 {
            let w1 = 2 * h[i] + h[i - 1]
            let w2 = h[i] + 2 * h[i - 1]
            m[i] = (w1 + w2) / (w1 / d[i - 1] + w2 / d[i])
        }
        return temperatures.map { t in
            if t <= first.temperature { return first.percent }
            if t >= last.temperature { return last.percent }
            let k = (0..<n - 1).last(where: { p[$0].temperature <= t }) ?? 0
            let s = (t - p[k].temperature) / h[k]
            let s2 = s * s
            let s3 = s2 * s
            let value = (2 * s3 - 3 * s2 + 1) * p[k].percent + (s3 - 2 * s2 + s) * h[k] * m[k]
                + (-2 * s3 + 3 * s2) * p[k + 1].percent + (s3 - s2) * h[k] * m[k + 1]
            return value.clamped(p[k].percent...p[k + 1].percent)
        }
    }
    
    // Chart edits. Lightroom style: a new point lands on the curve, so the shape does not jump.
    public static func addPoint(_ curve: FanCurve, temperature: Double) -> FanCurve {
        guard curve.points.count < maxCurvePoints, chartRange.contains(temperature),
              !curve.points.contains(where: { abs($0.temperature - temperature) < curvePointGap }) else { return curve }
        return FanCurve(points: curve.points + [CurvePoint(temperature, curveValue(curve, temperature: temperature).rounded())])
    }
    
    // A point moves only between its neighbours: 2 °C apart and never below the previous percent.
    public static func movePoint(_ curve: FanCurve, index: Int, temperature: Double, percent: Double) -> FanCurve {
        guard curve.points.indices.contains(index) else { return curve }
        var points = curve.points
        let previous = index > 0 ? points[index - 1] : nil
        let next = index < points.count - 1 ? points[index + 1] : nil
        let low = previous.map { $0.temperature + curvePointGap } ?? chartRange.lowerBound
        let high = next.map { $0.temperature - curvePointGap } ?? chartRange.upperBound
        let floor = previous?.percent ?? 0
        let ceiling = next?.percent ?? 100
        // Neighbour bounds can cross on old, tight curves: min/max never traps like a reversed range.
        points[index] = CurvePoint(Swift.min(high, Swift.max(low, temperature)), Swift.min(ceiling, Swift.max(floor, percent)))
        return FanCurve(points: points)
    }
    
    public static func removePoint(_ curve: FanCurve, index: Int) -> FanCurve {
        guard curve.points.count > 2, curve.points.indices.contains(index) else { return curve }
        var points = curve.points
        points.remove(at: index)
        return FanCurve(points: points)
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
        // A curve still at the old default was never edited: it gets the quieter new one.
        let upgraded = presets.map { preset -> FanPreset in
            guard preset.curve == oldDefaultCurve else { return preset }
            var preset = preset
            preset.curve = defaultCurve
            return preset
        }
        return [automatic] + upgraded.filter { !$0.isAutomatic }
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
        value.clamped(75...100)
    }
    
    // Curve chart: temperatures from 30 to 100 °C across the width, in whole degrees.
    public static let chartRange: ClosedRange<Double> = 30...100
    
    public static func chartFraction(_ temperature: Double) -> Double {
        (temperature - chartRange.lowerBound) / (chartRange.upperBound - chartRange.lowerBound)
    }
    
    public static func chartTemperature(_ fraction: Double) -> Double {
        let value = chartRange.lowerBound + fraction * (chartRange.upperBound - chartRange.lowerBound)
        return value.rounded().clamped(chartRange)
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
    
    // Preset the fans always go back to (launch, wake, end of the guard): the last one Sam chose.
    // Curva when nothing valid is saved; Automático only when he chose it.
    public static func chosen(_ saved: String?, in presets: [FanPreset]) -> FanPreset {
        presets.first { $0.name == saved } ?? presets.first { $0.name == "Curva" } ?? presets.first { $0.curve != nil } ?? automatic
    }
    
    // Drag to reorder: the preset at `from` ends up at `to`. Automático stays first, always.
    public static func move(from: Int, to: Int, in presets: [FanPreset]) -> [FanPreset] {
        guard presets.indices.contains(from), from != 0, !presets[from].isAutomatic, from != to else { return presets }
        var moved = presets
        let preset = moved.remove(at: from)
        moved.insert(preset, at: to.clamped(1...moved.count))
        return moved
    }
}

public extension Comparable {
    func clamped(_ range: ClosedRange<Self>) -> Self {
        Swift.min(Swift.max(self, range.lowerBound), range.upperBound)
    }
}
