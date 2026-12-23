import AppKit
import Carbon.HIToolbox

/// The main run loop owns one cursor across all sessions. Only unbalanced
/// hide and detach calls survive release, never a session or a warp target.
final class DesktopPointerLock {
    static let shared = DesktopPointerLock()
    private(set) var hidden = false
    private(set) var detached = false
    private var active = false
    private var generation = 0
    private let setHidden: (Bool) -> Bool
    private let associate: (Bool) -> Bool
    private let warp: (CGPoint) -> Bool
    private let schedule: (TimeInterval, @escaping () -> Void) -> Void

    init(setHidden: @escaping (Bool) -> Bool = {
             ($0 ? CGDisplayHideCursor(CGMainDisplayID()) : CGDisplayShowCursor(CGMainDisplayID())) == .success
         }, associate: @escaping (Bool) -> Bool = {
             CGAssociateMouseAndMouseCursorPosition($0 ? 1 : 0) == .success
         }, warp: @escaping (CGPoint) -> Bool = DesktopCursorAnchor.returnWarp,
         schedule: @escaping (TimeInterval, @escaping () -> Void) -> Void = {
             DispatchQueue.main.asyncAfter(deadline: .now() + $0, execute: $1)
         }) {
        self.setHidden = setHidden
        self.associate = associate
        self.warp = warp
        self.schedule = schedule
    }

    func acquire(detach: Bool = true, hide: Bool = true) {
        guard !active, !hidden, !detached else { return }
        generation &+= 1
        active = true
        hidden = hide && setHidden(true)
        // The system supports disassociation in a foreground application.
        detached = detach && associate(false)
    }

    // Foreground-only mode has no global tap or blank cursor panel.
    // It must keep both the hide and disassociation for the whole transfer.
    func acquireForTransfer(foreground: Bool) -> Bool {
        guard foreground, !active, !hidden, !detached else { return false }
        acquire()
        guard hidden && detached else {
            _ = release(to: nil)
            return false
        }
        return true
    }

    private func reconnect() -> Bool {
        guard associate(true) else { return false }
        detached = false
        return true
    }

    private func showIfNeeded() {
        if hidden && setHidden(false) { hidden = false }
    }

    func release(to point: CGPoint?) -> Bool {
        guard active else { return recover() }
        let restored = DesktopCursorAnchor.restore(to: point, detached: detached, warp: warp, associate: reconnect)
        showIfNeeded()
        active = false
        guard detached || hidden else { return restored }
        for delay in [0.05, 0.25, 1.0] {
            schedule(delay) { [weak self, generation] in
                guard let self, self.generation == generation else { return }
                self.recover()
            }
        }
        return false
    }

    @discardableResult
    func recover() -> Bool {
        guard !active else { return true }
        if detached { _ = reconnect() }
        showIfNeeded()
        return !detached && !hidden
    }
}

/// One owner for the process's keyboard and pointer, including the interval
/// between requesting a foreground window and receiving its first event.
/// Both capture modes acquire and release on the main run loop.
final class DesktopCaptureLease {
    private static weak var owner: DesktopCaptureLease?

    func acquire(background: Bool, foreground: Bool) -> Bool {
        guard Thread.isMainThread, Self.owner == nil, background || foreground else { return false }
        Self.owner = self
        return true
    }

    func release() {
        if Self.owner === self { Self.owner = nil }
    }
}

/// Swallowing a session event keeps it out of local apps, but WindowServer
/// can still move A's cursor. Hold the original point for the whole transfer.
/// B's position and AppKit's bottom-up screen coordinates never enter here.
final class DesktopCursorAnchor {
    let point: CGPoint
    private let read: () -> CGPoint?
    private let warp: (CGPoint) -> Bool
    private var missedChecks = 0
    private var needsFinalPin = false

