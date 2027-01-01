//
//  popup.swift
//  Sensors
//
//  Created by Serhiy Mytrovtsiy on 22/06/2020.
//  Using Swift 5.0.
//  Running on macOS 10.15.
//
//  Copyright © 2020 Serhiy Mytrovtsiy. All rights reserved.
//

import Cocoa
import Kit

extension Notification.Name {
    // A fan was changed by hand (slider, min/max or mode buttons): no preset is active anymore.
    static let fanManualControl = Notification.Name("fanManualControl") // any change of fan control
    static let fanUserChose = Notification.Name("fanUserChose") // only Sam's own choices: the guard reads it
    // The preset editor saved a new list in fan_presets.
    static let fanPresetsChanged = Notification.Name("fanPresetsChanged")
}

internal class Popup: PopupWrapper {
    private var list: [String: NSView] = [:]
    
    private var unknownSensorsState: Bool { Store.shared.bool(key: "Sensors_unknown", defaultValue: false) }
    private var fanValueState: FanValue = .percentage
    
    private var sensors: [Sensor_p] = []
    private let settingsView: NSStackView = NSStackView()
    private let sensorsCache = PopupCache<[Sensor_p]>()
    
    private var fanControlState: Bool {
        get { Store.shared.bool(key: "Sensors_fanControl", defaultValue: true) }
        set { Store.shared.set(key: "Sensors_fanControl", value: newValue) }
    }
    
    private var presets: [FanPreset] = FanPresets.defaults
    private var activePreset: String? = nil // nil = Manual, or Protección térmica while guardActive
    // Only Sam's choices change it; sleep, the guard and failures do not (see FanPresets.chosen).
    private var chosenPreset: FanPreset {
        get { FanPresets.chosen(Store.shared.string(key: "fan_active_preset", defaultValue: ""), in: self.presets) }
        set { Store.shared.set(key: "fan_active_preset", value: newValue.name) }
    }
    // The next reading with a temperature applies the chosen preset: at launch, on wake, after a lost reading.
    private var restorePending: Bool = true
    private var presetRetry: DispatchWorkItem? = nil
    // Set by Sensors from its GuardState; the menu shows "Protección térmica" while it holds.
    internal var guardActive: Bool = false {
        didSet {
            if guardActive != oldValue && self.activePreset == nil {
                self.showActivePreset()
            }
        }
    }
    private var indicator: PresetIndicator { self.guardActive ? .protection : .manual }
    private var presetButton: NSPopUpButton? = nil
    private var presetLabel: NSTextField? = nil
    private var presetStatusReset: DispatchWorkItem? = nil
    private var presetReapply: DispatchWorkItem? = nil
    private var curveButton: PopupButton? = nil
    private var curveClosedAt: Date = .distantPast
    private var curvePopover: NSPopover? = nil
    private var curveEditorPreset: String? = nil // preset the open chart edits
    private var lastHottest: Double? = nil
    private var lastFanPercent: Double? = nil
    private var curvePercent: Int? = nil // last percent sent by a curve preset
    private var fanViews: [FanView] { self.list.values.compactMap { $0 as? FanView } }
    // Fans whose speed can be set (min differs from max): presets and the guard act on these.
    private var controllableFanViews: [FanView] { self.fanViews.filter({ $0.fan.maxSpeed != $0.fan.minSpeed }) }
    
    public init() {
        super.init(ModuleType.sensors, frame: NSRect( x: 0, y: 0, width: Constants.Popup.width, height: 0))
        
        self.fanValueState = FanValue(rawValue: Store.shared.string(key: "Sensors_popup_fanValue", defaultValue: self.fanValueState.rawValue)) ?? .percentage
        
        self.orientation = .vertical
        self.spacing = 0
        self.translatesAutoresizingMaskIntoConstraints = false
        
        self.settingsView.orientation = .vertical
        self.settingsView.spacing = Constants.Settings.margin
        
        self.settingsView.addArrangedSubview(PreferencesSection([
            PreferencesRow(localizedString("Keyboard shortcut"), component: KeyboardShartcutView(
                callback: self.setKeyboardShortcut,
                value: self.keyboardShortcut
            ))
        ]))
        
        self.settingsView.addArrangedSubview(PreferencesSection([
            PreferencesRow(localizedString("Fan value"), component: selectView(
                action: #selector(self.toggleFanValue),
                items: FanValues,
                selected: self.fanValueState.rawValue
            ))
        ]))
        #if arch(arm64)
        NotificationCenter.default.addObserver(self, selector: #selector(self.checkFanModesAndResetFtst), name: .checkFanModes, object: nil)
        #endif
        NotificationCenter.default.addObserver(self, selector: #selector(self.manualFanControl), name: .fanManualControl, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(self.userChose(_:)), name: .fanUserChose, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(self.willSleep), name: NSWorkspace.willSleepNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(self.didWake), name: NSWorkspace.didWakeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(self.reloadPresets(_:)), name: .fanPresetsChanged, object: nil)
    }
    
    deinit {
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }
    
    #if arch(arm64)
    @objc private func checkFanModesAndResetFtst() {
        let fanViews = self.list.values.compactMap { $0 as? FanView }
        guard !fanViews.isEmpty else { return }
        guard fanViews.allSatisfy({ $0.fan.mode.isAutomatic }) else { return }
        SMCHelper.shared.resetFanControl()
    }
    #endif
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    internal func setup(_ values: [Sensor_p]? = nil, reload: Bool = false) {
        guard let values = reload ? self.sensors : values else { return }
        let fans = values.filter({ $0.type == .fan && $0.popupState })
        var sensors = values
        if !self.unknownSensorsState {
            sensors = sensors.filter({ $0.group != .unknown })
        }
        
        self.subviews.forEach({ $0.removeFromSuperview() })
        if !reload {
            self.settingsView.subviews.filter({ $0.identifier == NSUserInterfaceItemIdentifier("sensor") }).forEach { v in
                v.removeFromSuperview()
            }
        }
        
        if !fans.isEmpty {
            let separator = SeparatorView(
                label: localizedString("Fans"),
                button: PopupButton(toolTip: localizedString("Control"), state: self.fanControlState) { [weak self] in
                    self?.toggleFanControl()
                }
            )
            separator.widthAnchor.constraint(equalToConstant: Constants.Popup.width).isActive = true
            if fans.contains(where: { !$0.isComputed }) {
                let curveButton = PopupButton(toolTip: "Curva y protección", state: false, icon: "chart.xyaxis.line") { [weak self] in
                    self?.toggleCurveEditor()
                }
                separator.insertArrangedSubview(curveButton, at: 0)
                self.curveButton = curveButton
            }
            self.addArrangedSubview(separator)
            
            if fans.contains(where: { !$0.isComputed }) {
                self.addArrangedSubview(self.presetRow())
            }
            
            let container = NSStackView()
            container.orientation = .vertical
            container.spacing = Constants.Popup.spacing
            
            fans.forEach { (f: Sensor_p) in
                if let fan = f as? Fan {
                    if f.isComputed {
                        let sensor = SensorView(fan, width: self.frame.width, toggleable: false) {}
                        self.list[fan.key] = sensor
                        container.addArrangedSubview(sensor)
                    } else {
                        let view = FanView(fan, width: self.frame.width) { [weak self] in
                            let h = container.arrangedSubviews.map({ $0.bounds.height + container.spacing }).reduce(0, +) - container.spacing
                            if container.frame.size.height != h && h >= 0 {
                                container.setFrameSize(NSSize(width: container.frame.width, height: h))
                            }
                            self?.recalculateHeight()
                        }
                        self.list[fan.key] = view
                        container.addArrangedSubview(view)
                    }
                }
            }
            
            let h = container.arrangedSubviews.map({ $0.bounds.height + container.spacing }).reduce(0, +) - container.spacing
            if container.frame.size.height != h {
                container.setFrameSize(NSSize(width: container.frame.width, height: h))
            }
            self.addArrangedSubview(container)
            // A rebuild (sensor toggled in settings) keeps the chosen preset and its curve.
            if self.activePreset == nil {
                self.manualFanControl()
            }
        }
        
        var types: [SensorType] = []
        sensors.forEach { (s: Sensor_p) in
            if !types.contains(s.type) {
                types.append(s.type)
            }
        }
        
        types.forEach { (typ: SensorType) in
            var filtered = sensors.filter{ $0.type == typ }
            var groups: [SensorGroup] = []
            filtered.forEach { (s: Sensor_p) in
                if !groups.contains(s.group) {
                    groups.append(s.group)
                }
            }
            
            if !reload {
                let section = PreferencesSection(title: localizedString(typ.rawValue))
                section.identifier = NSUserInterfaceItemIdentifier("sensor")
                groups.forEach { (group: SensorGroup) in
                    filtered.filter{ $0.group == group }.forEach { (s: Sensor_p) in
                        let btn = switchView(
                            action: #selector(self.toggleSensor),
                            state: s.popupState
                        )
                        btn.identifier = NSUserInterfaceItemIdentifier(rawValue: s.key)
                        section.add(PreferencesRow(localizedString(s.name), component: btn))
                    }
                }
                self.settingsView.addArrangedSubview(section)
            }
            
            if typ == .fan { return }
            filtered = filtered.filter{ $0.popupState }
            if filtered.isEmpty { return }
            
            self.addArrangedSubview(separatorView(localizedString(typ.rawValue), width: self.frame.width))
            groups.forEach { (group: SensorGroup) in
                filtered.filter{ $0.group == group }.forEach { (s: Sensor_p) in
                    let sensor = SensorView(s, width: self.frame.width) { [weak self] in
                        self?.recalculateHeight()
                    }
                    self.addArrangedSubview(sensor)
                    self.list[s.key] = sensor
                }
            }
        }
        
        if !reload {
            self.sensors = values
        }
        self.recalculateHeight()
    }
    
    internal func usageCallback(_ values: [Sensor_p]) {
        DispatchQueue.main.async(execute: {
            self.restoreChosenPreset(values)
            self.followCurve(values)
            values.filter({ $0 is Sensor }).forEach { (s: Sensor_p) in
                if let sensor = self.list[s.key] as? SensorView {
                    sensor.addHistoryPoint(s)
                }
            }
            
            self.sensorsCache.apply(values, visible: self.window?.isVisible ?? false, render: self.renderSensors)
        })
    }
    
    private func restoreChosenPreset(_ values: [Sensor_p]) {
        guard self.restorePending, values.contains(where: { $0 is Fan }),
              FanPresets.hottest(FanStore.cpuGpuTemperatures(values)) != nil else { return }
        self.restorePending = false
        let preset = self.chosenPreset
        guard !preset.isAutomatic else { return } // the fans already are
        fanLog("vuelve al preset: \(preset.name)")
        self.apply(preset)
    }
    
    // The helper did not answer: try again in a while instead of staying off the chosen preset.
    private func retryChosenPreset() {
        fanLog("el helper no confirmó el preset, se reintenta en 30 s")
        self.presetRetry?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.restorePending = true }
        self.presetRetry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: work)
    }
    
