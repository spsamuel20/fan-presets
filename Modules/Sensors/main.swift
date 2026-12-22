//
//  main.swift
//  Sensors
//
//  Created by Serhiy Mytrovtsiy on 17/06/2020.
//  Using Swift 5.0.
//  Running on macOS 10.15.
//
//  Copyright © 2020 Serhiy Mytrovtsiy. All rights reserved.
//

import Cocoa
import Kit

// Where the presets and the guard limit are stored (one key and one default each), and which
// readings count for the guard and the curve: CPU and GPU temperatures.
internal enum FanStore {
    static var guardLimit: Int {
        get { FanPresets.guardLimit(Store.shared.int(key: "fan_guard_limit", defaultValue: FanPresets.defaultGuardLimit)) }
        set { Store.shared.set(key: "fan_guard_limit", value: FanPresets.guardLimit(newValue)) }
    }
    
    static var presets: [FanPreset] {
        get { FanPresets.decode(Store.shared.data(key: "fan_presets")) }
        set {
            if let data = FanPresets.encode(newValue) {
                Store.shared.set(key: "fan_presets", value: data)
            }
        }
    }
    
    static func cpuGpuTemperatures(_ sensors: [Sensor_p]) -> [Double] {
        sensors.filter({ $0.type == .temperature && ($0.group == .CPU || $0.group == .GPU) }).map({ $0.value })
    }
}

// Fan events in ~/Library/Logs/Stats-fans.log. A "Stats inició" with no "Stats se cerró" before
// it means a crash; its report is in ~/Library/Logs/DiagnosticReports/Stats-*.ips.
internal func fanLog(_ message: String) {
    let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Stats-fans.log")
    let line = Data("\(ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: .withInternetDateTime)) \(message)\n".utf8)
    guard let handle = try? FileHandle(forWritingTo: url) else {
        try? line.write(to: url)
        return
    }
    defer { try? handle.close() }
    _ = try? handle.seekToEnd()
    try? handle.write(contentsOf: line)
}

public class Sensors: Module {
    private var sensorsReader: SensorsReader?
    private let popupView: Popup
    private let settingsView: Settings
    private let portalView: Portal
    private let notificationsView: Notifications
    
    private var fanValueState: FanValue {
        FanValue(rawValue: Store.shared.string(key: "\(self.config.name)_fanValue", defaultValue: "percentage")) ?? .percentage
    }
    
    private var selectedSensor: String
    private var guardState = GuardState() { // main thread only
        didSet { self.popupView.guardActive = self.guardState.tripped }
    }
    