    fileprivate static func returnWarp(_ point: CGPoint) -> Bool {
        // Keep the session source alive for the warp. Request no local
        // input suppression on this source, without changing system settings.
        let source = CGEventSource(stateID: .combinedSessionState)
        source?.localEventsSuppressionInterval = 0
        return withExtendedLifetime(source) { CGWarpMouseCursorPosition(point) == .success }
    }

    // Reconnect physical motion immediately *after* the final warp, even
    // for a background tap that did not explicitly detach. Do not post a
    // second movement or queue a correction over the user's next sample.
    static func restore(to point: CGPoint?, detached: Bool,
                        warp: (CGPoint) -> Bool = DesktopCursorAnchor.returnWarp,
                        associate: () -> Bool = { CGAssociateMouseAndMouseCursorPosition(1) == .success }) -> Bool {
        let moved = point.map(warp) ?? false
        if moved || detached {
            let connected = associate()
            // Reconnection is required only if our detach succeeded.
            if detached && !connected { return false }
        }
        return point == nil || moved
    }

    init?(on screen: CaptureScreen,
          read: @escaping () -> CGPoint? = { CGEvent(source: nil)?.location },
          warp: ((CGPoint) -> Bool)? = nil) {
        guard let entry = read(), screen.bounds.contains(entry) else { return nil }
        self.point = entry
        self.read = read
        self.warp = warp ?? { position in
            // A display can disappear before the layout notification arrives.
            CGDisplayIsActive(screen.id) != 0 && CGDisplayBounds(screen.id) == screen.bounds &&
                CGWarpMouseCursorPosition(position) == .success
        }
    }

    private func aligned(_ current: CGPoint) -> Bool {
        // Allow subpixel rounding on scaled displays. Avoid warping at rest.
        abs(current.x - point.x) < 1 && abs(current.y - point.y) < 1
    }

    func hold(during motion: NSEvent) -> Bool {
        // A session tap may report the original absolute position while
        // physical deltas still move the displayed cursor. Pin on motion,
        // even if that position (or a separate Quartz read) looks unchanged.
        let moved = motion.deltaX != 0 || motion.deltaY != 0
        if moved { needsFinalPin = true }
        if let location = motion.cgEvent?.location {
            guard location.x.isFinite, location.y.isFinite else { return false }
            if !aligned(location) { return warp(point) }
        }
        guard moved else { return true }
        // The visible sprite can move independently of the absolute position
        // in a session event. Re-pin now and once after the burst, never
        // continuously while idle.
        return warp(point)
    }

    var stationary: Bool { read().map(aligned) ?? false }

    func check() -> Bool {
        guard let current = read() else { return false }
        let pin = needsFinalPin
        needsFinalPin = false
        let atEntry = aligned(current)
        if !pin && atEntry {
            missedChecks = 0
            return true
        }
        // A correction may become observable on the next tick. Count only
        // intervals where neither read ever reached the entry point.
        guard warp(point), let result = read() else { return false }
        missedChecks = atEntry || aligned(result) ? 0 : missedChecks + 1
        return missedChecks <= 3
    }
}

/// One active handoff, created only after A opts in, B approves and A crosses
/// the edge. It owns no input history. Returning to A invalidates the port.
final class DesktopHandoff {
    enum Failure: Equatable {
        case permission, secureInput, filter, cursor, restore, capsLock, timeout, disabled, foreground