    // Fail-safe: asleep, the fans belong to macOS; on wake they go back to the chosen preset.
    @objc private func willSleep() {
        self.restorePending = false
        self.presetRetry?.cancel()
        self.presetReapply?.cancel()
        guard SMCHelper.shared.isActive(), self.fanViews.contains(where: { !($0.fan.customMode?.isAutomatic ?? true) }) else { return }
        fanLog("el Mac se duerme: ventiladores en automático")
        _ = self.applyGuard(.automatic)
        self.restorePending = false
    }
    
    @objc private func didWake() {
        self.restorePending = true
    }
    
    private func renderSensors(_ values: [Sensor_p]) {
        values.forEach { (s: Sensor_p) in
            switch self.list[s.key] {
            case let fan as FanView:
                if let f = s as? Fan {
                    fan.update(f)
                }
            case let sensor as SensorView:
                sensor.update(s)
            case .none, .some:
                break
            }
        }
    }
    
    public override func appear() {
        self.replay(self.sensorsCache, render: self.renderSensors)
    }
    
    private func recalculateHeight() {
        let h = self.arrangedSubviews.map({ $0.bounds.height + self.spacing }).reduce(0, +) - self.spacing
        if self.frame.size.height != h {
            self.setFrameSize(NSSize(width: self.frame.width, height: h))
            self.sizeCallback?(self.frame.size)
        }
    }
    
    // MARK: - Presets
    
    private func presetRow() -> NSView {
        let row = NSStackView(frame: NSRect(x: 0, y: 0, width: self.frame.width, height: 30))
        row.widthAnchor.constraint(equalToConstant: self.frame.width).isActive = true
        row.heightAnchor.constraint(equalToConstant: row.bounds.height).isActive = true
        row.orientation = .horizontal
        row.alignment = .centerY
        row.distribution = .fill
        row.spacing = 8
        row.edgeInsets = NSEdgeInsets(top: 0, left: Constants.Popup.margins, bottom: 0, right: Constants.Popup.margins)
        
        let label: NSTextField = TextView()
        label.stringValue = "Preset"
        // Fixed width: the status texts must not push the pop-up button sideways.
        let width = ["Preset", "Aplicando…", "No se aplicó"].map {
            NSAttributedString(string: $0, attributes: [.font: label.font ?? NSFont.systemFont(ofSize: 12)]).size().width
        }.max() ?? 0
        label.widthAnchor.constraint(equalToConstant: ceil(width) + 4).isActive = true
        
        let button = DropDownPopUpButton(frame: .zero, pullsDown: false)
        button.autoenablesItems = false
        button.controlSize = .small
        button.font = NSFont.systemFont(ofSize: 12)
        button.target = self
        button.action = #selector(self.choosePreset)
        // Fills up to the right margin, like the fan controls below, instead of floating mid-row.
        button.setContentHuggingPriority(.defaultLow, for: .horizontal)
        
        row.addArrangedSubview(label)
        row.addArrangedSubview(button)
        self.presetLabel = label
        self.presetButton = button
        self.reloadPresets()
        
        return row
    }
    
    // Edits from settings: a renamed active preset stays active, and an edited one is sent to the fans.
    @objc private func reloadPresets(_ notification: Notification? = nil) {
        let old = self.presets
        let chosen = self.chosenPreset.name
        self.presets = FanStore.presets
        if let from = notification?.userInfo?["from"] as? String, let to = notification?.userInfo?["to"] as? String,
           self.activePreset == from {
            self.activePreset = to
        }
        if let from = notification?.userInfo?["from"] as? String, let to = notification?.userInfo?["to"] as? String,
           chosen == from, let preset = self.presets.first(where: { $0.name == to }) {
            self.chosenPreset = preset
        } else if !self.presets.contains(where: { $0.name == chosen }) {
            // Deleted: save the default, or a later preset with the same name would become the choice.
            self.chosenPreset = self.chosenPreset
        }
        // A new curve for the active preset is followed on the next reading, without hysteresis.
        if let name = self.activePreset,
           old.first(where: { $0.name == name })?.curve != self.presets.first(where: { $0.name == name })?.curve {
            self.curvePercent = nil
        }
        var deleted = false
        if let name = self.activePreset, !self.presets.contains(where: { $0.name == name }) {
            self.activePreset = nil
            deleted = true
        }
        if let button = self.presetButton {
            button.removeAllItems()
            self.presets.forEach { button.addItem(withTitle: $0.name) }
            self.showActivePreset()
        }
        // An open chart follows edits made in settings, so its next save does not undo them.
        if (notification?.object as AnyObject?) !== self, let editor = self.curveEditor {
            editor.chart.curve = self.presets.first(where: { $0.name == self.curveEditorPreset })?.curve
        }
        guard notification != nil, notification?.userInfo?["from"] == nil else { return }
        // A deleted active preset gives way to the default one; an edited one is re-sent once
        // the edits stop, so key repeats and clicks do not queue a burst of helper calls.
        let preset = deleted ? self.chosenPreset : FanPresets.reapply(active: self.activePreset, old: old, new: self.presets)
        self.presetReapply?.cancel()
        guard let preset else { return }
        let work = DispatchWorkItem { [weak self] in self?.apply(preset) }
        self.presetReapply = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }
    