    public init() {
        self.settingsView = Settings(.sensors)
        self.popupView = Popup()
        self.portalView = Portal(.sensors)
        self.notificationsView = Notifications(.sensors)
        self.selectedSensor = Store.shared.string(key: "\(ModuleType.sensors.stringValue)_sensor", defaultValue: "Average System Total")
        
        super.init(
            moduleType: .sensors,
            popup: self.popupView,
            settings: self.settingsView,
            portal: self.portalView,
            notifications: self.notificationsView
        )
        guard self.available else { return }
        
        self.sensorsReader = SensorsReader { [weak self] value in
            self?.usageCallback(value)
        }
        
        self.settingsView.setList(self.sensorsReader?.list.sensors)
        self.popupView.setup(self.sensorsReader?.list.sensors)
        self.portalView.setup(self.sensorsReader?.list.sensors)
        self.notificationsView.setup(self.sensorsReader?.list.sensors)
        
        self.settingsView.callback = { [weak self] in
            self?.sensorsReader?.read()
        }
        self.settingsView.setInterval = { [weak self] value in
            self?.sensorsReader?.setInterval(value)
        }
        self.settingsView.HIDcallback = { [weak self] in
            DispatchQueue.global(qos: .background).async {
                self?.sensorsReader?.HIDCallback()
                DispatchQueue.main.async {
                    self?.popupView.setup(self?.sensorsReader?.list.sensors)
                    self?.portalView.setup(self?.sensorsReader?.list.sensors)
                    self?.settingsView.setList(self?.sensorsReader?.list.sensors)
                    self?.notificationsView.setup(self?.sensorsReader?.list.sensors)
                }
            }
        }
        self.settingsView.unknownCallback = { [weak self] in
            DispatchQueue.global(qos: .background).async {
                self?.sensorsReader?.unknownCallback()
                DispatchQueue.main.async {
                    self?.popupView.setup(self?.sensorsReader?.list.sensors)
                    self?.portalView.setup(self?.sensorsReader?.list.sensors)
                    self?.settingsView.setList(self?.sensorsReader?.list.sensors)
                    self?.notificationsView.setup(self?.sensorsReader?.list.sensors)
                }
            }
        }
        self.selectedSensor = Store.shared.string(key: "\(ModuleType.sensors.stringValue)_sensor", defaultValue: self.selectedSensor)
        self.settingsView.selectedHandler = { [weak self] value in
            self?.selectedSensor = value
            self?.sensorsReader?.read()
        }
        
        self.setReaders([self.sensorsReader])
        
        NotificationCenter.default.addObserver(self, selector: #selector(self.fanChosen), name: .fanUserChose, object: nil)
        fanLog("Stats inició")
        self.reopenAfterCrash()
    }
    
    // A shell that outlives Stats. No "Stats se cerró" as the last line means it crashed: log the
    // report macOS wrote and open it again, unless it died within a minute (no crash loop).
    private func reopenAfterCrash() {
        let script = """
        while kill -0 "$1" 2>/dev/null; do sleep 2; done
        # ASCII pattern: Process decomposes accents in arguments, so an accented one never matches.
        tail -n 1 "$2" | grep -q "Stats se cerr" && exit 0
        sleep 8
        report=$(find "$HOME/Library/Logs/DiagnosticReports" -name 'Stats-*.ips' -mmin -1 | tail -n 1)
        echo "$(date +%Y-%m-%dT%H:%M:%S%z) caída detectada: ${report:-sin reporte de macOS}" >> "$2"
        [ $(($(date +%s) - $3)) -gt 60 ] && open "$4"
        """
        let watcher = Process()
        watcher.executableURL = URL(fileURLWithPath: "/bin/sh")
        watcher.arguments = ["-c", script, "sh", String(getpid()),
                             FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Stats-fans.log").path,
                             String(Int(Date().timeIntervalSince1970)), Bundle.main.bundlePath]
        do {
            try watcher.run()
        } catch {
            fanLog("sin reapertura automática: \(error.localizedDescription)")
        }
    }
    
    // Only Sam's own choices (a preset, a fan control) arrive here, never the app's re-applies.
    @objc private func fanChosen() {
        self.guardState.userChose()
    }
    
    private func checkFanGuard(_ sensors: [Sensor_p]) {
        let fans = sensors.compactMap({ $0 as? Fan }).filter({ !$0.isComputed })
        let manual = fans.contains(where: { !($0.customMode?.isAutomatic ?? true) })
        let temperatures = FanStore.cpuGpuTemperatures(sensors)
        let limit = Double(FanStore.guardLimit)
        
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let action = self.guardState.step(manual: manual, temperatures: temperatures, limit: limit, now: Date())
            guard action != .none else { return }
            fanLog("protección térmica: \(action), más caliente \(FanPresets.hottest(temperatures) ?? 0) °C, límite \(limit) °C")
            
            if action == .restore {
                let restored = self.popupView.restoreAfterGuard()
                _ = showNotification(
                    title: "Protección térmica terminada",
                    subtitle: "Temperatura bajo \(temperature(limit - FanPresets.guardReleaseMargin)): vuelve \(restored)."
                )
                return
            }
            if !self.popupView.applyGuard(action) {
                fans.forEach { fan in
                    var fan = fan
                    let mode: FanMode = action == .maximum ? .forced : .automatic
                    fan.customMode = mode
                    SMCHelper.shared.setFanMode(fan.id, mode: mode.rawValue)
                    if action == .maximum {
                        SMCHelper.shared.setFanSpeed(fan.id, speed: Int(fan.maxSpeed))
                    }
                }
                if action == .automatic {
                    NotificationCenter.default.post(name: .checkFanModes, object: nil)
                }
            }
            
            let hottest = FanPresets.hottest(temperatures).map({ temperature($0) }) ?? ""
            _ = showNotification(
                title: action == .maximum ? "Ventiladores al máximo" : "Ventiladores en automático",
                subtitle: action == .maximum ? "CPU/GPU a \(hottest), límite \(temperature(limit))." : "Se perdió la lectura de temperatura."
            )
        }
    }
    