        var label: String {
            switch self {
            case .permission: return "待授权"
            case .secureInput: return "安全输入"
            case .filter: return "接管失败"
            case .cursor: return "指针未固定"
            case .restore: return "指针归还异常"
            case .capsLock: return "检查大小写"
            case .timeout: return "响应超时"
            case .disabled: return "系统暂停"
            case .foreground: return "未能接管"
            }
        }
        var message: String {
            switch self {
            case .permission: return "请在 A 的辅助功能中允许当前 TwinDesk Lab，然后开启「后台与快捷键」。"
            case .secureInput: return "A 正在使用安全输入。请离开密码输入框，再从屏幕内侧移向边缘。"
            case .filter: return "A 无法接管完整的键鼠输入。请检查辅助功能授权，必要时重新打开应用。"
            case .cursor: return "无法固定 A 的指针，已停止转发。请检查辅助功能授权和显示器连接后重试。"
            case .restore: return "已停止转发，但未能恢复 A 的指针位置或移动。请检查显示器和辅助功能授权。"
            case .capsLock: return "未能确认 A 的大小写锁定已恢复，请在 A 检查 Caps Lock。"
            case .timeout: return "A 的键鼠响应超时，已交还本机。请将指针向内移动一小段再试。"
            case .disabled: return "系统已暂停键鼠转发，控制权在 A。请确认系统状态后重新移向边缘。"
            case .foreground: return "A 尚未完成光标交接。请从屏幕内侧重新移向边缘，或在 TwinDesk 窗口中手动切换。"
            }
        }
    }
    enum Route: Equatable {
        case forward, returnLocal, disconnect, system, unavailable(Failure)
    }

