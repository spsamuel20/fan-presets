//
//  curveEditor.swift
//  Sensors
//
//  Chart opened from the fans separator: drag the curve's two points and the
//  thermal-guard line on the same temperature axis.
//

import Cocoa
import Kit

internal class CurveEditorView: NSView {
    // nil when no preset has a curve: only the guard line can be moved.
    internal var curve: FanCurve? { didSet { self.needsDisplay = true } }
    internal var limit: Int = 90 { didSet { self.needsDisplay = true } }
    internal var hottest: Double? { didSet { self.needsDisplay = true } }
    // The live dot sits on the curve only when the fans are really following it.
    internal var curveActive: Bool = false { didSet { self.needsDisplay = true } }
    // Called once per drag, on release.
    internal var onChange: ((FanCurve?, Int) -> Void)?
    
    private enum Handle {
        case start, max, limit
    }
    private var dragging: Handle? = nil
    // Keyboard and VoiceOver move this one: Tab switches, arrows move 1 °C.
    private var focused: Handle = .limit
    private let inset = NSEdgeInsets(top: 22, left: 34, bottom: 24, right: 12)
    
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
    
    private func y(_ percent: Int) -> CGFloat {
        self.plot.minY + CGFloat(percent) / 100 * self.plot.height
    }
    
    private func temperature(_ x: CGFloat) -> Double {
        FanPresets.chartTemperature(Double((x - self.plot.minX) / self.plot.width))
    }
    
    // MARK: - Drawing
    
