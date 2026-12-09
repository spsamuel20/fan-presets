//
//  curveEditor.swift
//  Sensors
//
//  Chart opened from the fans separator, Lightroom style: click the curve to add a
//  point, drag a point to move it, drag it out of the chart (or press Delete) to remove
//  it. The red line is the thermal-guard limit on the same temperature axis.
//

import Cocoa
import Kit

internal class CurveEditorView: NSView {
    // nil when no preset has a curve: only the guard line can be moved.
    internal static let size = NSSize(width: 332, height: 188)
    
    internal var curve: FanCurve? {
        didSet {
            self.edited()
            self.onPointsChanged?(self.curve?.points.count ?? 0)
        }
    }
    internal var limit: Int = FanPresets.defaultGuardLimit { didSet { self.edited() } }
    // Live readings, every 1-3 s: redraw only when they really change.
    internal var hottest: Double? { didSet { if hottest != oldValue { self.needsDisplay = true } } }
    // Where the fans really are now (fastest fan, 0...100), in any mode, automatic included.
    internal var fanPercent: Double? { didSet { if fanPercent != oldValue { self.needsDisplay = true } } }
    // Called once per edit: on mouse release or on each key press.
    internal var onChange: ((FanCurve?, Int) -> Void)?
    internal var onPointsChanged: ((Int) -> Void)?

    private static let samples = stride(from: 30.0, through: 100, by: 0.5).map { $0 }
    
    private enum Handle: Equatable {
        case point(Int), limit
    }
    private var dragging: Handle? = nil
    private var hovered: Handle? = nil
    private var removing: Bool = false // a point dragged out of the chart is removed on release
    // Keyboard and VoiceOver move this one: Tab switches, arrows move it, Delete removes a point.
    private var focused: Handle = .limit { didSet { self.edited() } }
    private var showsFocus: Bool = false // only after a key press, never on mouse use
    // Left room for the % labels, right room for half of "100°", top for the guard tag.
    private let inset = NSEdgeInsets(top: 26, left: 30, bottom: 20, right: 12)

    private var plot: NSRect {
        NSRect(
            x: self.inset.left,
            y: self.inset.bottom,
            width: self.bounds.width - self.inset.left - self.inset.right,
            height: self.bounds.height - self.inset.top - self.inset.bottom
        )
    }

    private func x(_ temperature: Double) -> CGFloat {
        self.plot.minX + CGFloat(FanPresets.chartFraction(temperature)) * self.plot.width
    }

    private func y(_ percent: Double) -> CGFloat {
        self.plot.minY + CGFloat(percent) / 100 * self.plot.height
    }

    private func temperature(_ x: CGFloat) -> Double {
        FanPresets.chartTemperature(Double((x - self.plot.minX) / self.plot.width))
    }

    private func percent(_ y: CGFloat) -> Double {
        Double((y - self.plot.minY) / self.plot.height * 100).rounded()
    }