    private static let types: [CGEventType] = [
        .mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged,
        .rightMouseDown, .rightMouseUp, .rightMouseDragged,
        .otherMouseDown, .otherMouseUp, .otherMouseDragged, .scrollWheel,
        .keyDown, .keyUp, .flagsChanged
    ]
    private static let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }

    // Match the same physical key as the registered hot key. Caps Lock and
    // device-specific flags are not shortcuts. Extra Shift or Fn is different.
    static func emergencyKey(code: Int64, flags: CGEventFlags) -> Bool {
        guard code == kVK_ANSI_Period else { return false }
        let modifiers = NSEvent.ModifierFlags(rawValue: UInt(flags.rawValue))
        return modifiers.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock) == [.control, .option, .command]
    }

    static func route(_ type: CGEventType, code: Int64, flags: CGEventFlags, secure: Bool) -> Route {
        if type == .tapDisabledByTimeout { return .unavailable(.timeout) }
        if type == .tapDisabledByUserInput { return .unavailable(.disabled) }
        if secure { return .unavailable(.secureInput) }
        guard types.contains(type) else { return .system }
        if type == .keyDown {
            if emergencyKey(code: code, flags: flags) {
                return .disconnect
            }
            // Leave lock screen and Force Quit to macOS on A.
            if code == kVK_ANSI_Q && flags.contains([.maskControl, .maskCommand]) { return .system }
            if code == kVK_Escape {
                return flags.contains([.maskCommand, .maskAlternate]) ? .system : .returnLocal
            }
        }
        return .forward
    }

    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    private var cursor: DesktopCursorAnchor?
    var deliver: (NSEvent) -> Void = { _ in }
    var finish: (Route) -> Void = { _ in }
    // When the selected device is seized its reports arrive on a separate
    // channel. Another system pointer is a local escape, never a second source.
    private var localPointer: (() -> Void)?
    private var exclusiveSince: UInt64 = 0
    func isolatePointer(_ escape: @escaping () -> Void) {
        localPointer = escape
        exclusiveSince = UInt64(ProcessInfo.processInfo.systemUptime * 1_000_000_000)
    }

    init(cursor: DesktopCursorAnchor) { self.cursor = cursor }

    // Also called by the control timer for cursor updates that arrive
    // after the tap callback, including the final movement in a burst.
    func checkCursor() -> Bool {
        localPointer == nil ? cursor?.check() == true : cursor?.stationary == true
    }
    var entryPoint: CGPoint? { cursor?.point }

    // Return true only when this event should go to a local application.
    // Do not let a pending move or trackpad scroll inertia undo a new crossing.
    func passLocalPointer(_ event: CGEvent) -> Bool {
        guard let localPointer else { return false }
        if event.timestamp != 0 && event.timestamp < exclusiveSince { return false }
        if event.type == .mouseMoved && event.getIntegerValueField(.mouseEventDeltaX) == 0 &&
            event.getIntegerValueField(.mouseEventDeltaY) == 0 { return false }
        if event.type == .scrollWheel && event.getIntegerValueField(.scrollWheelEventMomentumPhase) != 0 { return false }
        localPointer()
        return true
    }

    func forward(_ input: NSEvent) {
        guard cursor != nil else { return }
        if localPointer != nil, input.type != .keyDown && input.type != .keyUp && input.type != .flagsChanged {
            if let event = input.cgEvent { _ = passLocalPointer(event) }
            return
        }
        // Consume the original relative deltas even for coalesced frames.
        // Delivery may synchronously return to A or disconnect and clear
        // cursor. Never undo the return warp in that case.
        deliver(input)
        switch input.type {
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            if let cursor, !cursor.hold(during: input) {
                finish(.unavailable(.cursor))
            }
        default: break
        }
    }

    var active: Bool {
        guard let port, CFMachPortIsValid(port) else { return false }
        return CGEvent.tapIsEnabled(tap: port)
    }

    // macOS can grant only part of the requested mask. Never start a
    // mouse-only handoff with shortcuts still going to A.
    private static func hasCompleteFilter() -> Bool {
        var n: UInt32 = 0
        guard CGGetEventTapList(0, nil, &n) == .success, n > 0 else { return false }
        var entries = [CGEventTapInformation](repeating: CGEventTapInformation(), count: Int(n) + 4)
        let capacity = UInt32(entries.count)
        guard CGGetEventTapList(capacity, &entries, &n) == .success else { return false }
        return entries.prefix(Int(n)).contains {
            $0.tappingProcess == getpid() && $0.tapPoint == .cgSessionEventTap &&
            $0.options == .defaultTap && $0.enabled && ($0.eventsOfInterest & mask) == mask
        }
    }

    static var blocker: Failure? {
        if !AXIsProcessTrusted() { return .permission }
        if IsSecureEventInputEnabled() { return .secureInput }
        return nil
    }

    func start() -> Failure? {
        guard port == nil else { return .filter }
        if let blocker = Self.blocker { return blocker }
        let callback: CGEventTapCallBack = { _, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            let handoff = Unmanaged<DesktopHandoff>.fromOpaque(context).takeUnretainedValue()
            return handoff.receive(type, event)
        }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                    options: .defaultTap, eventsOfInterest: Self.mask, callback: callback,
                    userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return .filter }
        port = tap
        guard let runSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            stop()
            return .filter
        }
        source = runSource
        CFRunLoopAddSource(CFRunLoopGetMain(), runSource, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        guard active && Self.hasCompleteFilter() else { stop(); return .filter }
        return nil
    }

    private func receive(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        guard port != nil else { return Unmanaged.passUnretained(event) }
        let code = type == .keyDown ? event.getIntegerValueField(.keyboardEventKeycode) : 0
        let secure = IsSecureEventInputEnabled()
        let route = Self.route(type, code: code, flags: event.flags, secure: secure)
        switch route {
        case .forward:
            if localPointer != nil, type != .keyDown && type != .keyUp && type != .flagsChanged {
                return passLocalPointer(event) ? Unmanaged.passUnretained(event) : nil
            }
            guard let input = NSEvent(cgEvent: event) else { finish(.unavailable(.filter)); return nil }
            forward(input)
            return nil
        case .returnLocal, .disconnect:
            finish(route)
            return nil
        case .system, .unavailable:
            finish(route)
            return Unmanaged.passUnretained(event)
        }
    }

    func stop() {
        localPointer = nil
        cursor = nil
        guard let tap = port else { return }
        port = nil
        CGEvent.tapEnable(tap: tap, enable: false)
        if let source {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            CFRunLoopSourceInvalidate(source)
        }
        source = nil
        CFMachPortInvalidate(tap)
    }

    deinit { stop() }
}