    // Fail-safe: quitting always hands the fans back to macOS and forgets the manual mode,
    // so the next launch does not believe a preset is still active (H9).
    public override func willTerminate() {
        fanLog("Stats se cerró")
        guard let reader = self.sensorsReader else { return }
        
        var manual = false
        reader.list.sensors.filter({ $0 is Fan }).forEach { (s: Sensor_p) in
            if var f = s as? Fan, let mode = f.customMode, !mode.isAutomatic {
                manual = true
                f.customMode = .automatic
                if SMCHelper.shared.isActive() {
                    SMCHelper.shared.setFanMode(f.id, mode: FanMode.automatic.rawValue)
                }
            }
        }
        if manual && SMCHelper.shared.isActive() {
            SMCHelper.shared.resetFanControl()
        }
    }
    
    private func usageCallback(_ raw: Sensors_List?) {
        guard let value = raw, self.enabled else { return }
        
        self.checkFanGuard(value.sensors)
        self.popupView.usageCallback(value.sensors)
        self.portalView.usageCallback(value.sensors)
        self.notificationsView.usageCallback(value.sensors)
        
        let activeWidgets = self.menuBar.widgets.filter{ $0.isActive }
        self.sensorsReader?.sleepMode(state: activeWidgets.contains(where: {$0.item is Label}) && activeWidgets.count == 1)
        
        activeWidgets.forEach { (w: SWidget) in
            switch w.item {
            case let widget as Mini:
                if let active = value.sensors.first(where: { $0.key == self.selectedSensor }) {
                    var value: Double = active.localValue/100
                    var unit: String = active.miniUnit
                    if let fan = active as? Fan, self.fanValueState == .percentage {
                        value = Double(fan.percentage)/100
                        unit = "%"
                    } else if active.type == .temperature {
                        unit = UnitTemperature.current == .fahrenheit ? "°F" : "°C"
                    }
                    if value > 999 {
                        unit = ""
                    }
                    widget.setValue(value)
                    widget.setSuffix(unit)
                    // Hovering the menu bar shows which sensor is on display.
                    let tip = "\(active.name): \(active.formattedValue)"
                    DispatchQueue.main.async {
                        if widget.toolTip != tip { widget.toolTip = tip }
                    }
                }
            case let widget as StackWidget:
                var list: [Stack_t] = []
                var tips: [String] = []
                
                value.sensors.forEach { (s: Sensor_p) in
                    if s.state {
                        var value = s.formattedMiniValue
                        if let f = s as? Fan {
                            if self.fanValueState == .percentage {
                                value = "\(f.percentage)%"
                            }
                        }
                        // Two stacked temperatures look alike: say which chip each one is.
                        if s.type == .temperature && (s.group == .CPU || s.group == .GPU) {
                            value = "\(s.group == .CPU ? "CPU" : "GPU") \(value)"
                        }
                        list.append(Stack_t(key: s.key, value: value))
                        tips.append("\(s.name): \(s.formattedValue)")
                    }
                }
                
                widget.setValues(list)
                let tip = tips.joined(separator: "\n")
                DispatchQueue.main.async {
                    if widget.toolTip != tip { widget.toolTip = tip }
                }
            case let widget as BarChart:
                var flatList: [[ColorValue]] = []
                value.sensors.filter{ $0 is Fan }.forEach { (s: Sensor_p) in
                    if s.state, let f = s as? Fan {
                        flatList.append([ColorValue(Double(f.percentage) / 100)])
                    }
                }
                widget.setValue(flatList)
            case let widget as IconWidget:
                widget.setValue(value.sensors.contains(where: { $0 is Fan && !$0.isComputed && $0.value > 0 }))
            default: break
            }
        }
    }
}