    private func center(_ point: CurvePoint) -> NSPoint {
        NSPoint(x: self.x(point.temperature), y: self.y(point.percent))
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        self.trackingAreas.forEach { self.removeTrackingArea($0) }
        self.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        let plot = self.plot

        // Grid: every 10 °C and every 25 %, quiet enough to read the curve over it.
        for t in stride(from: 30.0, through: 100, by: 10) {
            self.line(from: NSPoint(x: self.x(t), y: plot.minY), to: NSPoint(x: self.x(t), y: plot.maxY), color: .separatorColor, width: 0.5)
            if t > 30 {
                self.text("\(Int(t))°", at: NSPoint(x: self.x(t), y: plot.minY - 16), align: .center)
            }
        }
        for p in stride(from: 0.0, through: 100, by: 25) {
            self.line(from: NSPoint(x: plot.minX, y: self.y(p)), to: NSPoint(x: plot.maxX, y: self.y(p)), color: .separatorColor, width: 0.5)
            if Int(p) % 50 == 0 {
                self.text("\(Int(p))%", at: NSPoint(x: plot.minX - 6, y: self.y(p) - 6), align: .right)
            }
        }

        // Thermal guard: right of the line the fans go to maximum (after 10 s there).
        let limitX = self.x(Double(self.limit))
        NSColor.systemRed.withAlphaComponent(0.07).setFill()
        NSRect(x: limitX, y: plot.minY, width: plot.maxX - limitX, height: plot.height).fill()
        let limitActive = self.dragging == .limit || self.hovered == .limit
        self.line(from: NSPoint(x: limitX, y: plot.minY), to: NSPoint(x: limitX, y: plot.maxY), color: .systemRed, width: limitActive ? 2.5 : 1.5)
        let tag = self.limitTag()
        NSColor.systemRed.withAlphaComponent(limitActive ? 1 : 0.9).setFill()
        NSBezierPath(roundedRect: tag, xRadius: tag.height / 2, yRadius: tag.height / 2).fill()
        self.text(self.limitLabel, at: NSPoint(x: tag.midX, y: tag.minY + 3), align: .center, color: .white, weight: .semibold)

        // Curve: smooth through every point, sampled every half degree in one pass.
        if let curve = self.curve {
            let path = NSBezierPath()
            let values = FanPresets.curveValues(curve, temperatures: Self.samples)
            path.move(to: NSPoint(x: self.x(Self.samples[0]), y: self.y(values[0])))
            for (t, value) in zip(Self.samples, values).dropFirst() {
                path.line(to: NSPoint(x: self.x(t), y: self.y(value)))
            }
            path.lineWidth = 2
            path.lineJoinStyle = .round
            NSColor.controlAccentColor.setStroke()
            path.stroke()

            for (index, point) in curve.points.enumerated() {
                let handle = Handle.point(index)
                let fading = self.removing && self.dragging == handle
                self.handle(at: self.center(point), size: self.dragging == handle ? 7 : (self.hovered == handle ? 6.5 : 5.5), fading: fading)
            }
            if case .point(let index) = self.dragging, let point = curve.points[safe: index] {
                self.pill(self.removing ? "Soltar para borrar" : "\(Int(point.temperature))° · \(Int(point.percent))%", above: self.center(point))
            }
        }

        // Now: hottest CPU/GPU temperature (x) and real fan speed (y), joined by an L to the axes,
        // so automatic mode can be compared with the curve. Without a fan reading, only the temperature.
        if let hottest = self.hottest, FanPresets.chartRange.contains(hottest) {
            let x = self.x(hottest)
            let dot = self.fanPercent.map { NSPoint(x: x, y: self.y($0)) }
            let dash = NSBezierPath()
            dash.move(to: NSPoint(x: x, y: plot.minY))
            dash.line(to: dot ?? NSPoint(x: x, y: plot.maxY))
            if let dot {
                dash.line(to: NSPoint(x: plot.minX, y: dot.y))
            }
            dash.setLineDash([2, 3], count: 2, phase: 0)
            dash.lineWidth = 1
            dash.lineJoinStyle = .round
            NSColor.secondaryLabelColor.setStroke()
            dash.stroke()
            if let dot, let percent = self.fanPercent {
                NSColor.labelColor.setFill()
                NSBezierPath(ovalIn: NSRect(x: dot.x - 3.5, y: dot.y - 3.5, width: 7, height: 7)).fill()
                if self.dragging == nil {
                    let label = "\(Int(hottest.rounded()))° · \(Int(percent.rounded()))%"
                    let below = dot.y > plot.maxY - 14
                    let right = dot.x < plot.midX
                    self.text(label, at: NSPoint(x: right ? dot.x + 7 : dot.x - 7, y: below ? dot.y - 15 : dot.y + 5), align: right ? .left : .right, color: .secondaryLabelColor, weight: .semibold)
                }
            }
        }
        
        if self.showsFocus && self.window?.firstResponder === self {
            NSColor.keyboardFocusIndicatorColor.setStroke()
            let ring = NSBezierPath(ovalIn: self.focusRect(self.focused))
            ring.lineWidth = 2
            ring.stroke()
        }
    }

    private var limitLabel: String { "Protección \(self.limit)°" }
    private var limitTagWidth: (limit: Int, width: CGFloat)? = nil // measured once per value
    
    private func limitTag() -> NSRect {
        if self.limitTagWidth?.limit != self.limit {
            let width = (self.limitLabel as NSString).size(withAttributes: [.font: Self.semibold9]).width + 12
            self.limitTagWidth = (self.limit, width)
        }
        let width = self.limitTagWidth?.width ?? 0
        return NSRect(x: self.inside(self.x(Double(self.limit)) - width / 2, width: width, margin: 2), y: self.plot.maxY + 6, width: width, height: 15)
    }
    
    // Keeps something `width` wide inside the chart, `margin` away from both edges.
    private func inside(_ x: CGFloat, width: CGFloat, margin: CGFloat) -> CGFloat {
        Swift.min(Swift.max(x, margin), self.bounds.width - width - margin)
    }

