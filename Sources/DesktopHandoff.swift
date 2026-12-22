import AppKit
import Carbon.HIToolbox

/// One active handoff, created only after A opts in, B approves and A crosses
/// the edge. It owns no input history. Returning to A invalidates the port.
final class DesktopHandoff {
    enum Route: Equatable {
        case forward, returnLocal, disconnect, system, unavailable
    }

    private static let types: [CGEventType] = [
        .mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged,
        .rightMouseDown, .rightMouseUp, .rightMouseDragged,
        .otherMouseDown, .otherMouseUp, .otherMouseDragged, .scrollWheel,
        .keyDown, .keyUp, .flagsChanged
    ]
    private static let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }

    static func route(_ type: CGEventType, code: Int64, flags: CGEventFlags, secure: Bool) -> Route {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput || secure {
            return .unavailable
        }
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

    func start() -> Bool {
        guard port == nil, AXIsProcessTrusted(), !IsSecureEventInputEnabled() else { return false }
        let callback: CGEventTapCallBack = { _, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            let handoff = Unmanaged<DesktopHandoff>.fromOpaque(context).takeUnretainedValue()
            return handoff.receive(type, event)
        }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                    options: .defaultTap, eventsOfInterest: Self.mask, callback: callback,
                    userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        port = tap
        guard let runSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            stop()
            return false
        }
        source = runSource
        CFRunLoopAddSource(CFRunLoopGetMain(), runSource, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        guard active && Self.hasCompleteFilter() else { stop(); return false }
        return true
    }

    private func receive(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        guard port != nil else { return Unmanaged.passUnretained(event) }
        let code = type == .keyDown ? event.getIntegerValueField(.keyboardEventKeycode) : 0
        let secure = (type == .keyDown || type == .keyUp || type == .flagsChanged) && IsSecureEventInputEnabled()
        let route = Self.route(type, code: code, flags: event.flags, secure: secure)
        switch route {
        case .forward:
            guard let input = NSEvent(cgEvent: event) else { finish(.unavailable); return nil }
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
