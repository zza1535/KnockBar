import AppKit

/// Draw directly into the native menu, leaving its translucent material visible.
@MainActor
final class Gauge: NSView {
    enum Metric: CaseIterable {
        case light, sound, keyboard
        var title: String {
            switch self {
            case .light: "屏幕亮度"
            case .sound: "系统音量"
            case .keyboard: "键盘亮度"
            }
        }

        func isEnabled(in settings: GestureSettings) -> Bool {
            switch self {
            case .light: settings.brightnessEnabled
            case .sound: settings.volumeEnabled
            case .keyboard: settings.keyboardEnabled
            }
        }
    }

    private(set) var metric: Metric = .light
    private(set) var percent: Int?
    private(set) var state: Connection = .starting

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 272, height: 102))
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }
    required init?(coder: NSCoder) { nil }

    func update(_ state: Connection, _ metric: Metric, _ level: Double?) {
        let percent = level.flatMap { (0...1).contains($0) ? Int(($0 * 100).rounded()) : nil }
        guard self.metric != metric || self.percent != percent || self.state != state else { return }
        self.state = state
        self.metric = metric
        self.percent = percent
        let labels = text
        setAccessibilityLabel(labels.0 + "，" + labels.1)
        needsDisplay = true
    }

    private var text: (String, String) {
        switch state {
        case .active: (metric.title, percent.map { "\($0)%" } ?? "—")
        case .starting: ("内置触控板", "连接中")
        case .paused: ("触控板手势", "已暂停")
        case .failed: ("内置触控板", "未连接")
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let caption = NSFont.systemFont(ofSize: 13, weight: .medium)
        let labels = text
        let size: CGFloat = state == .active ? 39 : 29
        let number = NSFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold)
        let rounded = NSFont(descriptor: number.fontDescriptor.withDesign(.rounded) ?? number.fontDescriptor,
                             size: size) ?? number
        (labels.0 as NSString).draw(at: CGPoint(x: 19, y: 64),
            withAttributes: [.font: caption, .foregroundColor: NSColor.secondaryLabelColor])
        (labels.1 as NSString).draw(at: CGPoint(x: 18, y: state == .active ? 15 : 20),
            withAttributes: [.font: rounded, .foregroundColor: NSColor.labelColor])
        if let c = NSGraphicsContext.current?.cgContext {
            drawDial(in: c)
        }
    }

    private func drawDial(in c: CGContext) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let tint = dark ? NSColor(srgbRed: 0.25, green: 0.90, blue: 0.91, alpha: 1)
                        : NSColor(srgbRed: 0.00, green: 0.49, blue: 0.59, alpha: 1)
        let ink = NSColor.labelColor.withAlphaComponent(1)
        let center = CGPoint(x: bounds.maxX - 83, y: 22)
        func point(_ r: CGFloat, _ theta: CGFloat) -> CGPoint {
            CGPoint(x: center.x + r * cos(theta), y: center.y + r * sin(theta))
        }
        func line(_ a: CGPoint, _ b: CGPoint, _ w: CGFloat, _ alpha: CGFloat) {
            c.setStrokeColor(ink.withAlphaComponent(alpha).cgColor)
            c.setLineWidth(w)
            c.move(to: a)
            c.addLine(to: b)
            c.strokePath()
        }
        c.saveGState()
        defer { c.restoreGState() }
        c.setLineCap(.round)
        // Each pair of tick marks corresponds to one five-point haptic step.
        for step in 0...40 {
            let major = step.isMultiple(of: 10)
            let half = step.isMultiple(of: 2)
            let theta = CGFloat(step) * .pi / 40
            line(point(major ? 50 : (half ? 53 : 55), theta), point(58, theta),
                 major ? 1.6 : 1, major ? 0.5 : (half ? 0.29 : 0.19))
        }
        guard let percent, state == .active else {
            let symbol = state == .paused ? "pause.fill" : (state == .starting ? "ellipsis" : "minus")
            let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            image?.draw(in: CGRect(x: center.x - 10, y: center.y + 8, width: 20, height: 20),
                        from:.zero, operation:.sourceOver, fraction:0.65)
            return
        }
        let angle = CGFloat(100 - percent) * .pi / 100
        if percent > 0 {
            c.move(to: center)
            c.addArc(center: center, radius: 40, startAngle: .pi, endAngle: angle, clockwise: true)
            c.closePath()
            c.setFillColor(tint.withAlphaComponent(0.13).cgColor)
            c.fillPath()
            c.setStrokeColor(tint.cgColor)
            c.setLineWidth(2.8)
            c.addArc(center: center, radius: 40, startAngle: .pi, endAngle: angle, clockwise: true)
            c.strokePath()
        }
        line(point(44,.pi),point(44,0),3.2,0.60)
        line(center,point(63,angle),4,1)
        c.setFillColor(ink.cgColor)
        c.fillEllipse(in: CGRect(x: center.x - 4.5, y: center.y - 4.5, width: 9, height: 9))
        c.setFillColor(tint.cgColor)
        c.fillEllipse(in: CGRect(x: center.x - 2, y: center.y - 2, width: 4, height: 4))
    }
}
