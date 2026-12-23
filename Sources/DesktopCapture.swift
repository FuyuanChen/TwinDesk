import AppKit
import Carbon.HIToolbox

private extension CaptureScreen {
    static func current() -> [CaptureScreen] {
        NSScreen.screens.compactMap { screen -> CaptureScreen? in
            guard let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
            else { return nil }
            let bounds = CGDisplayBounds(id)
            guard !bounds.isEmpty, !screen.frame.isEmpty else { return nil }
            return CaptureScreen(id: id, frame: screen.frame, bounds: bounds)
        }.sorted { $0.id < $1.id } // Focus can change the enumeration order without changing the layout.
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
    private let lease = DesktopCaptureLease()
    private let capsLock = DesktopCapsLock()
    private var timer: Timer?
    private var moveTimer: Timer?
    private var running = false
    private var watcher: DesktopEdgeWatcher?
    private var side: DesktopSide
    private var screens: [CaptureScreen] = []
    private var window: ControlWindow?
    private var handoff: DesktopHandoff?
    private var pendingMotion: DesktopPendingMotion?
    private var previousApp: NSRunningApplication?
    private var entryScreen: CaptureScreen?
    private var nextPermissionCheck: TimeInterval = 0
    private var backgroundEnabled: Bool
    var configuring = false {
        didSet {
            if configuring { leave() }
            watchEdge()
        }
    }
    private var monitor: Any?
    private var stream: DesktopStream?
    private var deadline: TimeInterval = 0
    private var fraction: CGFloat = 0.5
    private var panel: DesktopCursorPanel?
    private var pointer: DesktopPointerLock?
    var canEnter: () -> Bool = { true }
    var emergencyStop: (() -> Void)?
    var engaged: Bool { entryScreen != nil }
    var changed: (Bool) -> Void = { _ in }
    var activationFailed: (DesktopHandoff.Failure) -> Void = { _ in }

    init(session: Session, side: DesktopSide, backgroundEnabled: Bool) {
        self.session = session
        self.backgroundEnabled = backgroundEnabled
        self.side = side
    }

    func setBackgroundEnabled(_ enabled: Bool) {
        guard backgroundEnabled != enabled else { return }
        leave()
        backgroundEnabled = enabled
        watchEdge()
    }

    func resignFocus() {
        // A foreground disassociation stops being reliable on deactivation.
        // Never reactivate the previous app over a user's new focus choice.
        if backgroundEnabled {
            previousApp = nil
            if handoff != nil { leave() }
            return
        }
        leave()
        watcher?.stop()
        watcher = nil
    }

    @objc private func didActivate(_ note: Notification) {
        if let handoff, pendingMotion != nil { completeActivation(handoff) }
        if !backgroundEnabled && watcher == nil { watchEdge() }
    }

    func setSide(_ side: DesktopSide) {
        guard side != self.side else { return }
        leave()
        self.side = side
        watchEdge()
    }

    func start() {
        guard !running else { return }
        running = true
        NotificationCenter.default.addObserver(self, selector: #selector(didActivate),
                                                name: NSApplication.didBecomeActiveNotification, object: NSApp)
        screens = CaptureScreen.current()
        watchEdge()
    }

    private func watchEdge(returnedAt: TimeInterval? = nil) {
        watcher?.stop()
        watcher = nil
        guard running, entryScreen == nil, !configuring,
              backgroundEnabled || (NSApp.isActive && !NSApp.isHidden) else { return }
        watcher = DesktopEdgeWatcher(side: side, screens: screens, returnedAt: returnedAt) { [weak self] source, screen in
            guard let self, self.watcher === source else { return }
            let p = NSEvent.mouseLocation
            guard screen.isOuterEdge(p, side: self.side, in: self.screens) else { return }
            self.enter(on: screen, at: screen.fraction(at: p))
        }
    }

    private func startControlTimer() {
        let t = Timer(timeInterval: DesktopEdge.tickInterval, repeats: true) { [weak self] _ in self?.tick() }
        timer = t
        RunLoop.main.add(t, forMode: .common)
    }

    // Keep the last movement of a burst from waiting for the next regular
    // timer poll. Never schedule a high-frequency timer while at rest.
    private func forward(_ event: NSEvent) {
        let frames = stream?.handle(event, now: ProcessInfo.processInfo.systemUptime,
                                    capsLock: capsLock.receive(event)) ?? []
        emit(frames)
        guard moveTimer == nil, stream?.movePending == true else { return }
        let t = Timer(fire: Date(timeIntervalSinceNow: DesktopStream.moveInterval),
                      interval: 0, repeats: false) { [weak self] _ in
            self?.moveTimer = nil
            guard self?.stream?.movePending == true else { return }
            self?.tick()
        }
        moveTimer = t
        RunLoop.main.add(t, forMode: .common)
    }

    func displaysChanged() {
        let current = CaptureScreen.current()
        guard current != screens else { return }
        screens = current
        // Never warp to the former location of a disconnected display.
        leave(reposition: false)
        watchEdge()
    }

    private func tick() {
        guard !configuring else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if IsSecureEventInputEnabled() { return interrupted(.secureInput) }
        if let handoff {
            guard handoff.active else { return interrupted(DesktopHandoff.blocker ?? .disabled) }
            if pendingMotion != nil { return completeActivation(handoff) }
            guard NSApp.isActive && !NSApp.isHidden else { return leave() }
            if now >= nextPermissionCheck || capsLock.pending {
                nextPermissionCheck = now + 0.125
                if let reason = DesktopHandoff.blocker { return interrupted(reason) }
            }
            if let panel {
                let outcome = panel.update(now: now, park: handoff.parkCursor)
                guard self.handoff === handoff else { return }
                switch outcome {
                case .ready: break
                case .unavailable:
                    // A Space change may obscure just the cosmetic panel.
                    // Keep the event filter and the verified position lock.
                    self.panel = nil
                    handoff.panelLost()
                    panel.dismiss()
                case .failed: return interrupted(.cursor)
                }
            }
            guard self.handoff === handoff else { return }
            guard handoff.checkCursor() else { return interrupted(.cursor) }
            capsLock.tick()
            emit(stream?.flush(now: now) ?? [])
        } else if let window {
            if stream != nil {
                guard window.isKeyWindow, NSApp.isActive else { return leave() }
                capsLock.tick()
                emit(stream?.flush(now: now) ?? [])
            } else if now > deadline {
                leave()
                activationFailed(.foreground)
            } else if window.isKeyWindow, NSApp.isActive {
                capture(window)
            }
        }
    }

    func enter() {
        let p = NSEvent.mouseLocation
        guard let screen = screens.first(where: { $0.contains(p) }) else { return }
        enter(on: screen, at: 0.5)
    }

    private func enter(on screen: CaptureScreen, at fraction: CGFloat) {
        guard entryScreen == nil, running, !configuring, canEnter(), NSEvent.pressedMouseButtons == 0 else { return }
        // A display notification can be queued behind an edge callback.
        // Drop that crossing when an unplug or rearrangement changed its seam.
        guard screens == CaptureScreen.current() else { return displaysChanged() }
        guard !IsSecureEventInputEnabled() else { return activationFailed(.secureInput) }
        // Revocation or an explicit foreground-only choice must not turn an
        // edge gesture in another app into a forced focus switch.
        let foreground = NSApp.isActive && !NSApp.isHidden && NSApp.keyWindow?.isVisible == true &&
            NSApp.keyWindow?.isMiniaturized == false
        guard lease.acquire(background: backgroundEnabled, foreground: foreground) else { return }
        guard DesktopPointerLock.shared.recover() else {
            lease.release()
            return activationFailed(.restore)
        }
        watcher?.stop()
        watcher = nil
        self.fraction = fraction
        entryScreen = screen
        if backgroundEnabled {
            startHandoff(on: screen)
            return
        }
        let overlay = ControlWindow(screen: screen, at: NSEvent.mouseLocation)
        guard running, entryScreen == screen, !configuring, window == nil else { return }
        window = overlay
        overlay.delegate = self
        overlay.makeKeyAndOrderFront(nil)
        guard window === overlay, running else { return }
        deadline = ProcessInfo.processInfo.systemUptime + 1.5
        startControlTimer()
        if NSApp.isActive && overlay.isKeyWindow { capture(overlay) }
    }

    private func startHandoff(on screen: CaptureScreen) {
        guard let display = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == screen.id
        }), let panel = DesktopCursorPanel(on: screen, visibleFrame: display.visibleFrame, at: NSEvent.mouseLocation),
              let cursor = DesktopCursorAnchor(on: screen)
        else { return interrupted(.cursor) }
        let transfer = DesktopHandoff(cursor: cursor)
        transfer.waitingForActivation = { [weak self] in
            self?.pendingMotion != nil && (!NSApp.isActive || NSApp.isHidden)
        }
        transfer.deliver = { [weak self, weak transfer] event in
            guard let self, let transfer, self.handoff === transfer else { return }
            if self.pendingMotion != nil {
                if NSApp.isActive && !NSApp.isHidden { self.completeActivation(transfer) }
                guard self.handoff === transfer else { return }
                if self.pendingMotion != nil {
                    if self.pendingMotion?.append(event) != true { self.interrupted(.foreground) }
                    return
                }
            }
            guard self.stream != nil, NSApp.isActive, !NSApp.isHidden else { return self.leave() }
            self.forward(event)
        }
        transfer.finish = { [weak self, weak transfer] reason in
            guard let self, let transfer, self.handoff === transfer else { return }
            switch reason {
            case .disconnect: self.disconnect()
            case .unavailable(let reason): self.interrupted(reason)
            default: self.leave()
            }
        }
        if let reason = transfer.start() { return interrupted(reason) }
        guard running, entryScreen == screen, !configuring, handoff == nil else {
            transfer.stop()
            return
        }
        handoff = transfer
        pendingMotion = DesktopPendingMotion(now: ProcessInfo.processInfo.systemUptime)
        // AppKit must own activation before we can hide and disconnect
        // the system cursor. Never bring the ordinary setup window forward.
        if !NSApp.isActive || NSApp.isHidden {
            let front = NSWorkspace.shared.frontmostApplication
            if front != .current { previousApp = front }
            for setupWindow in NSApp.windows where setupWindow.contentView is Desk && !setupWindow.isMiniaturized {
                setupWindow.orderOut(nil)
            }
            if NSApp.isHidden { NSApp.unhideWithoutActivation() }
        }
        guard handoff === transfer, running else { return }
        self.panel = panel
        panel.present()
        // AppKit may process a disconnect or focus change while ordering
        // a window. Do not acquire the mouse after the owner has gone.
        guard handoff === transfer, self.panel === panel, running else { return }
        startControlTimer()
        if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
        completeActivation(transfer)
    }

    private func completeActivation(_ transfer: DesktopHandoff) {
        guard handoff === transfer, let pendingMotion, panel != nil, running else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now < pendingMotion.deadline else { return interrupted(.foreground) }
        guard NSApp.isActive && !NSApp.isHidden else { return }
        if let reason = DesktopHandoff.blocker { return interrupted(reason) }
        guard transfer.active else { return interrupted(.disabled) }
        let lock = DesktopPointerLock.shared
        guard lock.acquireForTransfer(foreground: NSApp.isActive && !NSApp.isHidden) else {
            return interrupted(lock.recover() ? .cursor : .restore)
        }
        pointer = lock
        transfer.didDetach()
        guard transfer.checkCursor() else { return interrupted(.cursor) }
        self.pendingMotion = nil
        nextPermissionCheck = now + 0.125
        beginStream()
        if handoff === transfer, pendingMotion.offset != .zero {
            emit(stream?.move(dx: pendingMotion.offset.x, dy: pendingMotion.offset.y, now: now) ?? [])
        }
    }

    private func interrupted(_ reason: DesktopHandoff.Failure) {
        // Losing the anchor isn't a crossing. Release A where it is.
        leave(reposition: reason != .cursor, failure: reason)
    }

    private func disconnect() {
        if let emergencyStop { emergencyStop() }
        else { session.disconnect() }
    }

    private func capture(_ overlay: ControlWindow) {
        guard window === overlay, stream == nil else { return }
        let point = NSEvent.mouseLocation
        guard NSEvent.pressedMouseButtons == 0, overlay.entryScreen.contains(point) else { return leave() }
        guard overlay.receivesMouse(at: point) else { return }
        // Keep the cursor where the overlay received it. A warp to the
        // centre can contaminate the next relative mouse delta on macOS.
        let lock = DesktopPointerLock.shared
        guard lock.acquireForTransfer(foreground: NSApp.isActive && !NSApp.isHidden && overlay.isKeyWindow)
        else { return interrupted(lock.recover() ? .cursor : .restore) }
        pointer = lock
        guard overlay.receivesMouse(at: NSEvent.mouseLocation) else { return leave() }
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged,
            .rightMouseDown, .rightMouseUp, .rightMouseDragged, .otherMouseDown, .otherMouseUp,
            .otherMouseDragged, .scrollWheel, .keyDown, .keyUp, .flagsChanged]
        monitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            guard let self, let window = self.window, window.isKeyWindow, NSApp.isActive,
                  self.stream != nil, event.window == nil || event.window === window else { return event }
            if IsSecureEventInputEnabled() {
                self.interrupted(.secureInput)
                return event
            }
            if event.type == .keyDown {
                let route = DesktopHandoff.route(.keyDown, code: Int64(event.keyCode),
                    flags: CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue)), secure: false)
                if route == .disconnect { self.disconnect(); return nil }
                if route == .system { self.leave(); return event }
            }
            self.forward(event)
            return nil
        }
        guard monitor != nil else { return session.stop("无法接收本机输入，已结束控制") }
        beginStream()
    }

    private func beginStream() {
        stream = DesktopStream(size: session.desktopSize, verticalFraction: fraction,
                               now: ProcessInfo.processInfo.systemUptime, side: side,
                               doubleClickInterval: NSEvent.doubleClickInterval)
        changed(true)
        let flags = NSEvent.ModifierFlags(rawValue: UInt(CGEventSource.flagsState(.combinedSessionState).rawValue))
        emit(stream?.begin(capsLock.begin(flags)) ?? [])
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
        if let window, window === (notification.object as? NSWindow), stream != nil { leave() }
    }

    private func leave(notify: Bool = true, reposition: Bool = true, failure: DesktopHandoff.Failure? = nil) {
        guard let screen = entryScreen else { return }
        let prior = previousApp
        previousApp = nil
        pendingMotion = nil
        entryScreen = nil
        let wasControlling = stream != nil
        if wasControlling {
            let restore = capsLock.pending && !IsSecureEventInputEnabled() &&
                (handoff.map { $0.active && AXIsProcessTrusted() } ?? (NSApp.isActive && window?.isKeyWindow == true))
            capsLock.end(allowRestore: restore)
        }
        timer?.invalidate()
        timer = nil
        moveTimer?.invalidate()
        moveTimer = nil
        handoff?.stop()
        handoff = nil
        let overlay = window
        window = nil
        overlay?.delegate = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        let edgeFrame = stream?.edgeFrame
        let destination = reposition && CGDisplayIsActive(screen.id) != 0 &&
            CGDisplayBounds(screen.id) == screen.bounds ? stream?.returnPoint(on: screen) : nil
        stream = nil
        if wasControlling && notify {
            // Ask B to hide as soon as the edge has been reached. Queue
            // the two ordered frames without waiting for a network reply.
            if let edgeFrame { session.send(edgeFrame) }
            session.send(.leave)
        }
        panel?.dismiss()
        panel = nil
        let restored = pointer?.release(to: destination) ?? true
        pointer = nil
        overlay?.orderOut(nil)
        lease.release()
        if let prior, !prior.isTerminated, !prior.isHidden, !configuring,
           NSApp.isActive, NSWorkspace.shared.frontmostApplication == .current {
            if #available(macOS 14, *) {
                NSApp.yieldActivation(to: prior)
                prior.activate(from: .current, options: [])
            } else {
                prior.activate(options: [])
            }
        }
        if wasControlling && notify { changed(false) }
        if !restored { activationFailed(.restore) }
        else if let failure { activationFailed(failure) }
        else if wasControlling && notify && capsLock.failed { activationFailed(.capsLock) }
        watchEdge(returnedAt: wasControlling ? ProcessInfo.processInfo.systemUptime : nil)
    }

    func stop() {
        NotificationCenter.default.removeObserver(self, name: NSApplication.didBecomeActiveNotification, object: nil)
        running = false
        watcher?.stop()
        watcher = nil
        timer?.invalidate()
        timer = nil
        leave(notify: false)
    }
}
