import AppKit

/// A parked pointer should be over our own blank cursor, away from the
/// Dock, menu bar, hot corners and resize handles of other applications.
/// Only this small region receives hits. It never takes keyboard focus.
final class DesktopCursorPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    let target: CGPoint // Quartz coordinates on the display we left
    private let centerPoint: CGPoint // AppKit point, fixed across Space changes
    private let selectCursor: (NSCursor) -> Void
    private var presented = false
    private var nextCheck: TimeInterval = 0
    private var deadline: TimeInterval?
    private(set) var parked = false

    static let blank = NSCursor(image: NSImage(size: NSSize(width: 16, height: 16),
                                               flipped: false) { rect in
        NSColor.clear.setFill()
        rect.fill(using: .copy)
        return true
    }, hotSpot: .zero)

    init?(on display: CaptureScreen, visibleFrame: CGRect, at entry: CGPoint,
          selectCursor: @escaping (NSCursor) -> Void = { $0.set() }) {
        let frame = display.frame
        let area = frame.intersection(visibleFrame)
        guard display.contains(entry), !area.isEmpty, !area.isInfinite else { return nil }
        // Stay near the approach, without resting on a system-owned edge.
        let inset = min(48, floor(min(area.width, area.height) / 2))
        guard inset >= 1 else { return nil }
        let x = min(area.maxX - inset, max(area.minX + inset, floor(entry.x)))
        let y = min(area.maxY - inset, max(area.minY + inset, floor(entry.y)))
        let radius = min(inset, 24)
        let rect = NSRect(x: x - radius, y: y - radius, width: 2 * radius, height: 2 * radius)
        centerPoint = CGPoint(x: x, y: y)
        let bounds = display.bounds
        target = CGPoint(x: bounds.minX + (x - frame.minX) * bounds.width / frame.width,
                         y: bounds.minY + (frame.maxY - y) * bounds.height / frame.height)
        guard bounds.contains(target) else { return nil }
        self.selectCursor = selectCursor
        super.init(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        setFrame(rect, display: false)
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        animationBehavior = .none
        isReleasedWhenClosed = false
        canHide = false
        hidesOnDeactivate = false
        isOpaque = false
        hasShadow = false
        backgroundColor = .clear
        ignoresMouseEvents = false
        contentView?.addTrackingArea(NSTrackingArea(rect: .zero,
            options: [.inVisibleRect, .activeAlways, .mouseEnteredAndExited], owner: self, userInfo: nil))
    }

    func present() {
        presented = true
        orderFrontRegardless()
        display()
    }

    // WindowServer publishes the hit region asynchronously, including when
    // the application was hidden after pairing. Keep forwarding in the meantime.
    enum Update { case ready, unavailable, failed }

    func update(now: TimeInterval, park: (CGPoint) -> Bool) -> Update {
        guard presented else { return .unavailable }
        guard now >= nextCheck else { return .ready }
        nextCheck = now + (parked ? 0.125 : DesktopEdge.tickInterval)
        guard isVisible, NSWindow.windowNumber(at: centerPoint, belowWindowWithWindowNumber: 0) == windowNumber
        else {
            if let deadline { return now < deadline ? .ready : .unavailable }
            deadline = now + 1.5
            if parked { orderFrontRegardless() }
            return .ready
        }
        deadline = nil
        if !parked {
            selectCursor(Self.blank)
            guard park(target) else { selectCursor(.arrow); return .failed }
            parked = true
        }
        // Other apps may change the onscreen image without moving the cursor.
        refreshCursor()
        return .ready
    }

    override func mouseEntered(with event: NSEvent) { refreshCursor() }

    func refreshCursor() {
        guard parked, deadline == nil, isVisible else { return }
        selectCursor(Self.blank)
    }

    func dismiss() {
        guard presented else { return }
        presented = false
        orderOut(nil)
        if parked { selectCursor(.arrow) }
        parked = false
    }
}
