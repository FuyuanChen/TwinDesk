import AppKit
import Carbon.HIToolbox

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
    private var handoff: DesktopHandoff?
    private var entryScreen: CaptureScreen?
    private var nextPermissionCheck: TimeInterval = 0
    private var backgroundEnabled: Bool
    var configuring = false {
        didSet {
            if configuring { leave(restore: false) }
            edge = DesktopEdge(side: edge.side)
        }
    }
    private var previousApp: NSRunningApplication?
    private var monitor: Any?
    private var stream: DesktopStream?
    private var deadline: TimeInterval = 0
    private var waitingForActivation = false
    private var fraction: CGFloat = 0.5
    private var hidden = false
    private var detached = false
    var changed: (Bool) -> Void = { _ in }
    var activationFailed: (String) -> Void = { _ in }

    init(session: Session, side: DesktopSide, backgroundEnabled: Bool) {
        self.session = session
        self.backgroundEnabled = backgroundEnabled
        edge = DesktopEdge(side: side)
    }

    func setBackgroundEnabled(_ enabled: Bool) {
        guard backgroundEnabled != enabled else { return }
        leave(restore: false)
        edge = DesktopEdge(side: edge.side)
        backgroundEnabled = enabled
    }

    func resignFocus() {
        if handoff == nil { leave(restore: false) }
    }

    func setSide(_ side: DesktopSide) {
        guard side != edge.side else { return }
        leave(restore: false)
        edge = DesktopEdge(side: side)
    }

    func start() {
        screens = CaptureScreen.current()
        let t = Timer(timeInterval: DesktopEdge.tickInterval, repeats: true) { [weak self] _ in self?.tick() }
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
        guard !configuring else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if let handoff {
            guard handoff.active else { return interrupted() }
            if now >= nextPermissionCheck {
                nextPermissionCheck = now + 0.25
                guard AXIsProcessTrusted(), !IsSecureEventInputEnabled() else { return interrupted() }
            }
            emit(stream?.flush(now: now) ?? [])
        } else if let window {
            if stream != nil {
                guard window.isKeyWindow, NSApp.isActive else { return leave(restore: false) }
                emit(stream?.flush(now: now) ?? [])
            } else if now > deadline {
                leave(restore: false)
                activationFailed("未能激活控制窗口，请在 A 开启「后台与快捷键」或点击「立即控制 Mac B」。")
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
        guard entryScreen == nil, timer != nil, !configuring, NSEvent.pressedMouseButtons == 0 else { return }
        edge = DesktopEdge(side: edge.side)
        self.fraction = fraction
        entryScreen = screen
        if backgroundEnabled {
            startHandoff(on: screen)
            return
        }
        previousApp = NSApp.isActive ? nil : NSWorkspace.shared.frontmostApplication
        waitingForActivation = !NSApp.isActive
        deadline = ProcessInfo.processInfo.systemUptime + 1.5
        let overlay = ControlWindow(screen: screen, at: NSEvent.mouseLocation)
        window = overlay
        overlay.delegate = self
        overlay.makeKeyAndOrderFront(nil)
        if !NSApp.isActive {
            if #available(macOS 14, *) { NSApp.activate() }
            else { NSApp.activate(ignoringOtherApps: true) }
        }
        if NSApp.isActive && overlay.isKeyWindow { capture(overlay) }
    }

    private func startHandoff(on screen: CaptureScreen) {
        let transfer = DesktopHandoff()
        transfer.deliver = { [weak self] event in
            guard let self, self.handoff != nil, self.stream != nil else { return }
            let frames = self.stream?.handle(event, now: ProcessInfo.processInfo.systemUptime) ?? []
            self.emit(frames)
        }
        transfer.finish = { [weak self] reason in
            guard let self else { return }
            switch reason {
            case .disconnect: self.session.stop("已紧急断开桌面控制")
            case .unavailable: self.interrupted()
            default: self.leave(restore: false)
            }
        }
        guard transfer.start() else { return interrupted() }
        handoff = transfer
        nextPermissionCheck = ProcessInfo.processInfo.systemUptime + 0.25
        // The session filter consumes local pointer events even when the
        // window server only allows foreground apps to hide the cursor.
        hidden = CGDisplayHideCursor(screen.id) == .success
        beginStream()
    }

    private func interrupted() {
        leave(restore: false)
        activationFailed("后台控制不可用，已交还 A。请检查 A 的辅助功能权限、退出安全输入，再重新移入。")
    }

    private func capture(_ overlay: ControlWindow) {
        guard window === overlay, stream == nil else { return }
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
        beginStream()
    }

    private func beginStream() {
        stream = DesktopStream(size: session.desktopSize, verticalFraction: fraction,
                               now: ProcessInfo.processInfo.systemUptime, side: edge.side,
                               doubleClickInterval: NSEvent.doubleClickInterval)
        changed(true)
        let flags = NSEvent.ModifierFlags(rawValue: UInt(CGEventSource.flagsState(.combinedSessionState).rawValue))
        emit(stream?.begin(flags) ?? [])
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
        if window != nil && stream != nil { leave(restore: false) }
    }

    func leave(restore: Bool = true, notify: Bool = true, reposition: Bool = true) {
        guard let screen = entryScreen else { return }
        entryScreen = nil
        edge = DesktopEdge(side: edge.side)
        handoff?.stop()
        handoff = nil
        let overlay = window
        window = nil
        overlay?.delegate = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        let wasControlling = stream != nil
        fraction = stream?.verticalFraction ?? fraction
        stream = nil
        if reposition && wasControlling && CGDisplayIsActive(screen.id) != 0 &&
           CGDisplayBounds(screen.id) == screen.bounds {
            CGWarpMouseCursorPosition(screen.returnPoint(fraction: fraction, side: edge.side))
        }
        if detached { CGAssociateMouseAndMouseCursorPosition(1); detached = false }
        if hidden {
            CGDisplayShowCursor(CGDisplayIsActive(screen.id) != 0 ? screen.id : CGMainDisplayID())
            hidden = false
        }
        overlay?.orderOut(nil)
        if restore, NSApp.isActive, let previousApp {
            if #available(macOS 14, *) { NSApp.yieldActivation(to: previousApp) }
            previousApp.activate(options: [])
        }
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