    // Shows "Aplicando…" while the helper works (the first unlock takes a few seconds) and
    // a failure in place of the label, so no modal window interrupts the popup. The button
    // stays enabled, so Automático is always one click away, and the label resets on its own.
    private func showPresetStatus(_ status: String?, error: String? = nil) {
        self.presetStatusReset?.cancel()
        self.presetLabel?.stringValue = status ?? "Preset"
        self.presetLabel?.textColor = error == nil ? .labelColor : .systemRed
        self.presetLabel?.toolTip = error
        guard status != nil else { return }
        let reset = DispatchWorkItem { [weak self] in self?.showPresetStatus(nil) }
        self.presetStatusReset = reset
        DispatchQueue.main.asyncAfter(deadline: .now() + (error == nil ? 40 : 6), execute: reset)
    }
    
    // With no preset active, the menu shows the state the fans are in ("Manual" or
    // "Protección térmica") as one more item, only while it lasts; choosing it does nothing.
    private func showActivePreset() {
        guard let button = self.presetButton else { return }
        while button.numberOfItems > self.presets.count {
            button.removeItem(at: button.numberOfItems - 1)
        }
        if let name = self.activePreset, let index = self.presets.firstIndex(where: { $0.name == name }) {
            button.selectItem(at: index)
            button.toolTip = nil
        } else {
            button.addItem(withTitle: self.indicator.title)
            button.selectItem(at: button.numberOfItems - 1)
            button.toolTip = self.indicator.tip
        }
    }
    
    // Curve presets: re-target the fans on every reading, with hysteresis.
    private func followCurve(_ values: [Sensor_p]) {
        self.lastHottest = FanPresets.hottest(FanStore.cpuGpuTemperatures(values))
        self.lastFanPercent = FanPresets.fanPercent(values.compactMap({ $0 as? Fan }).filter({ !$0.isComputed }).map({ (rpm: $0.value, min: $0.minSpeed, max: $0.maxSpeed) }))
        if let editor = self.curveEditor {
            editor.chart.hottest = self.lastHottest
            editor.chart.fanPercent = self.lastFanPercent
        }
        guard let name = self.activePreset, let curve = self.presets.first(where: { $0.name == name })?.curve,
              let hottest = self.lastHottest else { return }
        let percent = FanPresets.curvePercent(curve, temperature: hottest)
        guard FanPresets.curveStep(last: self.curvePercent, new: percent) else { return }
        self.curvePercent = percent
        self.controllableFanViews.forEach { view in
            let rpm = FanPresets.rpm(percent: percent, min: view.fan.minSpeed, max: view.fan.maxSpeed)
            view.applyPreset(rpm: rpm) { [weak self] ok in
                guard !ok else { return }
                DispatchQueue.main.async {
                    guard self?.activePreset != nil else { return }
                    self?.activePreset = nil
                    self?.showActivePreset()
                    self?.retryChosenPreset()
                    _ = showNotification(title: "No se pudo aplicar \(name)", subtitle: "El helper no confirmó el cambio de los ventiladores.")
                }
            }
        }
    }
    
    // Curve chart: edits the active curve preset (else the first one with a curve) and the guard limit.
    private func toggleCurveEditor() {
        guard let button = self.curveButton else { return }
        // Red while the chart is open, like the settings button; set after the button's own toggle.
        defer { DispatchQueue.main.async { button.currentState = self.curvePopover?.isShown == true } }
        if let popover = self.curvePopover, popover.isShown {
            popover.close()
            return
        }
        // The click that closed a transient popover must not open it again.
        if Date().timeIntervalSince(self.curveClosedAt) < 0.3 { return }
        let active = self.presets.first(where: { $0.name == self.activePreset && $0.curve != nil })
        let preset = active ?? self.presets.first(where: { $0.curve != nil })
        let limit = FanStore.guardLimit
        let controller = CurveEditorController(presetName: preset?.name, curve: preset?.curve, limit: limit, hottest: self.lastHottest)
        controller.chart.fanPercent = self.lastFanPercent
        controller.chart.onChange = { [weak self] curve, limit in
            self?.saveCurve(preset?.name, curve: curve, limit: limit)
        }
        self.curveEditorPreset = preset?.name
        let popover = NSPopover()
        popover.behavior = .transient
        popover.delegate = self
        popover.contentViewController = controller
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minX)
        self.curvePopover = popover
    }
    
    private var curveEditor: CurveEditorController? {
        self.curvePopover?.contentViewController as? CurveEditorController
    }
    
    private func saveCurve(_ name: String?, curve: FanCurve?, limit: Int) {
        FanStore.guardLimit = limit
        guard let name, let curve else { return }
        FanStore.presets = FanPresets.setCurve(curve, of: name, in: self.presets)
        NotificationCenter.default.post(name: .fanPresetsChanged, object: self)
    }
    
    // Hand changes leave no preset active, except when every fan is back to automatic.
    @objc private func manualFanControl() {
        self.showPresetStatus(nil)
        self.curvePercent = nil
        let views = self.fanViews
        self.activePreset = !views.isEmpty && views.allSatisfy({ $0.fan.mode.isAutomatic }) ? FanPresets.automaticName : nil
        self.showActivePreset()
    }
    
    // Setting every fan to automatic by hand is choosing Automático. Moving one is temporary:
    // the chosen preset comes back after a sleep, the guard or a relaunch.
    @objc private func userChose(_ notification: Notification) {
        self.presetRetry?.cancel()
        guard notification.userInfo?["automatic"] as? Bool == true, self.fanViews.allSatisfy({ $0.fan.mode.isAutomatic }) else { return }
        self.chosenPreset = FanPresets.automatic
        fanLog("preset elegido: \(FanPresets.automaticName) (botón del ventilador)")
    }
    
    @objc private func choosePreset(_ sender: NSPopUpButton) {
        guard self.presets.indices.contains(sender.indexOfSelectedItem) else { return }
        // Read now: .fanUserChose ends the thermal guard, which rebuilds the menu and moves the selection.
        let preset = self.presets[sender.indexOfSelectedItem]
        self.presetReapply?.cancel()
        NotificationCenter.default.post(name: .fanUserChose, object: nil)
        self.chosenPreset = preset
        self.restorePending = false
        fanLog("preset elegido: \(preset.name)")
        self.apply(preset)
    }
    
    private func apply(_ preset: FanPreset) {
        guard SMCHelper.shared.isInstalled else {
            self.showActivePreset()
            self.showPresetStatus("No se aplicó", error: "\(preset.name): el helper de ventiladores no está instalado o aprobado.")
            return
        }
        
        // "Aplicando…" only when the helper is slow (the first unlock takes seconds); a quick
        // change finishes before it shows, so the label does not flash.
        // The notification clears the preset and the status (it also comes from hand changes);
        // keep the chosen one on screen while the helper works, so the menu does not flash.
        NotificationCenter.default.post(name: .fanManualControl, object: nil)
        self.activePreset = preset.name
        self.curvePercent = preset.curve.map { FanPresets.curvePercent($0, temperature: self.lastHottest ?? 0) }
        self.showActivePreset()
        let slow = DispatchWorkItem { [weak self] in self?.showPresetStatus("Aplicando…") }
        self.presetStatusReset = slow
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: slow)
        
        let group = DispatchGroup()
        var success = true
        self.controllableFanViews.forEach { view in
            let fan = view.fan
            var rpm = preset.isAutomatic ? nil : FanPresets.target(preset, fanId: fan.id, min: fan.minSpeed, max: fan.maxSpeed)
            if let curve = preset.curve {
                rpm = FanPresets.rpm(percent: FanPresets.curvePercent(curve, temperature: self.lastHottest ?? 0), min: fan.minSpeed, max: fan.maxSpeed)
            }
            group.enter()
            view.applyPreset(rpm: rpm) { ok in
                DispatchQueue.main.async {
                    success = success && ok
                    group.leave()
                }
            }
        }
        
        group.notify(queue: .main) { [weak self] in
            guard let self else { return }
            // A later choice already replaced this one: its own result decides what is shown.
            guard self.activePreset == preset.name else { return }
            if success {
                if preset.isAutomatic {
                    NotificationCenter.default.post(name: .checkFanModes, object: nil)
                }
                self.showPresetStatus(nil)
            } else {
                self.activePreset = nil
                self.showPresetStatus("No se aplicó", error: "\(preset.name): el helper no confirmó el cambio de los ventiladores.")
                self.retryChosenPreset()
            }
            self.showActivePreset()
        }
    }
    
    // Applies the thermal guard through the fan views so the popup shows the real state.
    // Returns false when there is no fan view (the caller then talks to the helper).
    internal func applyGuard(_ action: FanGuardAction) -> Bool {
        let views = self.controllableFanViews
        // Forget the preset even when the fans are hidden, so a rebuild cannot hand
        // control back to a curve over the guard.
        self.showPresetStatus(nil)
        self.curvePercent = nil
        self.presetRetry?.cancel()
        self.restorePending = action == .automatic // lost reading: back to the preset when it returns
        self.activePreset = action == .automatic ? FanPresets.automaticName : nil
        guard !views.isEmpty else { return false }
        views.forEach { view in
            view.applyPreset(rpm: action == .maximum ? Int(view.fan.maxSpeed) : nil) { _ in }
        }
        if action == .automatic {
            NotificationCenter.default.post(name: .checkFanModes, object: nil)
        }
        self.showActivePreset()
        return true
    }
    
    // Guard over: back to the chosen preset. Returns the name shown in the notification.
    internal func restoreAfterGuard() -> String {
        let preset = self.chosenPreset
        self.apply(preset)
        return preset.isAutomatic ? "a Automático" : "al preset \(preset.name)"
    }
    
    // MARK: - Settings
    
    public override func settings() -> NSView? {
        self.settingsView
    }
    
    @objc private func toggleFanValue(_ sender: NSMenuItem) {
        if let key = sender.representedObject as? String, let value = FanValue(rawValue: key) {
            self.fanValueState = value
            Store.shared.set(key: "Sensors_popup_fanValue", value: self.fanValueState.rawValue)
        }
    }
    
    // MARK: helpers
    
    @objc private func toggleSensor(_ sender: NSControl) {
        guard let id = sender.identifier else { return }
        Store.shared.set(key: "sensor_\(id.rawValue)_popup", value: controlState(sender))
        self.setup(reload: true)
    }
    
    @objc private func toggleFanControl() {
        self.fanControlState = !self.fanControlState
        NotificationCenter.default.post(name: .toggleFanControl, object: nil, userInfo: ["state": self.fanControlState])
    }
}