    override func draw(_ dirtyRect: NSRect) {
        let plot = self.plot
        
        // Grid: every 10 °C and every 50 %.
        NSColor.separatorColor.setStroke()
        for t in stride(from: 40.0, through: 100, by: 10) {
            let path = NSBezierPath()
            path.move(to: NSPoint(x: self.x(t), y: plot.minY))
            path.line(to: NSPoint(x: self.x(t), y: plot.maxY))
            path.lineWidth = 0.5
            path.stroke()
            self.text("\(Int(t))°", at: NSPoint(x: self.x(t), y: plot.minY - 15), align: .center)
        }
        for p in [0, 50, 100] {
            let path = NSBezierPath()
            path.move(to: NSPoint(x: plot.minX, y: self.y(p)))
            path.line(to: NSPoint(x: plot.maxX, y: self.y(p)))
            path.lineWidth = 0.5
            path.stroke()
            self.text("\(p)%", at: NSPoint(x: plot.minX - 4, y: self.y(p) - 6), align: .right)
        }
        
        // Thermal guard: everything right of the line sends the fans to maximum.
        let limitX = self.x(Double(self.limit))
        NSColor.systemRed.withAlphaComponent(0.08).setFill()
        NSRect(x: limitX, y: plot.minY, width: plot.maxX - limitX, height: plot.height).fill()
        let limitPath = NSBezierPath()
        limitPath.move(to: NSPoint(x: limitX, y: plot.minY))
        limitPath.line(to: NSPoint(x: limitX, y: plot.maxY))
        limitPath.lineWidth = self.dragging == .limit ? 2.5 : 1.5
        NSColor.systemRed.setStroke()
        limitPath.stroke()
        let label = "Protección \(self.limit)°"
        let half = (label as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 9, weight: .medium)]).width / 2
        let labelX = Swift.min(Swift.max(limitX, half + 2), self.bounds.width - half - 2)
        self.text(label, at: NSPoint(x: labelX, y: plot.maxY + 5), align: .center, color: .systemRed)
        
        // Curve: minimum until start, a line up to 100 % at max, then flat.
        if let curve = self.curve {
            let path = NSBezierPath()
            path.move(to: NSPoint(x: plot.minX, y: self.y(0)))
            path.line(to: NSPoint(x: self.x(curve.start), y: self.y(0)))
            path.line(to: NSPoint(x: self.x(curve.max), y: self.y(100)))
            path.line(to: NSPoint(x: plot.maxX, y: self.y(100)))
            path.lineWidth = 2
            path.lineJoinStyle = .round
            NSColor.controlAccentColor.setStroke()
            path.stroke()
            self.handle(at: NSPoint(x: self.x(curve.start), y: self.y(0)), active: self.dragging == .start)
            self.handle(at: NSPoint(x: self.x(curve.max), y: self.y(100)), active: self.dragging == .max)
            if let dragging = self.dragging, dragging != .limit {
                let t = dragging == .start ? curve.start : curve.max
                let p = dragging == .start ? 0 : 100
                self.text("\(Int(t))°", at: NSPoint(x: self.x(t), y: self.y(p) + (p == 0 ? 8 : -20)), align: .center, color: .controlAccentColor)
            }
        }
        
        // Where the hottest CPU/GPU sensor is now, and the fan percent the curve gives it.
        if let hottest = self.hottest, FanPresets.chartRange.contains(hottest) {
            let following = self.curveActive ? self.curve : nil
            let top = following.map { NSPoint(x: self.x(hottest), y: self.y(FanPresets.curvePercent($0, temperature: hottest))) }
            let dash = NSBezierPath()
            dash.move(to: NSPoint(x: self.x(hottest), y: plot.minY))
            dash.line(to: top ?? NSPoint(x: self.x(hottest), y: plot.maxY))
            dash.setLineDash([2, 2], count: 2, phase: 0)
            NSColor.secondaryLabelColor.setStroke()
            dash.stroke()
            if let top {
                NSColor.labelColor.setFill()
                NSBezierPath(ovalIn: NSRect(x: top.x - 3, y: top.y - 3, width: 6, height: 6)).fill()
            }
        }
        
        if self.window?.firstResponder === self {
            self.focusRing(self.focused).stroke()
        }
    }
    
    private func focusRing(_ handle: Handle) -> NSBezierPath {
        NSColor.keyboardFocusIndicatorColor.setStroke()
        let center: NSPoint
        switch handle {
        case .start: center = NSPoint(x: self.x(self.curve?.start ?? 30), y: self.y(0))
        case .max: center = NSPoint(x: self.x(self.curve?.max ?? 100), y: self.y(100))
        case .limit: center = NSPoint(x: self.x(Double(self.limit)), y: self.plot.midY)
        }
        let ring = NSBezierPath(ovalIn: NSRect(x: center.x - 10, y: center.y - 10, width: 20, height: 20))
        ring.lineWidth = 2
        return ring
    }
    
    private func handle(at point: NSPoint, active: Bool) {
        let radius: CGFloat = active ? 7 : 5.5
        let rect = NSRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)
        NSColor.white.setFill()
        NSBezierPath(ovalIn: rect).fill()
        NSColor.controlAccentColor.setStroke()
        let ring = NSBezierPath(ovalIn: rect)
        ring.lineWidth = 2
        ring.stroke()
    }
    
    private func text(_ string: String, at point: NSPoint, align: NSTextAlignment, color: NSColor = .tertiaryLabelColor) {
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 9, weight: .medium), .foregroundColor: color]
        let size = (string as NSString).size(withAttributes: attributes)
        var origin = point
        if align == .center {
            origin.x -= size.width / 2
        } else if align == .right {
            origin.x -= size.width
        }
        (string as NSString).draw(at: origin, withAttributes: attributes)
    }
    
    // MARK: - Dragging
    
    private func handleAt(_ point: NSPoint) -> Handle? {
        if let curve = self.curve {
            let start = NSPoint(x: self.x(curve.start), y: self.y(0))
            let max = NSPoint(x: self.x(curve.max), y: self.y(100))
            if hypot(point.x - start.x, point.y - start.y) < 10 { return .start }
            if hypot(point.x - max.x, point.y - max.y) < 10 { return .max }
        }
        if abs(point.x - self.x(Double(self.limit))) < 6 { return .limit }
        return nil
    }
    
    override func mouseDown(with event: NSEvent) {
        self.dragging = self.handleAt(self.convert(event.locationInWindow, from: nil))
        self.needsDisplay = true
    }
    
    override func mouseDragged(with event: NSEvent) {
        guard let dragging = self.dragging else { return }
        self.move(dragging, to: self.temperature(self.convert(event.locationInWindow, from: nil).x))
    }
    
    private func move(_ handle: Handle, to t: Double) {
        switch handle {
        case .start:
            if let curve = self.curve { self.curve = FanPresets.moveCurve(curve, start: t) }
        case .max:
            if let curve = self.curve { self.curve = FanPresets.moveCurve(curve, max: t) }
        case .limit:
            self.limit = FanPresets.guardLimit(Int(t))
        }
        self.updateAccessibility()
    }
    
    private func value(_ handle: Handle) -> Double {
        switch handle {
        case .start: return self.curve?.start ?? 0
        case .max: return self.curve?.max ?? 0
        case .limit: return Double(self.limit)
        }
    }
    
    // Keyboard: Tab goes to the next handle, left/right arrows move it 1 °C and save.
    override var acceptsFirstResponder: Bool { true }
    
    override func becomeFirstResponder() -> Bool {
        self.needsDisplay = true
        return true
    }
    
    override func resignFirstResponder() -> Bool {
        self.needsDisplay = true
        return true
    }
    
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 48: // tab
            let order: [Handle] = self.curve == nil ? [.limit] : [.start, .max, .limit]
            let index = order.firstIndex(of: self.focused) ?? 0
            self.focused = order[(index + 1) % order.count]
            self.needsDisplay = true
            self.updateAccessibility()
        case 123: self.step(-1)
        case 124: self.step(1)
        default: super.keyDown(with: event)
        }
    }
    
    private func step(_ delta: Double) {
        self.move(self.focused, to: self.value(self.focused) + delta)
        self.onChange?(self.curve, self.limit)
    }
    
    override func accessibilityPerformIncrement() -> Bool {
        self.step(1)
        return true
    }
    
    override func accessibilityPerformDecrement() -> Bool {
        self.step(-1)
        return true
    }
    
    override func mouseUp(with event: NSEvent) {
        guard self.dragging != nil else { return }
        self.dragging = nil
        self.needsDisplay = true
        self.onChange?(self.curve, self.limit)
    }
    
    override func resetCursorRects() {
        let plot = self.plot
        self.addCursorRect(NSRect(x: self.x(Double(self.limit)) - 6, y: plot.minY, width: 12, height: plot.height), cursor: .resizeLeftRight)
        if let curve = self.curve {
            self.addCursorRect(NSRect(x: self.x(curve.start) - 10, y: self.y(0) - 10, width: 20, height: 20), cursor: .resizeLeftRight)
            self.addCursorRect(NSRect(x: self.x(curve.max) - 10, y: self.y(100) - 10, width: 20, height: 20), cursor: .resizeLeftRight)
        }
    }
    
    internal func updateAccessibility() {
        self.window?.invalidateCursorRects(for: self)
        var label = "Protección térmica a \(self.limit) °C."
        if let curve = self.curve {
            label = "Curva: ventiladores al mínimo hasta \(Int(curve.start)) °C y al máximo desde \(Int(curve.max)) °C. " + label
        }
        let names: [Handle: String] = [.start: "Mínimo hasta", .max: "Máximo desde", .limit: "Protección"]
        self.setAccessibilityElement(true)
        self.setAccessibilityRole(.slider)
        self.setAccessibilityLabel(label + " Tab cambia de punto; flechas lo mueven.")
        self.setAccessibilityValue("\(names[self.focused] ?? ""): \(Int(self.value(self.focused))) °C")
    }
}

