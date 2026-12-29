import AppKit
import Carbon.HIToolbox

extension CaptureScreen {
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
    private let m240: M240Controller
    private var exclusive = false
    private var profile = M240SpeedProfile()
    private var profileScreen: CaptureScreen?
    private var adaptive = false
    private var reverseWheel = false
    private var temporaryHide = false
    private let capsLock = DesktopCapsLock()
    private var timer: Timer?
    private var moveTimer: Timer?
    private var running = false
    private var watcher: DesktopEdgeWatcher?
    private var side: DesktopSide
    private var screens: [CaptureScreen] = []
    private var window: ControlWindow?
    private var handoff: DesktopHandoff?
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
    private var landing: DesktopEntry = .manual
    private var panel: DesktopCursorPanel?
    private var pointer: DesktopPointerLock?
    var canEnter: () -> Bool = { true }
    var emergencyStop: (() -> Void)?
    var engaged: Bool { entryScreen != nil }
    var changed: (Bool) -> Void = { _ in }
    var activationFailed: (DesktopHandoff.Failure) -> Void = { _ in }

    init(session: Session, side: DesktopSide, backgroundEnabled: Bool, m240: M240Controller = .shared) {
        self.m240 = m240
        self.session = session
        self.backgroundEnabled = backgroundEnabled
        self.side = side
    }

    func setBackgroundEnabled(_ enabled: Bool) {
        guard backgroundEnabled != enabled else { return }
        leave()
        backgroundEnabled = enabled
        m240.register(self, eligible: running && enabled)
        watchEdge()
    }

    func resignFocus() {
        // The global tap and its nonactivating panel do not need key focus.
        guard !backgroundEnabled else { return }
        leave()
        watcher?.stop()
        watcher = nil
    }

    @objc private func didActivate(_ note: Notification) {
        if !backgroundEnabled && watcher == nil { watchEdge() }
    }

    func setSide(_ side: DesktopSide) {
        guard side != self.side else { return }
        leave()
        self.side = side
        profileScreen = nil
        watchEdge()
    }

    func start() {
        guard !running else { return }
        running = true
        m240.register(self, eligible: backgroundEnabled)
        NotificationCenter.default.addObserver(self, selector: #selector(didActivate),
                                                name: NSApplication.didBecomeActiveNotification, object: NSApp)
        NotificationCenter.default.addObserver(self, selector: #selector(mouseModeChanged),
                                                name: M240Controller.preferenceChanged, object: nil)
        screens = DesktopCaptureSystem.screens()
        watchEdge()
    }

    @objc private func mouseModeChanged(_ note: Notification) {
        if note.object as? M240Controller === m240 {
            profileScreen = nil
            watchEdge()
        }
    }