// MARK: - Sensor view

internal class SensorView: NSStackView {
    public var sizeCallback: (() -> Void)
    
    private var valueView: ValueSensorView!
    private var chartView: ChartSensorView!
    
    private var openned: Bool = false
    
    private var fanValueState: FanValue {
        FanValue(rawValue: Store.shared.string(key: "Sensors_popup_fanValue", defaultValue: FanValue.percentage.rawValue)) ?? .percentage
    }
    
    public init(_ sensor: Sensor_p, width: CGFloat, toggleable: Bool = true, callback: @escaping (() -> Void)) {
        self.sizeCallback = callback
        
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 22))
        
        self.orientation = .vertical
        self.distribution = .fillProportionally
        self.spacing = 0
        
        self.valueView = ValueSensorView(sensor, width: width, toggleable: toggleable, callback: { [weak self] in
            self?.open()
        })
        self.chartView = ChartSensorView(width: width, suffix: sensor.unit)
        
        self.addArrangedSubview(self.valueView)
        
        NSLayoutConstraint.activate([
            self.valueView.widthAnchor.constraint(equalTo: self.widthAnchor),
            self.widthAnchor.constraint(equalToConstant: self.bounds.width)
        ])
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    public func update(_ sensor: Sensor_p) {
        var value = sensor.formattedPopupValue
        if let fan = sensor as? Fan {
            value = self.fanValueState == .percentage ? "\(fan.percentage)%" : fan.formattedValue
        }
        self.valueView.update(value)
    }
    
    public func addHistoryPoint(_ sensor: Sensor_p) {
        self.chartView.update(sensor.localValue, sensor.unit)
    }
    
    private func open() {
        if self.openned {
            self.chartView.removeFromSuperview()
        } else {
            self.addArrangedSubview(self.chartView)
        }
        self.openned = !self.openned
        
        let h = self.arrangedSubviews.map({ $0.bounds.height }).reduce(0, +)
        self.setFrameSize(NSSize(width: self.frame.width, height: h))
        self.sizeCallback()
    }
}

internal class ValueSensorView: NSStackView {
    public var callback: (() -> Void)
    
    private var labelView: LabelField = {
        let view = LabelField(frame: NSRect.zero)
        view.cell?.truncatesLastVisibleLine = true
        return view
    }()
    private var valueView: ValueField = ValueField(frame: NSRect.zero)
    
    private let isToggleable: Bool
    
    public init(_ sensor: Sensor_p, width: CGFloat, toggleable: Bool = true, callback: @escaping (() -> Void)) {
        self.callback = callback
        self.isToggleable = toggleable
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 22))
        
        self.wantsLayer = true
        self.orientation = .horizontal
        self.distribution = .fillProportionally
        self.spacing = 0
        self.layer?.cornerRadius = 3
        
        self.labelView.stringValue = sensor.name
        self.labelView.toolTip = sensor.key
        self.valueView.stringValue = sensor.formattedValue
        
        self.addArrangedSubview(self.labelView)
        self.addArrangedSubview(self.valueView)
        
        if self.isToggleable {
            self.addTrackingArea(NSTrackingArea(
                rect: NSRect(x: 0, y: 0, width: self.frame.width, height: 22),
                options: [NSTrackingArea.Options.activeAlways, NSTrackingArea.Options.mouseEnteredAndExited, NSTrackingArea.Options.activeInActiveApp],
                owner: self,
                userInfo: nil
            ))
        }
        
        NSLayoutConstraint.activate([
            self.labelView.heightAnchor.constraint(equalToConstant: 16),
            self.heightAnchor.constraint(equalToConstant: self.bounds.height)
        ])
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    public func update(_ value: String) {
        self.valueView.stringValue = value
    }
    
    override func mouseDown(with theEvent: NSEvent) {
        guard self.isToggleable else { return }
        self.callback()
    }
    
    public override func mouseEntered(with: NSEvent) {
        guard self.isToggleable else { return }
        self.layer?.backgroundColor = .init(gray: 0.01, alpha: 0.05)
    }
    
    public override func mouseExited(with: NSEvent) {
        guard self.isToggleable else { return }
        self.layer?.backgroundColor = .none
    }
}

internal class ChartSensorView: NSStackView {
    private var chart: LineChartView? = nil
    private var currentSuffix: String
    
    public init(width: CGFloat, suffix: String) {
        self.currentSuffix = suffix
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 60))
        
        self.wantsLayer = true
        self.layer?.backgroundColor = NSColor.lightGray.withAlphaComponent(0.1).cgColor
        self.orientation = .horizontal
        self.distribution = .fillProportionally
        self.spacing = 0
        self.layer?.cornerRadius = 3
        
        self.chart = LineChartView(frame: NSRect(x: 0, y: 0, width: self.frame.width, height: self.frame.height), num: 120, scale: .linear)
        self.chart?.setSuffix(suffix)
        
        if let view = self.chart {
            self.addArrangedSubview(view)
        }
        
        NSLayoutConstraint.activate([
            self.widthAnchor.constraint(equalToConstant: self.bounds.width),
            self.heightAnchor.constraint(equalToConstant: self.bounds.height)
        ])
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func updateLayer() {
        self.chart?.display()
    }
    
    public func update(_ value: Double, _ suffix: String) {
        guard let chart = self.chart else { return }
        if self.currentSuffix != suffix {
            self.currentSuffix = suffix
            chart.setSuffix(suffix)
        }
        chart.addValue(value/100)
    }
}

// MARK: - Fan view

internal class FanView: NSStackView {
    public var sizeCallback: (() -> Void)
    
    internal var fan: Fan
    private var ready: Bool = false
    
    private var helperView: NSView? = nil
    private var controlView: NSView? = nil
    private var buttonsView: NSView? = nil
    
    private var valueField: NSTextField? = nil
    private var sliderValueField: NSTextField? = nil
    
    private var slider: NSSlider? = nil
    private var modeButtons: ModeButtons? = nil
    private var debouncer: DispatchWorkItem? = nil
    
    private var barView: BarChartView = BarChartView(size: 6, horizontal: true)
    
    private var minBtn: NSButton? = nil
    private var maxBtn: NSButton? = nil
    