    private func focusRect(_ handle: Handle) -> NSRect {
        switch handle {
        case .point(let index):
            guard let point = self.curve?.points[safe: index] else { return .zero }
            let c = self.center(point)
            return NSRect(x: c.x - 11, y: c.y - 11, width: 22, height: 22)
        case .limit:
            return self.limitTag().insetBy(dx: -3, dy: -3)
        }
    }

    private func line(from: NSPoint, to: NSPoint, color: NSColor, width: CGFloat) {
        let path = NSBezierPath()
        path.move(to: from)
        path.line(to: to)
        path.lineWidth = width
        color.setStroke()
        path.stroke()
    }

    private func handle(at point: NSPoint, size radius: CGFloat, fading: Bool) {
        let rect = NSRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)
        NSColor.white.withAlphaComponent(fading ? 0.4 : 1).setFill()
        NSBezierPath(ovalIn: rect).fill()
        let ring = NSBezierPath(ovalIn: rect)
        ring.lineWidth = 2
        NSColor.controlAccentColor.withAlphaComponent(fading ? 0.4 : 1).setStroke()
        ring.stroke()
    }

    // Value bubble over the point being dragged, kept inside the chart.
    private func pill(_ string: String, above point: NSPoint) {
        let attributes: [NSAttributedString.Key: Any] = [.font: Self.medium10, .foregroundColor: NSColor.windowBackgroundColor]
        let size = (string as NSString).size(withAttributes: attributes)
        var rect = NSRect(x: point.x - size.width / 2 - 6, y: point.y + 12, width: size.width + 12, height: size.height + 4)
        if rect.maxY > self.bounds.maxY - 2 { rect.origin.y = point.y - 12 - rect.height }
        rect.origin.x = self.inside(rect.minX, width: rect.width, margin: 2)
        NSColor.labelColor.withAlphaComponent(0.85).setFill()
        NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2).fill()
        (string as NSString).draw(at: NSPoint(x: rect.minX + 6, y: rect.minY + 2), withAttributes: attributes)
    }

    // Fonts built once, not on every label of every redraw.
    private static let medium9 = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .medium)
    private static let semibold9 = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .semibold)
    private static let medium10 = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)
    
    private func text(_ string: String, at point: NSPoint, align: NSTextAlignment, color: NSColor = .tertiaryLabelColor, weight: NSFont.Weight = .medium) {
        let attributes: [NSAttributedString.Key: Any] = [.font: weight == .semibold ? Self.semibold9 : Self.medium9, .foregroundColor: color]
        let size = (string as NSString).size(withAttributes: attributes)
        var origin = point
        if align == .center {
            origin.x -= size.width / 2
        } else if align == .right {
            origin.x -= size.width
        }
        origin.x = self.inside(origin.x, width: size.width, margin: 1)
        (string as NSString).draw(at: origin, withAttributes: attributes)
    }

    // MARK: - Mouse

    private func distance(_ a: NSPoint, _ b: NSPoint) -> CGFloat {
        hypot(a.x - b.x, a.y - b.y)
    }

    // Points first (they sit on top), then the guard line or its tag.
    private func handleAt(_ location: NSPoint) -> Handle? {
        if let points = self.curve?.points,
           let index = points.indices.min(by: { self.distance(self.center(points[$0]), location) < self.distance(self.center(points[$1]), location) }),
           self.distance(self.center(points[index]), location) < 10 {
            return .point(index)
        }
        if self.limitTag().insetBy(dx: -4, dy: -4).contains(location)
            || (abs(location.x - self.x(Double(self.limit))) < 6 && location.y >= self.plot.minY && location.y <= self.plot.maxY) {
            return .limit
        }
        return nil
    }

    private func nearCurve(_ location: NSPoint) -> Bool {
        guard let curve = self.curve, self.plot.insetBy(dx: -4, dy: -4).contains(location) else { return false }
        return abs(self.y(FanPresets.curveValue(curve, temperature: self.temperature(location.x))) - location.y) < 8
    }

    override func mouseMoved(with event: NSEvent) {
        let location = self.convert(event.locationInWindow, from: nil)
        let hovered = self.handleAt(location)
        if hovered != self.hovered {
            self.hovered = hovered
            self.needsDisplay = true
        }
        switch hovered {
        case .point: NSCursor.openHand.set()
        case .limit: NSCursor.resizeLeftRight.set()
        case nil:
            let canAdd = self.nearCurve(location) && (self.curve?.points.count ?? 0) < FanPresets.maxCurvePoints
            (canAdd ? NSCursor.crosshair : NSCursor.arrow).set()
        }
    }

    override func mouseExited(with event: NSEvent) {
        self.hovered = nil
        self.needsDisplay = true
        NSCursor.arrow.set()
    }

    override func mouseDown(with event: NSEvent) {
        self.showsFocus = false
        self.window?.makeFirstResponder(self)
        let location = self.convert(event.locationInWindow, from: nil)
        if let handle = self.handleAt(location) {
            self.dragging = handle
        } else if self.nearCurve(location), let curve = self.curve {
            // Lightroom: a click on the curve adds a point there, already grabbed.
            let t = self.temperature(location.x)
            let added = FanPresets.addPoint(curve, temperature: t)
            if added != curve, let index = added.points.firstIndex(where: { $0.temperature == t }) {
                self.curve = added
                self.dragging = .point(index)
            }
        }
        if let dragging = self.dragging {
            self.focused = dragging
            if case .point = dragging { NSCursor.closedHand.set() }
        }
        self.needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let dragging = self.dragging else { return }
        let location = self.convert(event.locationInWindow, from: nil)
        switch dragging {
        case .point(let index):
            guard let curve = self.curve else { return }
            // Far above or below the chart: this point goes away on release (if more than 2 are left).
            self.removing = curve.points.count > 2 && (location.y > self.plot.maxY + 24 || location.y < self.plot.minY - 24)
            self.curve = FanPresets.movePoint(curve, index: index, temperature: self.temperature(location.x), percent: self.percent(location.y))
        case .limit:
            self.limit = FanPresets.guardLimit(Int(self.temperature(location.x)))
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let dragging = self.dragging else { return }
        if self.removing, case .point(let index) = dragging, let curve = self.curve {
            self.curve = FanPresets.removePoint(curve, index: index)
            self.focused = .limit
        }
        self.dragging = nil
        self.removing = false
        self.needsDisplay = true
        self.onChange?(self.curve, self.limit)
        self.mouseMoved(with: event)
    }

    // MARK: - Keyboard and VoiceOver

    override var acceptsFirstResponder: Bool { true }

    override func resignFirstResponder() -> Bool {
        self.needsDisplay = true
        return true
    }

    private var handles: [Handle] {
        (self.curve?.points.indices.map { Handle.point($0) } ?? []) + [.limit]
    }

    override func keyDown(with event: NSEvent) {
        self.showsFocus = true
        switch event.keyCode {
        case 48: // tab
            let order = self.handles
            let index = order.firstIndex(of: self.focused) ?? 0
            self.focused = order[(index + 1) % order.count]
            self.needsDisplay = true
        case 123: self.step(dx: -1, dy: 0)
        case 124: self.step(dx: 1, dy: 0)
        case 125: self.step(dx: 0, dy: -1)
        case 126: self.step(dx: 0, dy: 1)
        case 51, 117: // delete, forward delete
            guard case .point(let index) = self.focused, let curve = self.curve else { return }
            self.curve = FanPresets.removePoint(curve, index: index)
            self.focused = .limit
            self.onChange?(self.curve, self.limit)
        default: super.keyDown(with: event)
        }
    }

    private func step(dx: Double, dy: Double) {
        switch self.focused {
        case .point(let index):
            guard let curve = self.curve, let point = curve.points[safe: index] else { return }
            self.curve = FanPresets.movePoint(curve, index: index, temperature: point.temperature + dx, percent: point.percent + dy)
        case .limit:
            self.limit = FanPresets.guardLimit(self.limit + Int(dx + dy))
        }
        self.onChange?(self.curve, self.limit)
    }

    override func accessibilityPerformIncrement() -> Bool {
        self.step(dx: 1, dy: 0)
        return true
    }

    override func accessibilityPerformDecrement() -> Bool {
        self.step(dx: -1, dy: 0)
        return true
    }

    // Every edit (curve, limit, focused point) redraws and tells VoiceOver.
    private func edited() {
        self.needsDisplay = true
        self.updateAccessibility()
    }
    
    private func updateAccessibility() {
        var label = "Protección térmica a \(self.limit) °C."
        if let points = self.curve?.points {
            label = "Curva de \(points.count) puntos: " + points.map { "\(Int($0.percent)) % a \(Int($0.temperature)) °C" }.joined(separator: ", ") + ". " + label
        }
        let value: String
        switch self.focused {
        case .point(let index):
            let point = self.curve?.points[safe: index]
            value = "Punto \(index + 1): \(Int(point?.temperature ?? 0)) °C, \(Int(point?.percent ?? 0)) %"
        case .limit:
            value = "Protección: \(self.limit) °C"
        }
        self.setAccessibilityElement(true)
        self.setAccessibilityRole(.slider)
        self.setAccessibilityLabel(label + " Tab cambia de punto, flechas lo mueven, Suprimir lo borra.")
        self.setAccessibilityValue(value)
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        self.indices.contains(index) ? self[index] : nil
    }
}

