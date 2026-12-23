import AppKit
import Carbon.HIToolbox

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

/// One active handoff, created only after A opts in, B approves and A crosses
/// the edge. It owns no input history. Returning to A invalidates the port.
final class DesktopHandoff {
    enum Failure: Equatable {
        case permission, secureInput, filter, timeout, disabled, foreground

        var label: String {
            switch self {
            case .permission: return "待授权"
            case .secureInput: return "安全输入"
            case .filter: return "接管失败"
            case .timeout: return "响应超时"
            case .disabled: return "系统暂停"
            case .foreground: return "后台未开"
            }
        }
        var message: String {
            switch self {
            case .permission: return "请在 A 的辅助功能中允许当前 TwinDesk Lab，然后开启「后台与快捷键」。"
            case .secureInput: return "A 正在使用安全输入。请离开密码输入框，再从屏幕内侧移向边缘。"
            case .filter: return "A 无法接管完整的键鼠输入。请检查辅助功能授权，必要时重新打开应用。"
            case .timeout: return "A 的键鼠响应超时，已交还本机。请将指针向内移动一小段再试。"
            case .disabled: return "系统已暂停键鼠转发，控制权在 A。请确认系统状态后重新移向边缘。"
            case .foreground: return "未能激活控制窗口。请让 TwinDesk 保持在前台后重试，或开启「后台与快捷键」。"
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

    static func route(_ type: CGEventType, code: Int64, flags: CGEventFlags, secure: Bool) -> Route {
        if type == .tapDisabledByTimeout { return .unavailable(.timeout) }
        if type == .tapDisabledByUserInput { return .unavailable(.disabled) }
        if secure { return .unavailable(.secureInput) }
        guard types.contains(type) else { return .system }
        if type == .keyDown {
            if code == kVK_ANSI_Period && flags.contains([.maskCommand, .maskControl, .maskAlternate]) {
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
    var deliver: (NSEvent) -> Void = { _ in }
    var finish: (Route) -> Void = { _ in }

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
            guard let input = NSEvent(cgEvent: event) else { finish(.unavailable(.filter)); return nil }
            deliver(input)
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