    private var speedState: Bool { Store.shared.bool(key: "Sensors_speed", defaultValue: false) }
    private var syncState: Bool { Store.shared.bool(key: "Sensors_fansSync", defaultValue: false) }
    private var speed: Double {
        get {
            if let v = self.fan.customSpeed, self.speedState {
                return Double(v)
            }
            return self.fan.value
        }
    }
    private var controlState: Bool
    private var helperInstalled: Bool = false
    private var helperButton: NSButton? = nil
    private var approvalPollTimer: Timer? = nil
    private var fanValue: FanValue {
        FanValue(rawValue: Store.shared.string(key: "Sensors_popup_fanValue", defaultValue: FanValue.percentage.rawValue)) ?? .percentage
    }
    
    private var horizontalMargin: CGFloat {
        self.edgeInsets.top + self.edgeInsets.bottom + (self.spacing*CGFloat(self.arrangedSubviews.count))
    }
    
    public init(_ fan: Fan, width: CGFloat, callback: @escaping (() -> Void)) {
        self.fan = fan
        self.sizeCallback = callback
        self.controlState = Store.shared.bool(key: "Sensors_fanControl", defaultValue: true)
        
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 0))
        
        self.helperView = self.noHelper()
        self.controlView = self.control()
        self.buttonsView = self.mode()
        
        self.orientation = .vertical
        self.alignment = .centerX
        self.distribution = .fillProportionally
        self.spacing = 1
        self.edgeInsets = NSEdgeInsets(top: 4, left: 0, bottom: 4, right: 0)
        self.wantsLayer = true
        self.layer?.cornerRadius = Constants.Popup.radius
        
        self.nameAndSpeed()
        self.setupControls()
        
        NotificationCenter.default.addObserver(self, selector: #selector(self.syncFanSpeed), name: .syncFansControl, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(self.changeHelperState), name: .fanHelperState, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(self.controlCallback), name: .toggleFanControl, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(self.recheckHelperState), name: NSApplication.didBecomeActiveNotification, object: nil)
        
        if let fanMode = self.fan.customMode, self.speedState && fanMode != FanMode.automatic {
            SMCHelper.shared.setFanMode(fan.id, mode: fanMode.rawValue)
            self.modeButtons?.setMode(FanMode(rawValue: fanMode.rawValue) ?? .automatic)
            
            self.setSpeed(value: Int(self.speed), then: { [weak self] in
                DispatchQueue.main.async { [weak self] in
                    self?.sliderValueField?.textColor = .systemBlue
                }
            })
        }
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    deinit {
        self.approvalPollTimer?.invalidate()
        NotificationCenter.default.removeObserver(self, name: .syncFansControl, object: nil)
        NotificationCenter.default.removeObserver(self, name: .fanHelperState, object: nil)
        NotificationCenter.default.removeObserver(self, name: .toggleFanControl, object: nil)
        NotificationCenter.default.removeObserver(self, name: NSApplication.didBecomeActiveNotification, object: nil)
    }
    
    private func nameAndSpeed() {
        let row: NSStackView = NSStackView(frame: NSRect(x: 0, y: 0, width: self.frame.width, height: 16))
        row.widthAnchor.constraint(equalToConstant: self.frame.width).isActive = true
        row.heightAnchor.constraint(equalToConstant: row.bounds.height).isActive = true
        row.orientation = .horizontal
        row.distribution = .fillEqually
        row.spacing = 0
        
        let nameField: NSTextField = TextView()
        nameField.stringValue = self.fan.name
        nameField.toolTip = self.fan.key
        nameField.cell?.truncatesLastVisibleLine = true
        
        let value = self.fan.value
        let valueField: NSTextField = TextView()
        valueField.font = NSFont.systemFont(ofSize: 13, weight: .regular)
        valueField.alignment = .trailing
        valueField.stringValue = self.fanValue == .percentage ? "\(self.fan.percentage)%" : self.fan.formattedValue
        valueField.toolTip = "\(value)"
        
        let percentage = self.fan.percentage < 0 ? 0 : self.fan.percentage
        self.barView.widthAnchor.constraint(equalToConstant: 110).isActive = true
        self.barView.setValue(ColorValue(Double(percentage) / 100))
        
        row.addArrangedSubview(nameField)
        row.addArrangedSubview(self.barView)
        row.addArrangedSubview(valueField)
        
        self.valueField = valueField
        
        self.addArrangedSubview(row)
    }
    
    private func noHelper() -> NSView {
        let view: NSView = NSView(frame: NSRect(x: 0, y: 0, width: self.frame.width, height: 30))
        view.heightAnchor.constraint(equalToConstant: view.bounds.height).isActive = true
        
        let container = NSStackView(frame: NSRect(x: 0, y: 4, width: view.frame.width, height: view.frame.height - 8))
        container.wantsLayer = true
        container.layer?.cornerRadius = Constants.Popup.radius
        container.orientation = .horizontal
        container.alignment = .centerY
        container.distribution = .fillProportionally
        container.spacing = 0
        container.wantsLayer = true
        container.layer?.backgroundColor = (isDarkMode ? NSColor(red: 17/255, green: 17/255, blue: 17/255, alpha: 0.25) : NSColor(red: 225/255, green: 225/255, blue: 225/255, alpha: 1)).cgColor
        
        let button: NSButton = NSButton()
        button.isBordered = false
        button.target = self
        button.isBordered = false
        button.wantsLayer = true
        button.layer?.backgroundColor = NSColor.clear.cgColor
        button.attributedTitle = NSAttributedString(string: localizedString("Install fan helper"), attributes: [
            .foregroundColor: NSColor.secondaryLabelColor,
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold)
        ])
        button.action = #selector(self.installHelper)
        self.helperButton = button
        
        container.addArrangedSubview(button)
        view.addSubview(container)
        
        return view
    }
    
    private func mode() -> NSView {
        let view: NSView = NSView(frame: NSRect(x: 0, y: 0, width: self.frame.width, height: 44))
        view.heightAnchor.constraint(equalToConstant: view.bounds.height).isActive = true
        
        let buttons = ModeButtons(frame: NSRect(
            x: 0,
            y: 4,
            width: view.frame.width,
            height: view.frame.height - 8
        ), mode: self.fan.mode)
        buttons.callback = { [weak self] (mode: FanMode) in
            if let fan = self?.fan, mode == .automatic || fan.mode != mode {
                self?.fan.mode = mode
                self?.fan.customMode = mode
                SMCHelper.shared.setFanMode(fan.id, mode: mode.rawValue)
            }
            self?.toggleControlView(mode == .forced)
            self?.manualControl()
        }
        buttons.off = { [weak self] in
            if let fan = self?.fan {
                if self?.fan.mode != .forced {
                    self?.fan.mode = .forced
                    SMCHelper.shared.setFanMode(fan.id, mode: FanMode.forced.rawValue)
                }
                self?.fan.customMode = .forced
                SMCHelper.shared.setFanSpeed(fan.id, speed: 0)
                self?.fan.customSpeed = 0
            }
            self?.toggleControlView(false)
            self?.manualControl()
        }
        buttons.turbo = { [weak self] in
            if let fan = self?.fan {
                if self?.fan.mode != .forced {
                    self?.fan.mode = .forced
                    SMCHelper.shared.setFanMode(fan.id, mode: FanMode.forced.rawValue)
                }
                self?.fan.customMode = .forced
                SMCHelper.shared.setFanSpeed(fan.id, speed: Int(fan.maxSpeed))
                self?.fan.customSpeed = Int(fan.maxSpeed)
            }
            self?.toggleControlView(false)
            self?.manualControl()
        }
        
        view.addSubview(buttons)
        self.modeButtons = buttons
        
        return view
    }
    
    private func control() -> NSView {
        let view: NSStackView = NSStackView(frame: NSRect(x: 0, y: 0, width: self.frame.width, height: 40))
        view.heightAnchor.constraint(equalToConstant: view.bounds.height).isActive = true
        view.widthAnchor.constraint(equalToConstant: self.frame.width).isActive = true
        view.identifier = NSUserInterfaceItemIdentifier(rawValue: "control")
        
        view.orientation = .vertical
        view.distribution = .fill
        view.edgeInsets = NSEdgeInsets(top: 0, left: Constants.Popup.margins/2, bottom: Constants.Popup.margins/2, right: Constants.Popup.margins/2)
        
        let slider: NSSlider = NSSlider()
        slider.minValue = self.fan.minSpeed
        slider.maxValue = self.fan.maxSpeed
        slider.doubleValue = self.speed
        slider.isContinuous = true
        slider.action = #selector(self.sliderCallback)
        slider.target = self
        
        let levels: NSStackView = NSStackView()
        levels.heightAnchor.constraint(equalToConstant: 16).isActive = true
        levels.orientation = .horizontal
        levels.distribution = .fill
        
        let minBtn: NSButtonWithPadding = NSButtonWithPadding()
        minBtn.horizontalPadding = 4
        minBtn.title = "\(Int(self.fan.minSpeed))"
        minBtn.toolTip = localizedString("Min")
        minBtn.setButtonType(.toggle)
        minBtn.isBordered = false
        minBtn.target = self
        minBtn.state = .off
        minBtn.action = #selector(self.setMin)
        minBtn.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        minBtn.wantsLayer = true
        minBtn.layer?.cornerRadius = Constants.Popup.radius
        minBtn.layer?.borderWidth = 1
        minBtn.layer?.borderColor = NSColor.lightGray.cgColor
        
        let valueField: NSTextField = TextView()
        valueField.font = NSFont.systemFont(ofSize: 11, weight: .light)
        valueField.textColor = .secondaryLabelColor
        valueField.alignment = .center
        valueField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        valueField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        if let speed = self.fan.customSpeed {
            valueField.stringValue = "\(Int(speed))"
        }
        
        let maxBtn: NSButtonWithPadding = NSButtonWithPadding()
        maxBtn.horizontalPadding = 4
        maxBtn.title = "\(Int(self.fan.maxSpeed))"
        maxBtn.toolTip = localizedString("Max")
        maxBtn.setButtonType(.toggle)
        maxBtn.isBordered = false
        maxBtn.target = self
        maxBtn.state = .off
        maxBtn.wantsLayer = true
        maxBtn.action = #selector(self.setMax)
        maxBtn.layer?.cornerRadius = Constants.Popup.radius
        maxBtn.layer?.borderWidth = 1
        maxBtn.layer?.borderColor = NSColor.lightGray.cgColor
        maxBtn.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        
        levels.addArrangedSubview(minBtn)
        levels.addArrangedSubview(valueField)
        levels.addArrangedSubview(maxBtn)
        
        view.addArrangedSubview(slider)
        view.addArrangedSubview(levels)
        
        levels.widthAnchor.constraint(equalTo: view.widthAnchor, constant: -Constants.Popup.margins).isActive = true
        
        self.slider = slider
        self.sliderValueField = valueField
        self.minBtn = minBtn
        self.maxBtn = maxBtn
        
        return view
    }
    
    private func toggleControlView(_ state: Bool) {
        guard let view = self.controlView else {
            return
        }
        
        if state {
            self.slider?.doubleValue = self.speed
            if self.speedState {
                self.setSpeed(value: Int(self.speed), then: {
                    DispatchQueue.main.async {
                        self.sliderValueField?.textColor = .systemBlue
                    }
                })
            }
            self.addArrangedSubview(view)
        } else {
            self.sliderValueField?.stringValue = ""
            self.sliderValueField?.textColor = .secondaryLabelColor
            self.minBtn?.state = .off
            self.maxBtn?.state = .off
            view.removeFromSuperview()
        }
        
        let h = self.arrangedSubviews.map({ $0.bounds.height }).reduce(0, +)
        self.setFrameSize(NSSize(width: self.frame.width, height: h + self.horizontalMargin))
        self.sizeCallback()
    }
    
    // rpm nil = automatic. Never posts syncFansControl, so per-fan percentages survive sync.
    internal func applyPreset(rpm: Int?, completion: @escaping (Bool) -> Void) {
        let mode: FanMode = rpm == nil ? .automatic : .forced
        self.fan.mode = mode
        self.fan.customMode = mode
        if let rpm {
            self.fan.customSpeed = rpm
        }
        self.modeButtons?.show(mode)
        // Only when the slider row really appears or goes: re-adding it resizes the popup
        // on every preset change, which made the rows jump.
        if (self.controlView?.superview != nil) != (mode == .forced) {
            self.toggleControlView(mode == .forced)
        }
        self.debouncer?.cancel()
        if let rpm {
            self.slider?.doubleValue = Double(rpm)
            self.sliderValueField?.stringValue = "\(rpm) RPM"
        }
        
        let id = self.fan.id
        SMCHelper.shared.setFanMode(id, mode: mode.rawValue) { ok in
            guard ok, let rpm else { return completion(ok) }
            SMCHelper.shared.setFanSpeed(id, speed: rpm, completion: completion)
        }
    }
    
    private func manualControl() {
        NotificationCenter.default.post(name: .fanUserChose, object: nil, userInfo: ["automatic": self.fan.mode.isAutomatic])
        NotificationCenter.default.post(name: .fanManualControl, object: nil)
    }
    
    private func setSpeed(value: Int, then: @escaping () -> Void = {}) {
        self.sliderValueField?.stringValue = "\(value) RPM"
        self.sliderValueField?.textColor = .secondaryLabelColor
        self.fan.customSpeed = value
        
        self.debouncer?.cancel()
        
        let task = DispatchWorkItem { [weak self] in
            DispatchQueue.global(qos: .userInteractive).async { [weak self] in
                if let id = self?.fan.id {
                    SMCHelper.shared.setFanSpeed(id, speed: value)
                }
                then()
            }
        }
        
        self.debouncer = task
        DispatchQueue.main.asyncAfter(deadline: DispatchTime.now() + 0.3, execute: task)
    }
    
    @objc private func sliderCallback(_ sender: NSSlider) {
        var value = sender.doubleValue
        if value > self.fan.maxSpeed {
            value = self.fan.maxSpeed
        } else if value < self.fan.minSpeed {
            value = self.fan.minSpeed
        }
        
        self.minBtn?.state = .off
        self.maxBtn?.state = .off
        self.manualControl()
        
        self.setSpeed(value: Int(value), then: {
            DispatchQueue.main.async {
                self.slider?.intValue = Int32(value)
                self.sliderValueField?.textColor = .systemBlue
            }
        })
        
        if sender.tag != 4 {
            if self.fan.minSpeed != 0 && self.fan.maxSpeed != 0 && self.fan.maxSpeed != self.fan.minSpeed {
                let percentage = Int((100*(value-self.fan.minSpeed))/(self.fan.maxSpeed - self.fan.minSpeed))
                NotificationCenter.default.post(name: .syncFansControl, object: nil, userInfo: ["percentage": percentage])
            } else {
                NotificationCenter.default.post(name: .syncFansControl, object: nil, userInfo: ["speed": Int(value)])
            }
        }
    }
    
    @objc func setMin() {
        self.slider?.doubleValue = self.fan.minSpeed
        self.maxBtn?.state = .off
        self.setSpeed(value: Int(self.fan.minSpeed))
        self.manualControl()
        NotificationCenter.default.post(name: .syncFansControl, object: nil, userInfo: ["speed": Int(self.fan.minSpeed)])
    }
    
    @objc func setMax() {
        self.slider?.doubleValue = self.fan.maxSpeed
        self.minBtn?.state = .off
        self.setSpeed(value: Int(self.fan.maxSpeed))
        self.manualControl()
        NotificationCenter.default.post(name: .syncFansControl, object: nil, userInfo: ["speed": Int(self.fan.maxSpeed)])
    }
    
    @objc private func syncFanSpeed(_ notification: Notification) {
        guard self.syncState else { return }
        var speed = notification.userInfo?["speed"] as? Int
        if let percentage = notification.userInfo?["percentage"] as? Int {
            speed = FanPresets.rpm(percent: percentage, min: self.fan.minSpeed, max: self.fan.maxSpeed)
        }
        
        guard let speed, self.fan.customSpeed != speed else { return }
        
        let slider = NSSlider()
        slider.tag = 4
        slider.maxValue = 30000
        slider.intValue = Int32(speed)
        
        self.sliderCallback(slider)
    }
    
    public func update(_ value: Fan) {
        DispatchQueue.main.async(execute: {
            if (self.window?.isVisible ?? false) || !self.ready {
                self.fan.value = value.value
                
                var newValue = ""
                if value.value != 1 {
                    if self.fan.maxSpeed == 1 || self.fan.maxSpeed == 0 {
                        newValue = "\(Int(value.value)) RPM"
                    } else {
                        newValue = self.fanValue == .percentage ? "\(value.percentage)%" : value.formattedValue
                    }
                }
                
                self.valueField?.stringValue = newValue
                self.valueField?.toolTip = value.formattedValue
                
                let percentage = value.percentage < 0 ? 0 : value.percentage
                self.barView.setValue(ColorValue(Double(percentage) / 100))
                
                self.ready = true
            }
        })
    }
    
    @objc private func installHelper() {
        SMCHelper.shared.install { [weak self] state in
            DispatchQueue.main.async {
                switch state {
                case .enabled:
                    NotificationCenter.default.post(name: .fanHelperState, object: nil, userInfo: ["state": true])
                case .requiresApproval:
                    self?.showApprovalPending()
                case .failed:
                    self?.showInstallFailed()
                    NotificationCenter.default.post(name: .fanHelperState, object: nil, userInfo: ["state": false])
                }
            }
        }
    }
    
    @objc private func openLoginItems() {
        SMCHelper.shared.openLoginItems()
    }
    
    private func showApprovalPending() {
        self.helperButton?.title = localizedString("Approve in System Settings ▸ Login Items")
        self.helperButton?.action = #selector(self.openLoginItems)
        
        self.startApprovalPolling()
        
        let alert = NSAlert()
        alert.messageText = localizedString("Fan helper needs your approval")
        alert.informativeText = localizedString("To control the fans, enable Stats in System Settings ▸ Login Items.")
        alert.addButton(withTitle: localizedString("Open Login Items"))
        alert.addButton(withTitle: localizedString("Cancel"))
        
        if alert.runModal() == .alertFirstButtonReturn {
            SMCHelper.shared.openLoginItems()
        }
    }
    
    private func showInstallFailed() {
        let alert = NSAlert()
        alert.messageText = localizedString("Could not enable the fan helper")
        alert.informativeText = localizedString("Open System Settings ▸ Login Items, make sure Stats is allowed in the background, then try again.")
        alert.addButton(withTitle: localizedString("Open Login Items"))
        alert.addButton(withTitle: localizedString("Cancel"))
        
        if alert.runModal() == .alertFirstButtonReturn {
            SMCHelper.shared.openLoginItems()
        }
    }
    
    private func startApprovalPolling() {
        self.approvalPollTimer?.invalidate()
        var elapsed: TimeInterval = 0
        self.approvalPollTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] timer in
            elapsed += 2
            if SMCHelper.shared.isInstalled {
                timer.invalidate()
                self?.approvalPollTimer = nil
                DispatchQueue.main.async {
                    self?.helperButton?.title = localizedString("Install fan helper")
                    self?.helperButton?.action = #selector(FanView.installHelper)
                    self?.setupControls(true)
                }
            } else if elapsed >= 60 {
                timer.invalidate()
                self?.approvalPollTimer = nil
            }
        }
    }
    
    private func setupControls(_ isInstalled: Bool? = nil) {
        let helperState = isInstalled ?? SMCHelper.shared.isInstalled
        self.helperInstalled = helperState
        
        if !self.controlState {
            self.helperView?.removeFromSuperview()
            self.controlView?.removeFromSuperview()
            self.buttonsView?.removeFromSuperview()
        } else {
            if helperState {
                self.helperView?.removeFromSuperview()
                if self.fan.maxSpeed != self.fan.minSpeed, let v = self.buttonsView {
                    self.addArrangedSubview(v)
                }
                if self.fan.mode == .forced, let v = self.controlView {
                    self.addArrangedSubview(v)
                }
            } else {
                self.buttonsView?.removeFromSuperview()
                self.controlView?.removeFromSuperview()
                if let v = self.helperView {
                    self.addArrangedSubview(v)
                }
            }
        }
        
        let h = self.arrangedSubviews.map({ $0.bounds.height }).reduce(0, +)
        self.setFrameSize(NSSize(width: self.frame.width, height: h + self.horizontalMargin))
        self.sizeCallback()
    }
    
    @objc private func changeHelperState(_ notification: Notification) {
        guard let state = notification.userInfo?["state"] as? Bool else { return }
        self.setupControls(state)
    }
    
    @objc private func recheckHelperState() {
        guard SMCHelper.shared.isInstalled != self.helperInstalled else { return }
        self.setupControls()
    }
    
    @objc private func controlCallback(_ notification: Notification) {
        guard let state = notification.userInfo?["state"] as? Bool else { return }
        self.controlState = state
        self.setupControls()
    }
}

