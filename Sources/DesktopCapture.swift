import AppKit

private extension CaptureScreen {
    static func current() -> [CaptureScreen] {
        NSScreen.screens.compactMap { screen in
            guard let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
            else { return nil }
            let bounds = CGDisplayBounds(id)
            guard !bounds.isEmpty, !screen.frame.isEmpty else { return nil }
            return CaptureScreen(id: id, frame: screen.frame, bounds: bounds)
        }
    }
}

/// A visible key window on A owns the input only while controlling B.
/// No global keyboard event tap. While on A, only the edge check runs.
private final class ControlWindow: NSWindow {
    let entryScreen: CaptureScreen
    override var canBecomeKey: Bool { true }

    init(screen: CaptureScreen) {
        entryScreen = screen
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        setFrame(screen.frame, display: false)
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
    private var screens: [CaptureScreen] = []
    private var window: ControlWindow?
    private var previousApp: NSRunningApplication?
    private var monitor: Any?
    private var stream: DesktopStream?
    private var deadline: TimeInterval = 0
    private var waitingForActivation = false
    private var fraction: CGFloat = 0.5
    private var hidden = false
    private var detached = false
    var changed: (Bool) -> Void = { _ in }
    var activationFailed: () -> Void = {}

    init(session: Session) {
        self.session = session
    }

    func start() {
        screens = CaptureScreen.current()
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.tick() }
        timer = t
        RunLoop.main.add(t, forMode: .common)
    }

    func displaysChanged() {
        let current = CaptureScreen.current()
        guard current != screens else { return }
        screens = current
        edge = RightEdge()
        // Never warp to the former location of a disconnected display.
        leave(restore: false, reposition: false)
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
            } else if waitingForActivation && NSApp.isActive {
                // AppKit can restore the ordinary window first when A was
                // in the background. Finish the initial key-window request once.
                waitingForActivation = false
                window.makeKeyAndOrderFront(nil)
            }
        } else {
            let p = NSEvent.mouseLocation
            if let screen = edge.reached(p, in: screens, buttons: NSEvent.pressedMouseButtons, now: now) {
                enter(on: screen, at: screen.fraction(at: p))
            }
        }
    }

    func enter() {
        let p = NSEvent.mouseLocation
        guard let screen = screens.first(where: { $0.contains(p) }) else { return }
        enter(on: screen, at: 0.5)
    }

    private func enter(on screen: CaptureScreen, at fraction: CGFloat) {
        guard window == nil, timer != nil else { return }
        edge = RightEdge()
        self.fraction = fraction
        previousApp = NSApp.isActive ? nil : NSWorkspace.shared.frontmostApplication
        waitingForActivation = !NSApp.isActive
        deadline = ProcessInfo.processInfo.systemUptime + 1.5
        let overlay = ControlWindow(screen: screen)
        window = overlay
        overlay.delegate = self
        NSApp.activate(ignoringOtherApps: true)
        overlay.makeKeyAndOrderFront(nil)
    }

    private func capture(_ overlay: ControlWindow) {
        guard NSEvent.pressedMouseButtons == 0,
              overlay.entryScreen.contains(NSEvent.mouseLocation) else { return leave() }
        // Keep the cursor where the overlay received it. A warp to the
        // centre can contaminate the next relative mouse delta on macOS.
        hidden = CGDisplayHideCursor(overlay.entryScreen.id) == .success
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
        stream = DesktopStream(size: session.desktopSize, verticalFraction: fraction,
                               now: ProcessInfo.processInfo.systemUptime, doubleClickInterval: NSEvent.doubleClickInterval)
        changed(true)
        emit(stream?.begin(NSEvent.modifierFlags) ?? [])
    }

    private func emit(_ frames: [Frame]) {
        for f in frames where stream != nil {
            if f == .leave { return leave() }
            session.send(f)
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        // During activation the overlay can briefly lose key status. No
        // input is forwarded until both the window and app have focus.
        if stream != nil { leave(restore: false) }
    }

    func leave(restore: Bool = true, notify: Bool = true, reposition: Bool = true) {
        guard let overlay = window else { return }
        edge = RightEdge()
        window = nil
        overlay.delegate = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        let wasControlling = stream != nil
        fraction = stream?.verticalFraction ?? fraction
        stream = nil
        let screen = overlay.entryScreen
        if reposition && wasControlling && CGDisplayIsActive(screen.id) != 0 &&
           CGDisplayBounds(screen.id) == screen.bounds {
            CGWarpMouseCursorPosition(screen.returnPoint(fraction: fraction))
        }
        if detached { CGAssociateMouseAndMouseCursorPosition(1); detached = false }
        if hidden {
            CGDisplayShowCursor(CGDisplayIsActive(screen.id) != 0 ? screen.id : CGMainDisplayID())
            hidden = false
        }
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
