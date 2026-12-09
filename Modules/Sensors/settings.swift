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
    
    private var presets: [FanPreset] = FanStore.presets
    private var presetsStale: Bool = false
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
        
        // Same order as the popup menu: click a row to edit it, drag its handle to reorder.
        let list = PresetOrderList(names: manual.map { $0.name }, selected: self.editingPreset)
        list.onSelect = { [weak self] name in
            self?.editingPreset = name
            self?.presetsEditor()
        }
        list.onMove = { [weak self] from, to in
            guard let self else { return }
            // The list skips Automático, which is always first in the stored presets. The list
            // already moved its row with an animation: rebuilding here would cut it short.
            self.savePresets(FanPresets.move(from: from + 1, to: to + 1, in: self.presets), rebuild: false)
        }
        let controls = NSStackView(views: [
            NSButton(title: "Nuevo", target: self, action: #selector(self.newPreset)),
            NSButton(title: "Borrar", target: self, action: #selector(self.deletePreset))
        ])
        controls.spacing = 4
        
        var rows: [NSView] = [list, PreferencesRow("Editar", component: controls)]
        if let preset = manual.first(where: { $0.name == self.editingPreset }) {
            let nameField = NSTextField(string: preset.name)
            nameField.widthAnchor.constraint(equalToConstant: 160).isActive = true
            nameField.cell?.sendsActionOnEndEditing = true
            nameField.target = self
            nameField.action = #selector(self.renamePreset)
            rows.append(PreferencesRow("Nombre", component: nameField))
            if preset.curve != nil {
                // One editor per curve: two of them would contradict each other.
                let note = NSTextField(labelWithString: "Esta curva se edita en la gráfica del popup (ícono a la izquierda de Ventiladores).")
                note.font = NSFont.systemFont(ofSize: 11)
                note.textColor = .secondaryLabelColor
                rows.append(PreferencesRow("Curva", component: note))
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
    
    // Sliders update their label while dragging and save once, on release, without rebuilding the section.
    private var sliderReleased: Bool {
        NSApp.currentEvent?.type != .leftMouseDragged
    }
    
    private func sliderLabel(_ slider: NSSlider) -> NSTextField? {
        (slider.superview as? NSStackView)?.arrangedSubviews.last as? NSTextField
    }
    
    private func savePresets(_ presets: [FanPreset], rebuild: Bool = true, renamed: (from: String, to: String)? = nil) {
        self.presets = presets
        FanStore.presets = presets
        let info = renamed.map { ["from": $0.from, "to": $0.to] }
        NotificationCenter.default.post(name: .fanPresetsChanged, object: self, userInfo: info)
        if rebuild {
            self.presetsEditor()
        }
    }
    
    // The curve chart in the popup also edits presets: reload so this editor does not save stale ones.
    // Rebuilt now only while this view is in a window; otherwise when it is shown again.
    @objc private func presetsChangedElsewhere(_ notification: Notification) {
        guard (notification.object as AnyObject?) !== self else { return }
        self.presets = FanStore.presets
        if self.window != nil {
            self.presetsEditor()
        } else {
            self.presetsStale = true
        }
    }
    
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard self.window != nil, self.presetsStale else { return }
        self.presetsStale = false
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

// Presets in menu order. Click a row to edit it; drag any row (or Option + up/down arrow) to
// reorder: the row follows the pointer inside the box and the others slide out of its way.
// Automático is not listed: it is always first.
private class PresetOrderList: NSView {
    var onSelect: ((String) -> Void)?
    var onMove: ((Int, Int) -> Void)?
    
    private var selected: String
    private var rows: [PresetOrderRow] = [] // in display order
    private static let rowHeight: CGFloat = 28
    private static let padding: CGFloat = 4
    
    // Drag state: the row under the pointer, where it was grabbed, and its slot right now.
    private var pressed: Int? = nil
    private var grab: CGFloat = 0
    private var start: NSPoint = .zero
    private var dragging: Bool = false
    private var slot: Int = 0
    
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    
    init(names: [String], selected: String) {
        self.selected = selected
        super.init(frame: .zero)
        self.rows = names.map { PresetOrderRow(name: $0) }
        self.rows.forEach { self.addSubview($0) }
        self.heightAnchor.constraint(equalToConstant: CGFloat(names.count) * Self.rowHeight + Self.padding * 2).isActive = true
        self.setAccessibilityElement(true)
        self.setAccessibilityRole(.list)
        self.setAccessibilityLabel("Orden de los presets. Flechas para elegir, Opción y flechas para mover.")
        self.refresh()
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    private func frame(for slot: Int) -> NSRect {
        NSRect(x: 0, y: Self.padding + CGFloat(slot) * Self.rowHeight, width: self.bounds.width, height: Self.rowHeight)
    }
    
    override func layout() {
        super.layout()
        guard !self.dragging else { return }
        self.rows.enumerated().forEach { $1.frame = self.frame(for: $0) }
    }
    
    private func refresh() {
        self.rows.forEach { $0.isSelected = $0.name == self.selected }
        self.setAccessibilityValue(self.selected)
    }
    
    private func index(at point: NSPoint) -> Int? {
        let i = Int(floor((point.y - Self.padding) / Self.rowHeight))
        return self.rows.indices.contains(i) ? i : nil
    }
    
    // MARK: - Mouse
    
    override func mouseDown(with event: NSEvent) {
        self.window?.makeFirstResponder(self)
        let point = self.convert(event.locationInWindow, from: nil)
        guard let index = self.index(at: point) else { return }
        self.pressed = index
        self.start = point
        self.grab = point.y - self.rows[index].frame.minY
        self.slot = index
    }
    
    override func mouseDragged(with event: NSEvent) {
        guard let from = self.pressed else { return }
        let point = self.convert(event.locationInWindow, from: nil)
        if !self.dragging {
            guard abs(point.y - self.start.y) > 3 else { return }
            self.dragging = true
            self.rows[from].isLifted = true
            self.addSubview(self.rows[from], positioned: .above, relativeTo: nil)
            NSCursor.closedHand.push()
        }
        // The row stays inside the box: it never leaves the list or overlaps the edges.
        let top = self.frame(for: 0).minY
        let bottom = self.frame(for: self.rows.count - 1).minY
        let y = Swift.min(bottom, Swift.max(top, point.y - self.grab))
        self.rows[from].setFrameOrigin(NSPoint(x: 0, y: y))
        
        let slot = Swift.min(self.rows.count - 1, Swift.max(0, Int(((y - top) / Self.rowHeight).rounded())))
        guard slot != self.slot else { return }
        self.slot = slot
        // Every other row slides to where it would be with the dragged one at `slot`.
        var order = Array(self.rows.indices)
        order.remove(at: from)
        order.insert(from, at: slot)
        Self.slide {
            for (position, index) in order.enumerated() where index != from {
                self.rows[index].animator().setFrameOrigin(self.frame(for: position).origin)
            }
        }
    }
    
    override func mouseUp(with event: NSEvent) {
        defer { self.pressed = nil }
        guard let from = self.pressed else { return }
        guard self.dragging else {
            self.choose(self.rows[from].name)
            return
        }
        self.dragging = false
        NSCursor.pop()
        let to = self.slot
        self.rows[from].isLifted = false
        self.rows.insert(self.rows.remove(at: from), at: to)
        Self.slide {
            self.rows.enumerated().forEach { $1.animator().setFrameOrigin(self.frame(for: $0).origin) }
        }
        if to != from {
            self.commitMove(from: from, to: to)
        }
    }
    
    // Short strong ease-out: rows make room right away and settle softly.
    private static func slide(_ changes: () -> Void) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
            changes()
        }
    }
    
    private func choose(_ name: String) {
        guard name != self.selected else { return }
        self.selected = name
        self.refresh()
        // Deferred: the editor is rebuilt, and this list with it.
        DispatchQueue.main.async { [weak self] in self?.onSelect?(name) }
    }
    
    private func commitMove(from: Int, to: Int) {
        self.onMove?(from, to)
    }
    
    // MARK: - Keyboard
    
    override func keyDown(with event: NSEvent) {
        guard event.keyCode == 125 || event.keyCode == 126,
              let current = self.rows.firstIndex(where: { $0.name == self.selected }) else {
            super.keyDown(with: event)
            return
        }
        let target = current + (event.keyCode == 125 ? 1 : -1)
        guard self.rows.indices.contains(target) else { return }
        if event.modifierFlags.contains(.option) {
            self.rows.insert(self.rows.remove(at: current), at: target)
            self.rows.enumerated().forEach { $1.frame = self.frame(for: $0) }
            self.commitMove(from: current, to: target)
        } else {
            self.choose(self.rows[target].name)
        }
    }
}

// One row: name on the left, drag handle on the right; accent fill when selected, lifted while dragged.
private class PresetOrderRow: NSView {
    let name: String
    private let label: NSTextField
    private let handle: NSImageView
    
    var isSelected: Bool = false { didSet { self.restyle() } }
    var isLifted: Bool = false { didSet { self.restyle() } }
    
    init(name: String) {
        self.name = name
        self.label = NSTextField(labelWithString: name)
        self.handle = NSImageView(image: NSImage(systemSymbolName: "line.3.horizontal", accessibilityDescription: nil) ?? NSImage())
        super.init(frame: .zero)
        self.wantsLayer = true
        self.layer?.cornerRadius = 6
        self.label.font = NSFont.systemFont(ofSize: 13)
        self.label.lineBreakMode = .byTruncatingTail
        self.handle.toolTip = "Arrastra para reordenar"
        [self.label, self.handle].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            self.addSubview($0)
        }
        self.label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            self.label.leadingAnchor.constraint(equalTo: self.leadingAnchor, constant: 10),
            self.label.centerYAnchor.constraint(equalTo: self.centerYAnchor),
            self.handle.leadingAnchor.constraint(greaterThanOrEqualTo: self.label.trailingAnchor, constant: 8),
            self.handle.trailingAnchor.constraint(equalTo: self.trailingAnchor, constant: -10),
            self.handle.centerYAnchor.constraint(equalTo: self.centerYAnchor)
        ])
        self.setAccessibilityElement(true)
        self.setAccessibilityRole(.staticText)
        self.setAccessibilityLabel(name)
        self.restyle()
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func resetCursorRects() {
        self.addCursorRect(self.bounds, cursor: .openHand)
    }
    
    // A click lands on the list, which handles selection and dragging for every row.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        self.restyle()
    }
    
    private func restyle() {
        let fill: NSColor = self.isSelected ? .controlAccentColor : (self.isLifted ? .controlBackgroundColor : .clear)
        self.effectiveAppearance.performAsCurrentDrawingAppearance {
            self.layer?.backgroundColor = fill.cgColor
        }
        self.label.textColor = self.isSelected ? .white : .labelColor
        self.handle.contentTintColor = self.isSelected ? .white : .tertiaryLabelColor
        self.layer?.shadowOpacity = self.isLifted ? 0.18 : 0
        self.layer?.shadowRadius = 6
        self.layer?.shadowOffset = NSSize(width: 0, height: -2)
    }
}