private class ModeButtons: NSStackView {
    public var callback: (FanMode) -> Void = {_ in }
    public var turbo: () -> Void = {}
    public var off: () -> Void = {}
    
    private var fansSyncState: Bool { Store.shared.bool(key: "Sensors_fansSync", defaultValue: false) }
    
    private var modes: ModeSwitch
    
    private var offBtn: NSButton
    private var turboBtn: NSButton
    
    public init(frame: NSRect, mode: FanMode) {
        self.modes = .init(mode)
        
        self.offBtn = NSButton(image: iconFromSymbol(name: "nosign", scale: .medium), target: nil, action: #selector(offMode))
        self.turboBtn = NSButton(image: iconFromSymbol(name: "snowflake", scale: .large), target: nil, action: #selector(turboMode))
        
        super.init(frame: frame)
        
        self.orientation = .horizontal
        self.alignment = .centerY
        self.distribution = .fillProportionally
        self.spacing = 0
        self.wantsLayer = true
        self.layer?.cornerRadius = Constants.Popup.radius
        self.edgeInsets = .init(top: 0, left: Constants.Popup.margins/2, bottom: 0, right: Constants.Popup.margins/2)
        
        self.modes.autoCallback = { [weak self] in
            if let self {
                self.offBtn.state = .off
                self.turboBtn.state = .off
                self.callback(.automatic)
            }
            NotificationCenter.default.post(name: .syncFansControl, object: nil, userInfo: ["mode": "automatic"])
            NotificationCenter.default.post(name: .checkFanModes, object: nil)
        }
        self.modes.manualCallback = { [weak self] in
            if let self {
                self.offBtn.state = .off
                self.turboBtn.state = .off
                self.callback(.forced)
            }
            NotificationCenter.default.post(name: .syncFansControl, object: nil, userInfo: ["mode": "forced"])
        }
        
        self.offBtn.setButtonType(.toggle)
        self.offBtn.isBordered = false
        self.offBtn.target = self
        
        self.turboBtn.setButtonType(.toggle)
        self.turboBtn.isBordered = false
        self.turboBtn.target = self
        
        self.addArrangedSubview(modes)
        self.addArrangedSubview(self.offBtn)
        self.addArrangedSubview(self.turboBtn)
        
        NSLayoutConstraint.activate([
            self.modes.heightAnchor.constraint(equalTo: self.heightAnchor, constant: -Constants.Popup.margins),
            self.offBtn.widthAnchor.constraint(equalToConstant: 26),
            self.offBtn.heightAnchor.constraint(equalToConstant: self.frame.height),
            self.turboBtn.widthAnchor.constraint(equalToConstant: 26),
            self.turboBtn.heightAnchor.constraint(equalToConstant: self.frame.height)
        ])
        
        NotificationCenter.default.addObserver(self, selector: #selector(syncFanMode), name: .syncFansControl, object: nil)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    deinit {
        NotificationCenter.default.removeObserver(self)
    }
    
    override func updateLayer() {
        self.layer?.backgroundColor = (isDarkMode ? NSColor(red: 17/255, green: 17/255, blue: 17/255, alpha: 0.25) : NSColor(red: 245/255, green: 245/255, blue: 245/255, alpha: 1)).cgColor
    }
    
    @objc private func offMode(_ sender: NSButton) {
        if sender.state.rawValue == 0 {
            self.offBtn.state = .on
            return
        }
        
        if !Store.shared.bool(key: "Sensors_turnOffFanAlert", defaultValue: false) {
            let alert = NSAlert()
            alert.messageText = localizedString("Turn off fan")
            alert.informativeText = localizedString("You are going to turn off the fan. This is not recommended action that can damage your mac, are you sure you want to do that?")
            alert.showsSuppressionButton = true
            alert.addButton(withTitle: localizedString("Turn off"))
            alert.addButton(withTitle: localizedString("Cancel"))
            
            if alert.runModal() == .alertFirstButtonReturn {
                if let suppressionButton = alert.suppressionButton, suppressionButton.state == .on {
                    Store.shared.set(key: "Sensors_turnOffFanAlert", value: true)
                }
                self.toggleOffMode(sender)
            } else {
                self.offBtn.state = .off
            }
        } else {
            self.toggleOffMode(sender)
        }
    }
    
    private func toggleOffMode(_ sender: NSButton) {
        self.modes.change()
        self.offBtn.state = .on
        self.turboBtn.state = .off
        self.off()
        
        if sender.tag != 4 {
            NotificationCenter.default.post(name: .syncFansControl, object: nil, userInfo: ["mode": "off"])
        }
    }
    
    @objc private func turboMode(_ sender: NSButton) {
        if sender.state.rawValue == 0 {
            self.turboBtn.state = .on
            return
        }
        
        self.modes.change()
        self.offBtn.state = .off
        self.turboBtn.state = .on
        self.turbo()
        
        if sender.tag != 4 {
            NotificationCenter.default.post(name: .syncFansControl, object: nil, userInfo: ["mode": "turbo"])
        }
    }
    
    @objc private func syncFanMode(_ notification: Notification) {
        guard let mode = notification.userInfo?["mode"] as? String, self.fansSyncState else {
            return
        }
        
        if mode == "automatic" {
            self.setMode(.automatic)
        } else if mode == "forced" {
            self.setMode(.forced)
        } else if mode == "off" {
            let btn = NSButton()
            btn.state = .on
            btn.tag = 4
            self.offMode(btn)
        } else if mode == "turbo" {
            let btn = NSButton()
            btn.state = .on
            btn.tag = 4
            self.turboMode(btn)
        }
    }
    
    // Updates the buttons only; the caller already talked to the helper.
    public func show(_ mode: FanMode) {
        self.modes.change(auto: mode.isAutomatic, manual: !mode.isAutomatic)
        self.offBtn.state = .off
        self.turboBtn.state = .off
    }
    
    public func setMode(_ mode: FanMode) {
        if mode.isAutomatic {
            self.modes.change(auto: true)
            self.offBtn.state = .off
            self.turboBtn.state = .off
            self.callback(.automatic)
        } else if mode == .forced {
            self.modes.change(manual: true)
            self.offBtn.state = .off
            self.turboBtn.state = .off
            self.callback(.forced)
        }
    }
}

private class ModeSwitch: NSStackView {
    public var autoCallback: (() -> Void)?
    public var manualCallback: (() -> Void)?
    
    private var autoBtn: NSButton = {
        let button: NSButton = NSButton(title: localizedString("Automatic"), target: nil, action: #selector(autoMode))
        button.setButtonType(.toggle)
        button.isBordered = false
        button.wantsLayer = true
        button.layer?.cornerRadius = Constants.Popup.radius
        button.layer?.backgroundColor = NSColor.clear.cgColor
        button.attributedTitle = NSAttributedString(string: localizedString("Automatic"), attributes: [
            .foregroundColor: NSColor.secondaryLabelColor,
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold)
        ])
        return button
    }()
    
    private var manualBtn: NSButton = {
        let button: NSButton = NSButton(title: localizedString("Manual"), target: nil, action: #selector(manualMode))
        button.setButtonType(.toggle)
        button.isBordered = false
        button.wantsLayer = true
        button.layer?.cornerRadius = Constants.Popup.radius
        button.layer?.backgroundColor = NSColor.clear.cgColor
        button.attributedTitle = NSAttributedString(string: localizedString("Manual"), attributes: [
            .foregroundColor: NSColor.secondaryLabelColor,
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold)
        ])
        return button
    }()
    
    private var selectedColor: CGColor {
        (isDarkMode ? NSColor(red: 95/255, green: 95/255, blue: 95/255, alpha: 1) : .textBackgroundColor).cgColor
    }
    
    init(_ mode: FanMode) {
        super.init(frame: .zero)
        
        self.orientation = .horizontal
        self.alignment = .centerY
        self.distribution = .fillEqually
        self.wantsLayer = true
        self.layer?.cornerRadius = Constants.Popup.radius
        self.spacing = 0
        self.edgeInsets = .init(top: 2, left: 2, bottom: 2, right: 2)
        
        self.autoBtn.target = self
        self.autoBtn.state = mode.isAutomatic ? .on : .off
        self.autoBtn.layer?.backgroundColor = mode.isAutomatic ? self.selectedColor : NSColor.clear.cgColor
        
        self.manualBtn.target = self
        self.manualBtn.state = mode == .forced ? .on : .off
        self.manualBtn.layer?.backgroundColor = mode == .forced ? self.selectedColor : NSColor.clear.cgColor
        
        self.addArrangedSubview(self.autoBtn)
        self.addArrangedSubview(self.manualBtn)
        
        NSLayoutConstraint.activate([
            self.autoBtn.heightAnchor.constraint(equalTo: self.heightAnchor, constant: -4),
            self.manualBtn.heightAnchor.constraint(equalTo: self.heightAnchor, constant: -4)
        ])
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func updateLayer() {
        self.layer?.backgroundColor = (isDarkMode ? NSColor(red: 17/255, green: 17/255, blue: 17/255, alpha: 0.25) : NSColor(red: 225/255, green: 225/255, blue: 225/255, alpha: 1)).cgColor
        self.autoBtn.layer?.backgroundColor = self.autoBtn.state == .on ? self.selectedColor : NSColor.clear.cgColor
        self.manualBtn.layer?.backgroundColor = self.manualBtn.state == .on ? self.selectedColor : NSColor.clear.cgColor
    }
    
    public func change(auto: Bool = false, manual: Bool = false) {
        self.autoBtn.state = auto ? .on : .off
        self.manualBtn.state = manual ? .on : .off
        
        self.autoBtn.layer?.backgroundColor = auto ? self.selectedColor : NSColor.clear.cgColor
        self.manualBtn.layer?.backgroundColor = manual ? self.selectedColor : NSColor.clear.cgColor
    }
    
    @objc private func autoMode() {
        self.autoBtn.state = .on
        self.manualBtn.state = .off
        
        self.autoBtn.layer?.backgroundColor = self.selectedColor
        self.manualBtn.layer?.backgroundColor = NSColor.clear.cgColor
        
        self.autoCallback?()
    }
    
    @objc private func manualMode() {
        self.autoBtn.state = .off
        self.manualBtn.state = .on
        
        self.autoBtn.layer?.backgroundColor = NSColor.clear.cgColor
        self.manualBtn.layer?.backgroundColor = self.selectedColor
        
        self.manualCallback?()
    }
}

// What the preset menu shows when no preset is active.
private enum PresetIndicator {
    case manual, protection
    
    var title: String {
        self == .manual ? "Manual" : "Protección térmica"
    }
    
    var tip: String {
        switch self {
        case .manual:
            return "Moviste un ventilador a mano (o el último preset no se aplicó). Elige un preset para volver a uno."
        case .protection:
            return "CPU o GPU pasó de \(FanStore.guardLimit) °C por 10 s: ventiladores al máximo. Vuelven a tu preset al enfriarse; elegir un preset la anula."
        }
    }
}

extension Popup: NSPopoverDelegate {
    func popoverDidClose(_ notification: Notification) {
        guard (notification.object as? NSPopover) === self.curvePopover else { return }
        self.curvePopover = nil // releases the chart until it opens again
        self.curveClosedAt = Date()
        self.curveButton?.currentState = false
    }
}

// Pop-up that always opens its menu below the button. The standard one lines the checked item
// up with the button, so with the last preset checked the whole menu opens upwards.
private class DropDownPopUpButton: NSPopUpButton {
    override func mouseDown(with event: NSEvent) {
        guard self.isEnabled, let menu = self.menu else { return }
        menu.items.forEach {
            $0.target = self
            $0.action = #selector(self.pick(_:))
        }
        let below = self.isFlipped ? self.bounds.maxY + 3 : self.bounds.minY - 3
        menu.minimumWidth = self.bounds.width
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: below), in: self)
    }
    
    @objc private func pick(_ item: NSMenuItem) {
        self.select(item)
        self.sendAction(self.action, to: self.target)
    }
}
