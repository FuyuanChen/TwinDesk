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

/// The local cursor stays fixed during control. Only the small area under it
/// needs to receive events. The status item remains available on both Macs.
final class ControlWindow: NSWindow {
    let entryScreen: CaptureScreen
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    private static func area(at point: CGPoint, on screen: CaptureScreen) -> CGRect {
        let frame = screen.frame
        let size: CGFloat = 16
        return CGRect(x: min(frame.maxX - size, max(frame.minX, floor(point.x) - size / 2)),
                      y: min(frame.maxY - size, max(frame.minY, floor(point.y) - size / 2)),
                      width: size, height: size)
    }

    init(screen: CaptureScreen, at point: CGPoint) {
        entryScreen = screen
        let area = Self.area(at: point, on: screen)
        super.init(contentRect: area, styleMask: .borderless, backing: .buffered, defer: false)
        setFrame(area, display: false)
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        animationBehavior = .none
        isReleasedWhenClosed = false
        isOpaque = false
        hasShadow = false
        backgroundColor = .clear
        ignoresMouseEvents = false
        acceptsMouseMovedEvents = true
    }

    func receivesMouse(at point: CGPoint) -> Bool {
        // The pointer can move while AppKit activates the window. Verify the
        // window server's actual hit target before forwarding any input.
        let area = Self.area(at: point, on: entryScreen)
        if frame.origin != area.origin { setFrameOrigin(area.origin) }
        return NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0) == windowNumber
    }
}

final class DesktopCapture: NSObject, NSWindowDelegate {
    private let session: Session
    private var timer: Timer?
    private var edge: DesktopEdge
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

    init(session: Session, side: DesktopSide) {
        self.session = session
        edge = DesktopEdge(side: side)
    }

    func setSide(_ side: DesktopSide) {
        guard side != edge.side else { return }
        leave(restore: false)
        edge = DesktopEdge(side: side)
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
        edge = DesktopEdge(side: edge.side)
        // Never warp to the former location of a disconnected display.
        leave(restore: false, reposition: false)
    }

    private func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        if let window {
            if stream != nil {
                guard window.isKeyWindow, NSApp.isActive else { return leave(restore: false) }
                emit(stream?.flush(now: now) ?? [])
            } else if now > deadline {
                leave(restore: false)
                activationFailed()
            } else if window.isKeyWindow, NSApp.isActive {
                capture(window)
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
        edge = DesktopEdge(side: edge.side)
        self.fraction = fraction
        previousApp = NSApp.isActive ? nil : NSWorkspace.shared.frontmostApplication
        waitingForActivation = !NSApp.isActive
        deadline = ProcessInfo.processInfo.systemUptime + 1.5
        let overlay = ControlWindow(screen: screen, at: NSEvent.mouseLocation)
        window = overlay
        overlay.delegate = self
        overlay.makeKeyAndOrderFront(nil)
        if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
    }

    private func capture(_ overlay: ControlWindow) {
        let point = NSEvent.mouseLocation
        guard NSEvent.pressedMouseButtons == 0, overlay.entryScreen.contains(point) else { return leave() }
        guard overlay.receivesMouse(at: point) else { return }
        // Keep the cursor where the overlay received it. A warp to the
        // centre can contaminate the next relative mouse delta on macOS.
        hidden = CGDisplayHideCursor(overlay.entryScreen.id) == .success
        detached = CGAssociateMouseAndMouseCursorPosition(0) == .success
        guard hidden, detached else { return session.stop("无法接管本机指针，已结束控制") }
        guard overlay.receivesMouse(at: NSEvent.mouseLocation) else { return leave() }
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged,
            .rightMouseDown, .rightMouseUp, .rightMouseDragged, .otherMouseDown, .otherMouseUp,
            .otherMouseDragged, .scrollWheel, .keyDown, .keyUp, .flagsChanged]
        monitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            guard let self, let window = self.window, window.isKeyWindow, NSApp.isActive,
                  self.stream != nil, event.window == nil || event.window === window else { return event }
            let frames = self.stream?.handle(event, now: ProcessInfo.processInfo.systemUptime) ?? []
            self.emit(frames)
            return nil
        }
        guard monitor != nil else { return session.stop("无法接收本机输入，已结束控制") }
        stream = DesktopStream(size: session.desktopSize, verticalFraction: fraction,
                               now: ProcessInfo.processInfo.systemUptime, side: edge.side,
                               doubleClickInterval: NSEvent.doubleClickInterval)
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
        edge = DesktopEdge(side: edge.side)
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
            CGWarpMouseCursorPosition(screen.returnPoint(fraction: fraction, side: edge.side))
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
