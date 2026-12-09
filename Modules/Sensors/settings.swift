//
//  settings.swift
//  Sensors
//
//  Created by Serhiy Mytrovtsiy on 23/06/2020.
//  Using Swift 5.0.
//  Running on macOS 10.15.
//
//  Copyright © 2020 Serhiy Mytrovtsiy. All rights reserved.
//

import Cocoa
import Kit

internal class Settings: NSStackView, Settings_v {
    private var updateIntervalValue: Int = 3
    private var hidState: Bool
    private var fanSpeedState: Bool = false
    private var fansSyncState: Bool = false
    private var unknownSensorsState: Bool = false
    private var fanValueState: FanValue = .percentage
    private var widgets: [widget_t] = []
    
    public var callback: (() -> Void) = {}
    public var HIDcallback: (() -> Void) = {}
    public var unknownCallback: (() -> Void) = {}
    public var setInterval: ((_ value: Int) -> Void) = {_ in }
    public var selectedHandler: (String) -> Void = {_ in }
    
    private let title: String
    private var list: [Sensor_p] = []
    private var sensorsPrefs: PreferencesSection?
    private var selectedSensor: String = "Average System Total"
    
    private var presets: [FanPreset] = FanPresets.decode(Store.shared.data(key: "fan_presets"))
    private var editingPreset: String = ""
    private var presetsSection: PreferencesSection? = nil
    private var fanPercentSliders: [NSSlider] = []
    