    private func watchEdge(returnedAt: TimeInterval? = nil) {
        watcher?.stop()
        watcher = nil
        guard running, entryScreen == nil, !configuring,
              backgroundEnabled || (NSApp.isActive && !NSApp.isHidden) else { return }
        watcher = DesktopEdgeWatcher(side: side, screens: screens, returnedAt: returnedAt,
                                     verifiedReentry: m240.enabled && backgroundEnabled) { [weak self] source, screen in
            guard let self, self.watcher === source else { return }
            let p = DesktopCaptureSystem.mouseLocation
            guard screen.isOuterEdge(p, side: self.side, in: self.screens) else { return }
            self.enter(on: screen, at: screen.fraction(at: p), crossing: source.crossing)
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
        flushPendingMove()
    }

    private func forwardMouse(_ report: M240Report) {
        guard exclusive, stream != nil, let handoff, DesktopCaptureSystem.active(handoff) else { return }
        guard !DesktopCaptureSystem.secure else { return interrupted(.secureInput) }
        let wheel = reverseWheel ? -report.wheel : report.wheel
        let now = ProcessInfo.processInfo.systemUptime
        let frames = stream?.handleM240(dx: report.dx, dy: report.dy, buttons: report.buttons,
                                         wheel: wheel, now: now, sampledAt: m240.motionTime) ?? []
        if report.dx != 0 || report.dy != 0 {
            m240.metrics?.motion(delay: now - m240.motionTime, adaptive: adaptive)
        }
        emit(frames)
        flushPendingMove()
    }

    private func flushPendingMove() {
        guard let delay = stream?.pendingDelay(now: ProcessInfo.processInfo.systemUptime) else {
            if adaptive {
                moveTimer?.invalidate()
                moveTimer = nil
            }
            return
        }
        guard moveTimer == nil else { return }
        let t = Timer(fire: Date(timeIntervalSinceNow: delay),
                      interval: 0, repeats: false) { [weak self] _ in
            self?.moveTimer = nil
            guard self?.stream?.movePending == true else { return }
            self?.tick()
        }
        moveTimer = t
        RunLoop.main.add(t, forMode: .common)
    }

    func displaysChanged() {
        let current = DesktopCaptureSystem.screens()
        guard current != screens else { return }
        screens = current
        profileScreen = nil
        // Never warp to the former location of a disconnected display.
        leave(reposition: false)
        watchEdge()
    }

    private func tick() {
        guard !configuring else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if DesktopCaptureSystem.secure { return interrupted(.secureInput) }
        if let handoff {
            guard DesktopCaptureSystem.active(handoff) else { return interrupted(DesktopCaptureSystem.blocker ?? .disabled) }
            if now >= nextPermissionCheck || capsLock.pending {
                nextPermissionCheck = now + 0.125
                if let reason = DesktopCaptureSystem.blocker { return interrupted(reason) }
            }
            panel?.update(now: now)
            guard self.handoff === handoff else { return }
            guard handoff.checkCursor() else {
                if exclusive { return leave(reposition: false, reason: .drift) }
                return interrupted(.cursor)
            }
            capsLock.tick()
            emit(stream?.flush(now: now) ?? [])
            if adaptive { flushPendingMove() }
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

    func returnLocal() { leave(reason: .escape) }

    func enter() {
        let p = DesktopCaptureSystem.mouseLocation
        guard let screen = screens.first(where: { $0.contains(p) }) else { return }
        enter(on: screen, at: 0.5, manual: true)
    }

    private func enter(on screen: CaptureScreen, at fraction: CGFloat, manual: Bool = false,
                       crossing: M240Travel = M240Travel()) {
        guard entryScreen == nil, running, !configuring, canEnter(), DesktopCaptureSystem.buttons == 0 else { return }
        // A display notification can be queued behind an edge callback.
        // Drop that crossing when an unplug or rearrangement changed its seam.
        guard screens == DesktopCaptureSystem.screens() else { return displaysChanged() }
        guard !DesktopCaptureSystem.secure else { return activationFailed(.secureInput) }
        // Revocation or an explicit foreground-only choice must not turn an
        // edge gesture in another app into a forced focus switch.
        let foreground = NSApp.isActive && !NSApp.isHidden && NSApp.keyWindow?.isVisible == true &&
            NSApp.keyWindow?.isMiniaturized == false
        guard lease.acquire(background: backgroundEnabled, foreground: foreground) else { return }
        guard DesktopCaptureSystem.pointer.recover() else {
            lease.release()
            return activationFailed(.restore)
        }
        watcher?.stop()
        watcher = nil
        self.fraction = fraction
        landing = .manual
        entryScreen = screen
        if backgroundEnabled {
            startHandoff(on: screen, manual: manual, crossing: crossing)
            return
        }
        let overlay = ControlWindow(screen: screen, at: DesktopCaptureSystem.mouseLocation)
        guard running, entryScreen == screen, !configuring, window == nil else { return }
        window = overlay
        overlay.delegate = self
        overlay.makeKeyAndOrderFront(nil)
        guard window === overlay, running else { return }
        deadline = ProcessInfo.processInfo.systemUptime + 1.5
        startControlTimer()
        if NSApp.isActive && overlay.isKeyWindow { capture(overlay) }
    }

    private func startHandoff(on screen: CaptureScreen, manual: Bool, crossing: M240Travel) {
        if let reason = DesktopCaptureSystem.blocker { return interrupted(reason) }
        var resolved: M240Travel.Landing?
        let result = m240.begin(direction: manual ? 0 : (side == .left ? -1 : 1),
                                report: { [weak self] in self?.forwardMouse($0) },
                                interrupted: { [weak self] in
            guard let self, self.exclusive else { return }
            self.leave(reposition: false, failure: .disabled, reason: self.m240.expired ? .timeout : .worker)
        })
        switch result {
        case .skip:
            return leave(reposition: false)
        case .exclusive:
            exclusive = true
            reverseWheel = m240.reverseWheel
            let p = DesktopCaptureSystem.mouseLocation
            guard DesktopCaptureSystem.buttons == 0, running, !configuring,
                  !DesktopCaptureSystem.secure,
                  manual || screen.isOuterEdge(p, side: side, in: screens) else {
                return leave(reposition: false)
            }
            if !manual {
                let result = crossing.resolve(side: side, on: screen, at: p, samples: m240.approach,
                                              now: ProcessInfo.processInfo.systemUptime)
                fraction = result.fraction
                landing = result.entry(forHeight: session.desktopSize.height)
                resolved = result
            }
        case .ordinary: break
        }
        guard let cursor = DesktopCaptureSystem.anchor(on: screen) else { return interrupted(.cursor) }
        if !exclusive {
            guard let panel = DesktopCaptureSystem.panel(on: screen, at: cursor.point) else {
                return interrupted(.cursor)
            }
            self.panel = panel
        }
        let transfer = DesktopHandoff(cursor: cursor)
        if exclusive {
            transfer.isolatePointer { [weak self] in self?.leave(reposition: false, reason: .pointer) }
        }
        transfer.deliver = { [weak self, weak transfer] event in
            guard let self, let transfer, self.handoff === transfer, self.stream != nil else { return }
            self.forward(event)
        }
        transfer.finish = { [weak self, weak transfer] reason in
            guard let self, let transfer, self.handoff === transfer else { return }
            switch reason {
            case .disconnect: self.disconnect()
            case .unavailable(let reason): self.interrupted(reason)
            case .returnLocal: self.leave(reason: .escape)
            default: self.leave(reason: .system)
            }
        }
        if let reason = DesktopCaptureSystem.start(transfer) { return interrupted(reason) }
        guard running, entryScreen == screen, !configuring, handoff == nil else {
            transfer.stop()
            return
        }
        handoff = transfer
        let lock = DesktopCaptureSystem.pointer
        // The worker keeps hardware movement away from A. A temporary hide
        // automatically clears on physical motion even if the app hangs while
        // the worker releases the device. Never leave a counted hide behind.
        lock.acquire(detach: !exclusive && NSApp.isActive && !NSApp.isHidden, hide: !exclusive)
        if exclusive {
            DesktopCaptureSystem.hideUntilMoved(true)
            temporaryHide = true
        }
        pointer = lock
        nextPermissionCheck = ProcessInfo.processInfo.systemUptime + 0.125
        // The keyboard tap remains in both modes. Only ordinary mouse
        // capture uses a transparent cursor panel.
        if exclusive && m240.adaptiveMotion {
            if profileScreen != screen { profile = M240SpeedProfile() }
            profileScreen = screen
            if let sample = resolved?.calibration {
                profile.observe(speed: sample.speed, gain: sample.gain)
                m240.metrics?.speedSamples += 1
            }
            adaptive = true
            m240.metrics?.learnedBands = profile.learned
        }
        startControlTimer()
        beginStream(calibration: resolved?.calibration)
        // Count entry only once the local stream has submitted its first
        // frame. A grant alone does not imply forwarding or B reception.
        guard handoff === transfer, running, stream != nil else { return }
        if exclusive {
            m240.metrics?.started(resolved?.estimate, gain: resolved?.gain ?? 1, extra: resolved?.overflow ?? 0)
            if let result = resolved {
                let label = result.estimate == .uncertain ? "时序不确定" : "上次触边"
                m240.landingStatus = result.measured ?
                    String(format: "%@ · 余量 %.1f 点 · 倍率 %.2f", label, result.overflow, result.gain) :
                    "上次触边 · 数据不足，从接缝进入"
            } else {
                m240.landingStatus = "手动接管 · 从接收屏中部进入"
            }
        }
        guard let panel else { return }
        panel.present()
        guard handoff === transfer, self.panel === panel, running else { return }
        if !lock.hidden { panel.hideUntilMoved(using: DesktopCaptureSystem.hideUntilMoved) }
        panel.update(now: ProcessInfo.processInfo.systemUptime)
    }

    private func interrupted(_ reason: DesktopHandoff.Failure) {
        leave(failure: reason, reason: .system)
    }

    private func disconnect() {
        if let emergencyStop { emergencyStop() }
        else { session.disconnect() }
    }

    private func capture(_ overlay: ControlWindow) {
        guard window === overlay, stream == nil else { return }
        let point = DesktopCaptureSystem.mouseLocation
        guard DesktopCaptureSystem.buttons == 0, overlay.entryScreen.contains(point) else { return leave() }
        guard overlay.receivesMouse(at: point) else { return }
        // Keep the cursor where the overlay received it. A warp to the
        // centre can contaminate the next relative mouse delta on macOS.
        let lock = DesktopCaptureSystem.pointer
        guard lock.acquireForTransfer(foreground: NSApp.isActive && !NSApp.isHidden && overlay.isKeyWindow)
        else { return interrupted(lock.recover() ? .cursor : .restore) }
        pointer = lock
        guard overlay.receivesMouse(at: DesktopCaptureSystem.mouseLocation) else { return leave() }
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged,
            .rightMouseDown, .rightMouseUp, .rightMouseDragged, .otherMouseDown, .otherMouseUp,
            .otherMouseDragged, .scrollWheel, .keyDown, .keyUp, .flagsChanged]
        monitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            guard let self, let window = self.window, window.isKeyWindow, NSApp.isActive,
                  self.stream != nil, event.window == nil || event.window === window else { return event }
            if DesktopCaptureSystem.secure {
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

    private func beginStream(calibration: (speed: Double, gain: CGFloat)? = nil) {
        stream = DesktopStream(size: session.desktopSize, verticalFraction: fraction,
                               now: ProcessInfo.processInfo.systemUptime, side: side,
                               doubleClickInterval: NSEvent.doubleClickInterval, entry: landing)
        if adaptive { stream?.followSpeed(profile.forStroke(calibration)) }
        if exclusive && m240.adaptiveWheel { stream?.followWheelSpeed(factor: m240.wheelSpeed.factor) }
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

    private func leave(notify: Bool = true, reposition: Bool = true, failure: DesktopHandoff.Failure? = nil,
                       reason: M240Metrics.Return = .configuration) {
        guard let screen = entryScreen else { return }
        entryScreen = nil
        let wasControlling = stream != nil
        if wasControlling {
            let restore = capsLock.pending && !DesktopCaptureSystem.secure &&
                (handoff.map { $0.active && AXIsProcessTrusted() } ?? (NSApp.isActive && window?.isKeyWindow == true))
            capsLock.end(allowRestore: restore)
        }
        timer?.invalidate()
        timer = nil
        moveTimer?.invalidate()
        moveTimer = nil
        // A failure is not a normal crossing. If the display still exists,
        // undo any local drift at the original entry coordinate.
        let entry = handoff?.entryPoint
        handoff?.stop()
        handoff = nil
        let releasingMouse = exclusive
        exclusive = false
        adaptive = false
        let overlay = window
        window = nil
        overlay?.delegate = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        let edgeFrame = stream?.edgeFrame
        let crossed = stream?.returnOverflow != nil
        let gain = stream?.gain ?? 1
        let returning = crossed && releasingMouse && reposition && notify && failure == nil
        var destination = reposition ? (failure == .cursor ? entry : stream?.returnPoint(on: screen)) : nil
        stream = nil
        if wasControlling && notify {
            // Ask B to hide as soon as the edge has been reached. Queue
            // the two ordered frames without waiting for a network reply.
            if let edgeFrame { session.send(edgeFrame) }
            session.send(.leave)
        }
        if releasingMouse {
            // The tail is only known once release is acknowledged. Request
            // the next stroke now, then arm it only for a clipped landing.
            if returning, let start = destination {
                destination = m240.end(pushDirection: side == .left ? -1 : 1, from: start,
                                       gain: gain, bounds: screen.bounds)
            } else {
                m240.end()
            }
        }
        if !DesktopCaptureSystem.stillValid(screen) { destination = nil }
        // Position the local pointer before revealing its image.
        let restored = pointer?.release(to: destination) ?? true
        pointer = nil
        if temporaryHide {
            DesktopCaptureSystem.hideUntilMoved(false)
            temporaryHide = false
        }
        panel?.dismiss()
        panel = nil
        overlay?.orderOut(nil)
        lease.release()
        if wasControlling && notify { changed(false) }
        if releasingMouse, let metrics = m240.metrics {
            let outcome: M240Metrics.Return = !wasControlling ? .aborted : !notify ? .session : crossed ? .edge : reason
            metrics.returned(outcome)
        }
        if !restored { activationFailed(.restore) }
        else if let failure { activationFailed(failure) }
        else if wasControlling && notify && capsLock.failed { activationFailed(.capsLock) }
        let returned = ProcessInfo.processInfo.systemUptime
        watchEdge(returnedAt: wasControlling ? returned : nil)
        // Inside the same half-point band as DesktopEdge the next outward
        // stroke may not change A's sampled position at all. Count only the
        // distance remaining after queued motion and display clipping.
        guard returning && restored, let watcher, let destination else { return }
        let edge = side == .left ? screen.bounds.minX : screen.bounds.maxX - 1
        let distance = abs(destination.x - edge)
        guard distance <= 0.5 else { return }
        // Use the post-release position including the ordered tail. The
        // sampled cursor may already have lost vertical motion at a corner.
        let returnFraction = (destination.y - screen.bounds.minY) / max(1, screen.bounds.height - 1)
        var crossing = M240Travel(returnedAt: returned, returnDistance: distance, returnFraction: returnFraction)
        m240.onClippedPush(ready: { [weak self, weak watcher] opened in
            guard let self, let watcher, self.watcher === watcher else { return }
            crossing.listenerReady(at: opened) {
                let p = DesktopCaptureSystem.mouseLocation
                guard screen.isOuterEdge(p, side: self.side, in: self.screens),
                      DesktopCaptureSystem.buttons == 0 else { return nil }
                return (screen.fraction(at: p), ProcessInfo.processInfo.systemUptime)
            }
        }) { [weak self, weak watcher] in
            guard let self, let watcher, self.watcher === watcher else { return }
            let p = DesktopCaptureSystem.mouseLocation
            guard screen.isOuterEdge(p, side: self.side, in: self.screens) else { return }
            self.enter(on: screen, at: screen.fraction(at: p), crossing: crossing)
        }
    }

    func stop() {
        NotificationCenter.default.removeObserver(self, name: NSApplication.didBecomeActiveNotification, object: nil)
        running = false
        profile = M240SpeedProfile()
        profileScreen = nil
        watcher?.stop()
        watcher = nil
        timer?.invalidate()
        timer = nil
        leave(notify: false)
        m240.register(self, eligible: false)
    }
}