// Popover content: title, chart, and a footer with the point count, a hint and Restablecer.
internal class CurveEditorController: NSViewController {
    internal let chart = CurveEditorView(frame: NSRect(origin: .zero, size: CurveEditorView.size))
    private let presetName: String?
    private let count = NSTextField(labelWithString: "")

    internal init(presetName: String?, curve: FanCurve?, limit: Int, hottest: Double?) {
        self.presetName = presetName
        super.init(nibName: nil, bundle: nil)
        self.chart.onPointsChanged = { [weak self] points in
            self?.count.stringValue = "\(points) de \(FanPresets.maxCurvePoints) puntos"
        }
        self.chart.curve = curve
        self.chart.limit = limit
        self.chart.hottest = hottest
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private static let width: CGFloat = CurveEditorView.size.width
    private static let margin: CGFloat = 20
    
    override func loadView() {
        let title = NSTextField(labelWithString: self.presetName ?? "Protección térmica")
        title.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        let subtitle = NSTextField(labelWithString: "Según la temperatura más alta de CPU o GPU")
        subtitle.font = NSFont.systemFont(ofSize: 11)
        subtitle.textColor = .secondaryLabelColor
        
        let hint = NSTextField(wrappingLabelWithString: self.presetName == nil
            ? "No hay preset con curva. Arrastra la línea roja para el tope (75–100 °C)."
            : "Clic en la curva para agregar un punto. Arrástralo para moverlo o sácalo de la gráfica para borrarlo.")
        hint.font = NSFont.systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        hint.preferredMaxLayoutWidth = Self.width
        
        // Plain constraints, not a stack: every row shares the same margins and width.
        let view = NSView()
        view.wantsLayer = true
        var rows: [(NSView, CGFloat)] = [(title, 0), (subtitle, 2), (self.chart, 14), (hint, 10)]
        if self.presetName != nil {
            self.count.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            self.count.textColor = .tertiaryLabelColor
            let reset = NSButton(title: "Restablecer", target: self, action: #selector(self.reset))
            reset.bezelStyle = .rounded
            reset.controlSize = .small
            reset.font = NSFont.systemFont(ofSize: 11)
            reset.toolTip = "Vuelve a la curva silenciosa: mínimo hasta 70 °C y 100 % a 95 °C"
            let footer = NSView()
            [self.count, reset].forEach {
                $0.translatesAutoresizingMaskIntoConstraints = false
                footer.addSubview($0)
            }
            NSLayoutConstraint.activate([
                self.count.leadingAnchor.constraint(equalTo: footer.leadingAnchor),
                self.count.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
                reset.trailingAnchor.constraint(equalTo: footer.trailingAnchor),
                reset.topAnchor.constraint(equalTo: footer.topAnchor),
                reset.bottomAnchor.constraint(equalTo: footer.bottomAnchor)
            ])
            rows.append((footer, 14))
        }
        
        var previous: NSView? = nil
        for (row, spacing) in rows {
            row.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(row)
            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Self.margin),
                row.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -Self.margin),
                row.topAnchor.constraint(equalTo: previous?.bottomAnchor ?? view.topAnchor, constant: previous == nil ? 18 : spacing)
            ])
            previous = row
        }
        NSLayoutConstraint.activate([
            self.chart.heightAnchor.constraint(equalToConstant: CurveEditorView.size.height),
            view.widthAnchor.constraint(equalToConstant: Self.width + Self.margin * 2),
            previous!.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -16)
        ])
        self.view = view
        self.preferredContentSize = view.fittingSize
    }
    
    override func viewDidLayout() {
        super.viewDidLayout()
        // Opaque like the Stats popup, re-read so it follows light and dark mode.
        self.view.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
    }
    
    @objc private func reset() {
        self.chart.curve = FanPresets.defaultCurve
        self.chart.onChange?(self.chart.curve, self.chart.limit)
    }
}