// Popover content: title, chart and a one-line hint.
internal class CurveEditorController: NSViewController {
    internal let chart = CurveEditorView(frame: NSRect(x: 0, y: 0, width: 300, height: 170))
    private let presetName: String?
    
    internal init(presetName: String?, curve: FanCurve?, limit: Int, hottest: Double?) {
        self.presetName = presetName
        super.init(nibName: nil, bundle: nil)
        self.chart.curve = curve
        self.chart.limit = limit
        self.chart.hottest = hottest
        self.chart.updateAccessibility()
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func loadView() {
        let title = NSTextField(labelWithString: self.presetName.map { "Curva y protección · \($0)" } ?? "Protección térmica")
        title.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        
        let hint = NSTextField(wrappingLabelWithString: self.presetName == nil
            ? "No hay preset con curva. Arrastra la línea roja para el tope (75–100 °C)."
            : "Arrastra los puntos para la curva y la línea roja para el tope (75–100 °C).")
        hint.font = NSFont.systemFont(ofSize: 10)
        hint.textColor = .secondaryLabelColor
        hint.preferredMaxLayoutWidth = 300
        
        self.chart.widthAnchor.constraint(equalToConstant: 300).isActive = true
        self.chart.heightAnchor.constraint(equalToConstant: 170).isActive = true
        
        let stack = NSStackView(views: [title, self.chart, hint])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        self.view = stack
    }
}
