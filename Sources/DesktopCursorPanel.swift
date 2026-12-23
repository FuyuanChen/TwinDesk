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
    private var untilMoved: ((Bool) -> Void)?
    private var presented = false
    private var nextCheck: TimeInterval = 0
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
        // Leave room for fast physical samples in any direction before the
        // session tap pins the pointer again. Never cover the whole display.
        let x = floor(area.midX)
        let y = floor(area.midY)
        let radius = min(128, floor(min(area.width, area.height) / 2) - 1)
        guard radius >= 1 else { return nil }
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
        acceptsMouseMovedEvents = true
        contentView?.addTrackingArea(NSTrackingArea(rect: .zero,
            options: [.inVisibleRect, .activeAlways, .mouseEnteredAndExited, .mouseMoved], owner: self, userInfo: nil))
    }

    func present() {
        presented = true
        orderFrontRegardless()
        display()
    }

    // WindowServer publishes a new hit region asynchronously. Never
    // forward into a covered panel or keep forwarding after it loses hits.
    enum Update { case waiting, ready, unavailable, failed }

    func update(now: TimeInterval, park: (CGPoint) -> Bool) -> Update {
        guard presented else { return .unavailable }
        guard now >= nextCheck else { return parked ? .ready : .waiting }
        nextCheck = now + (parked ? 1.0 / 60 : DesktopEdge.tickInterval)
        guard isVisible, !isKeyWindow, !isMainWindow,
              NSWindow.windowNumber(at: centerPoint, belowWindowWithWindowNumber: 0) == windowNumber
        else { return parked ? .unavailable : .waiting }
        if !parked {
            selectCursor(Self.blank)
            guard park(target) else { selectCursor(.arrow); return .failed }
            parked = true
        }
        // A warp need not generate a tracking event. Set the cursor explicitly
        // after arrival and reassert it if another application changes it.
        refreshCursor()
        return .ready
    }

    override func mouseEntered(with event: NSEvent) { refreshCursor() }
    override func mouseMoved(with event: NSEvent) { refreshCursor() }

    // Only used if Quartz refused a counted hide. A physical move can
    // clear this flag, so renew it with the image while we own the point.
    func hideUntilMoved(using change: @escaping (Bool) -> Void) {
        guard presented, parked, untilMoved == nil else { return }
        untilMoved = change
        change(true)
    }

    func refreshCursor() {
        guard presented, parked, isVisible else { return }
        selectCursor(Self.blank)
        untilMoved?(true)
    }

    func dismiss() {
        guard presented else { return }
        presented = false
        untilMoved?(false)
        untilMoved = nil
        orderOut(nil)
        if parked { selectCursor(.arrow) }
        parked = false
    }
}
