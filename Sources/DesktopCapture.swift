import AppKit

/// A visible key window on A owns the input only while controlling B.
/// No global keyboard event tap. While on A, only the edge check runs.
private final class ControlWindow: NSWindow {
    override var canBecomeKey: Bool { true }

    init(screen: NSScreen) {
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        isReleasedWhenClosed = false
        isOpaque = false
        hasShadow = false
        backgroundColor = NSColor.black.withAlphaComponent(0.17)
        acceptsMouseMovedEvents = true
        let label = NSTextField(labelWithString: "正在控制 Mac B     ·     向左移出 B 或按 Esc 返回")
        label.textColor = .white
        label.font = .systemFont(ofSize: 16, weight: .semibold)
        label.alignment = .center
        label.sizeToFit()
        let badge = NSView(frame: NSRect(x: 0, y: 0, width: label.frame.width + 48, height: 50))
        badge.wantsLayer = true
        badge.layer?.backgroundColor = NSColor(calibratedWhite: 0.08, alpha: 0.93).cgColor
        badge.layer?.cornerRadius = 16
        label.setFrameOrigin(NSPoint(x: 24, y: (50 - label.frame.height) / 2))
        badge.addSubview(label)
        badge.setFrameOrigin(NSPoint(x: (frame.width - badge.frame.width) / 2, y: 44))
        contentView?.addSubview(badge)
    }
}

final class DesktopCapture: NSObject, NSWindowDelegate {
    private let session: Session
    private var timer: Timer?
    private var edge = RightEdge()
    private var window: ControlWindow?
    private var previousApp: NSRunningApplication?
    private var monitor: Any?
    private var stream: DesktopStream?
    private var deadline: TimeInterval = 0
    private var fraction: CGFloat = 0.5
    private var hidden = false
    private var detached = false
    var changed: (Bool) -> Void = { _ in }
    var activationFailed: () -> Void = {}

    init(session: Session) {
        self.session = session
    }

    func start() {
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.tick() }
        timer = t
        RunLoop.main.add(t, forMode: .common)
    }

    private func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        if let window {
            if stream != nil {
                guard window.isKeyWindow, NSApp.isActive else { return leave(restore: false) }
                emit(stream?.flush(now: now) ?? [])
            } else if window.isKeyWindow, NSApp.isActive {
                capture(window)
            } else if now > deadline {
                leave(restore: false)
                activationFailed()
            }
        } else if let screen = NSScreen.screens.first {
            let p = NSEvent.mouseLocation
            if edge.reached(p, in: screen.frame, buttons: NSEvent.pressedMouseButtons, now: now) {
                enter(at: (screen.frame.maxY - p.y) / screen.frame.height)
            }
        }
    }

    func enter(at fraction: CGFloat = 0.5) {
        guard window == nil, timer != nil, let screen = NSScreen.screens.first else { return }
        edge = RightEdge()
        self.fraction = fraction
        previousApp = NSApp.isActive ? nil : NSWorkspace.shared.frontmostApplication
        deadline = ProcessInfo.processInfo.systemUptime + 1.5
        let overlay = ControlWindow(screen: screen)
        window = overlay
        overlay.delegate = self
        NSApp.activate(ignoringOtherApps: true)
        overlay.makeKeyAndOrderFront(nil)
    }

    private func capture(_ overlay: ControlWindow) {
        guard NSEvent.pressedMouseButtons == 0 else { return leave() }
        let mid = CGPoint(x: overlay.frame.width / 2, y: overlay.frame.height / 2)
        guard CGWarpMouseCursorPosition(mid) == .success else {
            return session.stop("无法定位本机指针，已结束控制")
        }
        hidden = CGDisplayHideCursor(CGMainDisplayID()) == .success
        detached = CGAssociateMouseAndMouseCursorPosition(0) == .success
        guard hidden, detached else { return session.stop("无法接管本机指针，已结束控制") }
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged,
            .rightMouseDown, .rightMouseUp, .rightMouseDragged, .otherMouseDown, .otherMouseUp,
            .otherMouseDragged, .scrollWheel, .keyDown, .keyUp, .flagsChanged]
        monitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            guard let self, let window = self.window, window.isKeyWindow, NSApp.isActive,
                  self.stream != nil else { return event }
            let frames = self.stream?.handle(event, now: ProcessInfo.processInfo.systemUptime) ?? []
            self.emit(frames)
            return nil
        }
        guard monitor != nil else { return session.stop("无法接收本机输入，已结束控制") }
        stream = DesktopStream(size: session.desktopSize, verticalFraction: fraction, doubleClickInterval: NSEvent.doubleClickInterval)
        changed(true)
        emit(stream?.begin(NSEvent.modifierFlags) ?? [])
    }

    private func emit(_ frames: [Frame]) {
        for f in frames where stream != nil {
            if f == .leave { return leave() }
            session.send(f)
        }
    }

    func windowDidResignKey(_ notification: Notification) { leave(restore: false) }

    func leave(restore: Bool = true, notify: Bool = true) {
        guard let overlay = window else { return }
        window = nil
        overlay.delegate = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        let wasControlling = stream != nil
        fraction = stream?.verticalFraction ?? fraction
        stream = nil
        if detached { CGAssociateMouseAndMouseCursorPosition(1); detached = false }
        if hidden || wasControlling {
            let bounds = CGDisplayBounds(CGMainDisplayID())
            CGWarpMouseCursorPosition(CGPoint(x: bounds.width - 14, y: fraction * (bounds.height - 1)))
        }
        if hidden { CGDisplayShowCursor(CGMainDisplayID()); hidden = false }
        overlay.orderOut(nil)
        if restore, NSApp.isActive { previousApp?.activate(options: []) }
        previousApp = nil
        if wasControlling && notify {
            changed(false)
            session.send(.leave)
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        leave(notify: false)
    }
}
