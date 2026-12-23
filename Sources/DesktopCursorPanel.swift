import AppKit

/// Put a nonactivating blank cursor window under the pointer. The input
/// tap and the fixed Quartz point remain independent of window stacking.
final class DesktopCursorPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    let hitPoint: CGPoint // AppKit coordinates of the exact Quartz entry point
    private let selectCursor: (NSCursor) -> Void
    private var untilMoved: ((Bool) -> Void)?
    private var presented = false
    private var nextCheck: TimeInterval = 0
    private(set) var ownsPoint = false
    private var selectedBlank = false

    static let blank = NSCursor(image: NSImage(size: NSSize(width: 16, height: 16),
                                               flipped: false) { rect in
        NSColor.clear.setFill()
        rect.fill(using: .copy)
        return true
    }, hotSpot: .zero)

    init?(on display: CaptureScreen, at point: CGPoint,
          selectCursor: @escaping (NSCursor) -> Void = { $0.set() }) {
        let frame = display.frame
        let bounds = display.bounds
        guard !frame.isEmpty, !bounds.isEmpty, bounds.contains(point) else { return nil }
        // Translate the one immutable Quartz sample, including scaled
        // displays with negative origins. Only the window moves inward.
        let x = frame.minX + (point.x - bounds.minX) * frame.width / bounds.width
        let y = frame.maxY - (point.y - bounds.minY) * frame.height / bounds.height
        hitPoint = CGPoint(x: x, y: y)
        let size = min(128, frame.width, frame.height)
        let rect = NSRect(x: min(frame.maxX - size, max(frame.minX, floor(x - size / 2))),
                          y: min(frame.maxY - size, max(frame.minY, floor(y - size / 2))),
                          width: size, height: size)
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

    // A Dock animation, Space switch or delayed WindowServer update can
    // obscure the panel without disabling the event tap. Only change the
    // cursor image while this window actually owns the hit.
    func update(now: TimeInterval) {
        guard presented, now >= nextCheck else { return }
        nextCheck = now + (ownsPoint ? 1.0 / 60 : DesktopEdge.tickInterval)
        ownsPoint = isVisible && !isKeyWindow && !isMainWindow &&
            NSWindow.windowNumber(at: hitPoint, belowWindowWithWindowNumber: 0) == windowNumber
        refreshCursor()
    }

    override func mouseEntered(with event: NSEvent) { refreshCursor() }
    override func mouseMoved(with event: NSEvent) { refreshCursor() }

    // Only used if Quartz refused a counted hide. A physical move can
    // clear this flag, so renew it with the image while we own the point.
    func hideUntilMoved(using change: @escaping (Bool) -> Void) {
        guard presented, untilMoved == nil else { return }
        untilMoved = change
        change(true)
    }

    func refreshCursor() {
        guard presented else { return }
        if ownsPoint && isVisible {
            selectCursor(Self.blank)
            selectedBlank = true
        }
        untilMoved?(true)
    }

    func dismiss() {
        guard presented else { return }
        presented = false
        untilMoved?(false)
        untilMoved = nil
        orderOut(nil)
        if selectedBlank { selectCursor(.arrow) }
        selectedBlank = false
        ownsPoint = false
    }
}