    public init(_ module: ModuleType) {
        self.title = module.stringValue
        self.hidState = SystemKit.shared.device.platform == .m1 ? true : false
        
        super.init(frame: NSRect.zero)
        self.orientation = .vertical
        self.spacing = Constants.Settings.margin
        
        self.updateIntervalValue = Store.shared.int(key: "\(self.title)_updateInterval", defaultValue: self.updateIntervalValue)
        self.hidState = Store.shared.bool(key: "\(self.title)_hid", defaultValue: self.hidState)
        self.fanSpeedState = Store.shared.bool(key: "\(self.title)_speed", defaultValue: self.fanSpeedState)
        self.fansSyncState = Store.shared.bool(key: "\(self.title)_fansSync", defaultValue: self.fansSyncState)
        self.unknownSensorsState = Store.shared.bool(key: "\(self.title)_unknown", defaultValue: self.unknownSensorsState)
        self.fanValueState = FanValue(rawValue: Store.shared.string(key: "\(self.title)_fanValue", defaultValue: self.fanValueState.rawValue)) ?? .percentage
        self.selectedSensor = Store.shared.string(key: "\(self.title)_sensor", defaultValue: self.selectedSensor)
        NotificationCenter.default.addObserver(self, selector: #selector(self.presetsChangedElsewhere(_:)), name: .fanPresetsChanged, object: nil)
        
        self.addArrangedSubview(PreferencesSection([
            PreferencesRow(localizedString("Update interval"), component: selectView(
                action: #selector(self.changeUpdateInterval),
                items: ReaderUpdateIntervals,
                selected: "\(self.updateIntervalValue)"
            ))
        ]))
        
        self.addArrangedSubview(PreferencesSection([
            PreferencesRow(localizedString("Fan value"), component: selectView(
                action: #selector(self.toggleFanValue),
                items: FanValues,
                selected: self.fanValueState.rawValue
            )),
            PreferencesRow(localizedString("Save the fan speed"), component: switchView(
                action: #selector(self.toggleSpeedState),
                state: self.fanSpeedState
            )),
            PreferencesRow(localizedString("Synchronize fan's control"), component: switchView(
                action: #selector(self.toggleFansSync),
                state: self.fansSyncState
            ))
        ]))
        
        var sensorsRows: [PreferencesRow] = [
            PreferencesRow(localizedString("Show unknown sensors"), component: switchView(
                action: #selector(self.toggleuUnknownSensors),
                state: self.unknownSensorsState
            ))
        ]
        if isARM {
            sensorsRows.append(PreferencesRow(localizedString("HID sensors"), component: switchView(
                action: #selector(self.toggleHID),
                state: self.hidState
            )))
        }
        sensorsRows.append(PreferencesRow(localizedString("Sensor to show"), id: "active_sensor", component: selectView(
            action: #selector(self.handleSelection),
            items: [],
            selected: self.selectedSensor)
        ))
        let sensorsPrefs = PreferencesSection(sensorsRows)
        self.sensorsPrefs = sensorsPrefs
        self.addArrangedSubview(sensorsPrefs)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    public func load(widgets: [widget_t]) {
        self.widgets = widgets
        var sensors = self.list
        guard !sensors.isEmpty else {
            return
        }
        if !self.unknownSensorsState {
            sensors = sensors.filter({ $0.group != .unknown })
        }
        
        self.subviews.filter({ $0.identifier == NSUserInterfaceItemIdentifier("sensor") }).forEach { v in
            v.removeFromSuperview()
        }
        
        var types: [SensorType] = []
        sensors.forEach { (s: Sensor_p) in
            if !types.contains(s.type) {
                types.append(s.type)
            }
        }
        
        var buttonList: [KeyValue_t] = []
        types.forEach { (typ: SensorType) in
            let section = PreferencesSection(title: localizedString(typ.rawValue))
            section.identifier = NSUserInterfaceItemIdentifier("sensor")
            
            let filtered = sensors.filter{ $0.type == typ }
            var groups: [SensorGroup] = []
            filtered.forEach { (s: Sensor_p) in
                if !groups.contains(s.group) {
                    groups.append(s.group)
                }
            }
            groups.forEach { (group: SensorGroup) in
                filtered.filter{ $0.group == group }.forEach { (s: Sensor_p) in
                    let btn = switchView(
                        action: #selector(self.toggleSensor),
                        state: s.state
                    )
                    btn.identifier = NSUserInterfaceItemIdentifier(rawValue: s.key)
                    section.add(PreferencesRow(localizedString(s.name), component: btn))
                    buttonList.append(KeyValue_t(key: s.key, value: "\(localizedString(typ.rawValue)) - \(s.name)"))
                }
            }
            
            self.addArrangedSubview(section)
        }
        
        if let row = self.sensorsPrefs?.findRow("active_sensor") {
            self.sensorsPrefs?.setRowVisibility(row, newState: widgets.contains(where: { $0 == .mini }))
            row.replaceComponent(with: selectView(
                action: #selector(self.handleSelection),
                items: buttonList,
                selected: self.selectedSensor
            ))
        }
    }
    
    public func setList(_ list: [Sensor_p]?) {
        guard let list else { return }
        self.list = self.unknownSensorsState ? list : list.filter({ $0.group != .unknown })
        self.load(widgets: self.widgets)
        self.presetsEditor()
    }
    
    // MARK: - Presets editor
    
    private var editableFans: [Fan] {
        self.list.compactMap({ $0 as? Fan }).filter({ !$0.isComputed && $0.maxSpeed != $0.minSpeed })
    }
    
    // Rebuilt after every edit; "Automático" is never listed, so it cannot be renamed or deleted.
    private func presetsEditor() {
        let previous = self.presetsSection
        let fans = self.editableFans
        guard !fans.isEmpty else {
            previous?.removeFromSuperview()
            return
        }
        let manual = self.presets.filter({ !$0.isAutomatic })
        if !manual.contains(where: { $0.name == self.editingPreset }) {
            self.editingPreset = manual.first?.name ?? ""
        }
        
        let picker = NSPopUpButton(frame: .zero, pullsDown: false)
        manual.forEach { picker.addItem(withTitle: $0.name) }
        picker.selectItem(withTitle: self.editingPreset)
        picker.target = self
        picker.action = #selector(self.selectEditingPreset)
        let controls = NSStackView(views: [
            picker,
            NSButton(title: "Nuevo", target: self, action: #selector(self.newPreset)),
            NSButton(title: "Borrar", target: self, action: #selector(self.deletePreset))
        ])
        controls.spacing = 4
        
        var rows: [NSView] = [PreferencesRow("Editar", component: controls)]
        if let preset = manual.first(where: { $0.name == self.editingPreset }) {
            let nameField = NSTextField(string: preset.name)
            nameField.widthAnchor.constraint(equalToConstant: 160).isActive = true
            nameField.cell?.sendsActionOnEndEditing = true
            nameField.target = self
            nameField.action = #selector(self.renamePreset)
            rows.append(PreferencesRow("Nombre", component: nameField))
            if let curve = preset.curve {
                rows.append(PreferencesRow("Mínimo hasta (°C)", component: self.curveSlider(curve.start, tag: 0)))
                rows.append(PreferencesRow("Máximo desde (°C)", component: self.curveSlider(curve.max, tag: 1)))
            } else {
                rows.append(PreferencesRow("Todos los ventiladores", component: self.percentSlider(preset.percent, fanId: -1)))
                self.fanPercentSliders = []
                fans.forEach { fan in
                    rows.append(PreferencesRow(fan.name, component: self.percentSlider(preset.percent(for: fan.id), fanId: fan.id)))
                }
            }
        }
        
        let section = PreferencesSection(title: "Presets", rows)
        if let previous, let index = self.arrangedSubviews.firstIndex(of: previous) {
            previous.removeFromSuperview()
            self.insertArrangedSubview(section, at: index)
        } else {
            self.insertArrangedSubview(section, at: Swift.min(2, self.arrangedSubviews.count))
        }
        self.presetsSection = section
    }
    
    private func percentSlider(_ value: Int, fanId: Int) -> NSView {
        let slider = NSSlider(value: Double(value), minValue: 0, maxValue: 100, target: self, action: #selector(self.changePercent))
        slider.tag = fanId
        slider.isContinuous = true
        slider.widthAnchor.constraint(equalToConstant: 130).isActive = true
        if fanId >= 0 {
            self.fanPercentSliders.append(slider)
        }
        let label = NSTextField(labelWithString: "\(value)%")
        label.widthAnchor.constraint(equalToConstant: 40).isActive = true
        let view = NSStackView(views: [slider, label])
        view.spacing = 4
        return view
    }
    
    private func curveSlider(_ value: Double, tag: Int) -> NSView {
        let slider = NSSlider(value: value, minValue: FanPresets.chartRange.lowerBound, maxValue: FanPresets.chartRange.upperBound, target: self, action: #selector(self.changeCurve))
        slider.tag = tag
        slider.isContinuous = true
        slider.widthAnchor.constraint(equalToConstant: 130).isActive = true
        let label = NSTextField(labelWithString: "\(Int(value)) °C")
        label.widthAnchor.constraint(equalToConstant: 40).isActive = true
        let view = NSStackView(views: [slider, label])
        view.spacing = 4
        return view
    }
    
    // Sliders update their label while dragging and save once, on release, without rebuilding the section.
    private var sliderReleased: Bool {
        NSApp.currentEvent?.type != .leftMouseDragged
    }
    
    private func sliderLabel(_ slider: NSSlider) -> NSTextField? {
        (slider.superview as? NSStackView)?.arrangedSubviews.last as? NSTextField
    }
    
    @objc private func changeCurve(_ sender: NSSlider) {
        guard let current = self.presets.first(where: { $0.name == self.editingPreset })?.curve else { return }
        let value = sender.doubleValue.rounded()
        let curve = sender.tag == 0 ? FanPresets.moveCurve(current, start: value) : FanPresets.moveCurve(current, max: value)
        let shown = sender.tag == 0 ? curve.start : curve.max
        sender.doubleValue = shown
        self.sliderLabel(sender)?.stringValue = "\(Int(shown)) °C"
        guard self.sliderReleased else { return }
        self.savePresets(FanPresets.setCurve(curve, of: self.editingPreset, in: self.presets), rebuild: false)
    }
    
    private func savePresets(_ presets: [FanPreset], rebuild: Bool = true, renamed: (from: String, to: String)? = nil) {
        self.presets = presets
        if let data = FanPresets.encode(presets) {
            Store.shared.set(key: "fan_presets", value: data)
        }
        let info = renamed.map { ["from": $0.from, "to": $0.to] }
        NotificationCenter.default.post(name: .fanPresetsChanged, object: self, userInfo: info)
        if rebuild {
            self.presetsEditor()
        }
    }
    
    // The curve chart in the popup also edits presets: reload so this editor does not save stale ones.
    @objc private func presetsChangedElsewhere(_ notification: Notification) {
        guard (notification.object as AnyObject?) !== self else { return }
        self.presets = FanPresets.decode(Store.shared.data(key: "fan_presets"))
        self.presetsEditor()
    }
    
    @objc private func selectEditingPreset(_ sender: NSPopUpButton) {
        guard let name = sender.titleOfSelectedItem else { return }
        self.editingPreset = name
        self.presetsEditor()
    }
    
    @objc private func newPreset() {
        let presets = FanPresets.add("Nuevo preset", to: self.presets)
        self.editingPreset = presets.last?.name ?? ""
        self.savePresets(presets)
    }
    
    @objc private func deletePreset() {
        guard !self.editingPreset.isEmpty, self.editingPreset != FanPresets.automaticName else { return }
        let alert = NSAlert()
        alert.messageText = "¿Borrar el preset \(self.editingPreset)?"
        alert.addButton(withTitle: "Borrar")
        alert.addButton(withTitle: localizedString("Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        self.savePresets(FanPresets.remove(self.editingPreset, from: self.presets))
    }
    
    @objc private func renamePreset(_ sender: NSTextField) {
        let presets = FanPresets.rename(self.editingPreset, to: sender.stringValue, in: self.presets)
        guard presets != self.presets else {
            if sender.stringValue != self.editingPreset {
                NSSound.beep()
                sender.stringValue = self.editingPreset
            }
            return
        }
        let from = self.editingPreset
        self.editingPreset = sender.stringValue.trimmingCharacters(in: .whitespaces)
        self.savePresets(presets, renamed: (from, self.editingPreset))
    }
    
    @objc private func changePercent(_ sender: NSSlider) {
        let value = Int(sender.doubleValue.rounded())
        self.sliderLabel(sender)?.stringValue = "\(value)%"
        if sender.tag < 0 {
            // The base percent drops per-fan adjustments, so every fan slider follows it.
            self.fanPercentSliders.forEach { slider in
                slider.doubleValue = Double(value)
                self.sliderLabel(slider)?.stringValue = "\(value)%"
            }
        }
        guard self.sliderReleased else { return }
        let presets = sender.tag < 0
            ? FanPresets.setPercent(value, of: self.editingPreset, in: self.presets)
            : FanPresets.setPercent(value, fanId: sender.tag, of: self.editingPreset, in: self.presets)
        self.savePresets(presets, rebuild: false)
    }
    
    @objc private func toggleSensor(_ sender: NSControl) {
        guard let id = sender.identifier else { return }
        Store.shared.set(key: "sensor_\(id.rawValue)", value: controlState(sender))
        self.callback()
    }
    @objc private func changeUpdateInterval(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String, let value = Int(key) else { return }
        self.updateIntervalValue = value
        Store.shared.set(key: "\(self.title)_updateInterval", value: value)
        self.setInterval(value)
    }
    @objc private func toggleSpeedState(_ sender: NSControl) {
        self.fanSpeedState = controlState(sender)
        Store.shared.set(key: "\(self.title)_speed", value: self.fanSpeedState)
        self.callback()
    }
    @objc private func toggleHID(_ sender: NSControl) {
        self.hidState = controlState(sender)
        Store.shared.set(key: "\(self.title)_hid", value: self.hidState)
        self.HIDcallback()
    }
    @objc private func toggleFansSync(_ sender: NSControl) {
        self.fansSyncState = controlState(sender)
        Store.shared.set(key: "\(self.title)_fansSync", value: self.fansSyncState)
    }
    @objc private func toggleuUnknownSensors(_ sender: NSControl) {
        self.unknownSensorsState = controlState(sender)
        Store.shared.set(key: "\(self.title)_unknown", value: self.unknownSensorsState)
        self.unknownCallback()
    }
    @objc private func toggleFanValue(_ sender: NSMenuItem) {
        if let key = sender.representedObject as? String, let value = FanValue(rawValue: key) {
            self.fanValueState = value
            Store.shared.set(key: "\(self.title)_fanValue", value: self.fanValueState.rawValue)
            self.callback()
        }
    }
    @objc private func handleSelection(_ sender: NSPopUpButton) {
        guard let item = sender.selectedItem, let id = item.representedObject as? String else { return }
        self.selectedSensor = id
        Store.shared.set(key: "\(self.title)_sensor", value: self.selectedSensor)
        self.selectedHandler(self.selectedSensor)
    }
}
