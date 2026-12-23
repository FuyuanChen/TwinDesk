import AppKit

/// A local preview of the receiver. All coordinates and warnings come from
/// the caller. This window never reads input or sets the system cursor.
final class ReceiverPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    convenience init() {
        let rect = NSRect(x: 0, y: 0, width: 360, height: 256)
        self.init(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                  backing: .buffered, defer: true)
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        canHide = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        contentView = Preview(frame: rect)
    }

    func present() {
        if let area = NSScreen.screens.first?.visibleFrame {
            setFrameTopLeftPoint(NSPoint(x: max(area.minX, area.maxX - frame.width - 20), y: area.maxY - 20))
        }
        orderFrontRegardless()
    }

    func update(x: Double, y: Double, drift: Double, focusChanged: Bool) {
        guard let preview = contentView as? Preview else { return }
        func unit(_ value: Double) -> Double { value.isFinite ? min(1, max(0, value)) : 0.5 }
        preview.point = NSPoint(x: unit(x), y: unit(y))
        preview.drift = drift.isFinite ? abs(drift) : nil
        preview.focusChanged = focusChanged
        preview.needsDisplay = true
    }

    func dismiss() { orderOut(nil) }
}

private final class Preview: NSView {
    override var isFlipped: Bool { true }
    var point = NSPoint(x: 0.5, y: 0.5)
    var drift: Double?
    var focusChanged: Bool?
    private let mint = NSColor(srgbRed: 0.44, green: 0.94, blue: 0.81, alpha: 1)
    private let alert = NSColor(srgbRed: 1, green: 0.63, blue: 0.46, alpha: 1)
    private let subdued = NSColor(srgbRed: 0.68, green: 0.73, blue: 0.82, alpha: 1)

    override func draw(_ dirtyRect: NSRect) {
        func box(_ rect: NSRect, _ radius: CGFloat, _ color: NSColor) {
            color.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
        }
        func text(_ string: String, _ x: CGFloat, _ y: CGFloat, _ font: NSFont, _ color: NSColor) {
            (string as NSString).draw(at: NSPoint(x: x, y: y), withAttributes: [.font: font, .foregroundColor: color])
        }
        box(bounds, 17, NSColor(srgbRed: 0.065, green: 0.083, blue: 0.12, alpha: 1))
        box(NSRect(x: 17, y: 15, width: 10, height: 13), 2, mint)
        box(NSRect(x: 29, y: 15, width: 10, height: 13), 2, subdued)
        text("模拟接收端 B", 49, 11, .systemFont(ofSize: 15, weight: .semibold), .white)
        text("IOHID PROBE", 264, 15, .monospacedSystemFont(ofSize: 11, weight: .medium), subdued)

        let field = NSRect(x: 12, y: 43, width: 336, height: 166)
        let path = NSBezierPath(roundedRect: field, xRadius: 10, yRadius: 10)
        NSGradient(starting: NSColor(srgbRed: 0.09, green: 0.21, blue: 0.235, alpha: 1),
                   ending: NSColor(srgbRed: 0.12, green: 0.15, blue: 0.26, alpha: 1))?.draw(in: path, angle: 20)
        let dots = NSBezierPath()
        for i in -9...9 {
            for j in -4...4 {
                dots.appendOval(in: NSRect(x: field.midX + CGFloat(17 * i) - 1, y: field.midY + CGFloat(17 * j) - 1,
                                          width: 2, height: 2))
            }
        }
        NSColor.white.withAlphaComponent(0.19).setFill()
        dots.fill()
        // Keep the entire arrow visible even at the bottom-right corner.
        let tip = NSPoint(x: field.minX + 10 + point.x * (field.width - 39),
                          y: field.minY + 9 + point.y * (field.height - 44))
        let arrow = NSBezierPath()
        arrow.move(to: tip)
        for (x, y) in [(20, 14), (11, 15), (16, 24), (11, 26), (6, 17), (0, 23)] {
            arrow.line(to: NSPoint(x: tip.x + CGFloat(x), y: tip.y + CGFloat(y)))
        }
        arrow.close()
        arrow.lineJoinStyle = .round
        arrow.lineWidth = 3.5
        NSColor.black.withAlphaComponent(0.84).setStroke()
        arrow.stroke()
        NSColor.white.setFill()
        arrow.fill()

        let font = NSFont.systemFont(ofSize: 13, weight: .medium)
        text("A 坐标偏移", 18, 224, font, subdued)
        let offset = drift.map { String(format: "%.1f pt", $0) } ?? "—"
        text(offset, 97, 225, .monospacedDigitSystemFont(ofSize: 13, weight: .semibold),
             drift == nil ? subdued : (drift == 0 ? mint : alert))
        let status = focusChanged.map { $0 ? "焦点已变化" : "焦点未变" } ?? "等待采样"
        let tone = focusChanged.map { $0 ? alert : mint } ?? subdued
        box(NSRect(x: 255, y: 229, width: 7, height: 7), 3.5, tone)
        text(status, 270, 224, font, tone)
    }
}
