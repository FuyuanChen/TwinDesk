import AppKit
import Carbon.HIToolbox

// Deliberately do not install an event tap or post any input. Exercise the
// routing decisions with locally constructed events through the B test sink.
@main
struct DesktopHandoffTests {
    static func main() {
        let a = DesktopCaptureLease(), b = DesktopCaptureLease()
        precondition(!a.acquire(background: false, foreground: false))
        precondition(a.acquire(background: true, foreground: false))
        precondition(!b.acquire(background: true, foreground: true))
        b.release() // teardown of the idle connection must not free a's lease
        precondition(!b.acquire(background: false, foreground: true))
        a.release()
        precondition(b.acquire(background: false, foreground: true))
        precondition(!a.acquire(background: true, foreground: false))
        b.release()
        print("PASS: only one foreground or background capture owns input across two sessions")
        func route(_ code: Int, _ flags: CGEventFlags = []) -> DesktopHandoff.Route {
            DesktopHandoff.route(.keyDown, code: Int64(code), flags: flags, secure: false)
        }
        precondition(route(kVK_Escape) == .returnLocal)
        precondition(route(kVK_ANSI_Period, [.maskControl,.maskAlternate,.maskCommand]) == .disconnect)
        precondition(route(kVK_ANSI_Q, [.maskControl,.maskCommand]) == .system)
        precondition(route(kVK_Escape, [.maskCommand,.maskAlternate]) == .system)
        precondition(DesktopHandoff.route(.tapDisabledByTimeout, code: 0, flags: [], secure: false) == .unavailable(.timeout))
        precondition(DesktopHandoff.route(.tapDisabledByUserInput, code: 0, flags: [], secure: false) == .unavailable(.disabled))
        precondition(DesktopHandoff.route(.keyDown, code: 0, flags: [], secure: true) == .unavailable(.secureInput))
        for type: CGEventType in [.mouseMoved, .leftMouseDown, .leftMouseDragged, .scrollWheel, .keyUp, .flagsChanged] {
            precondition(DesktopHandoff.route(type, code: 0, flags: [], secure: true) == .unavailable(.secureInput))
        }
        print("PASS: Esc, emergency stop, system safety shortcuts, secure input and disabled handoff")

        let source = CGEventSource(stateID: .privateState)
        let shortcuts: [(Int, CGEventFlags)] = [
            (kVK_ANSI_A, .maskCommand), (kVK_ANSI_C, .maskCommand), (kVK_ANSI_V, .maskCommand),
            (kVK_ANSI_W, .maskCommand), (kVK_ANSI_Q, .maskCommand), (kVK_Tab, .maskCommand),
            (kVK_Space, .maskCommand), (kVK_LeftArrow, .maskControl), (kVK_RightArrow, .maskControl)
        ]
        for (code, flags) in shortcuts {
            precondition(route(code, flags) == .forward)
            var events = [CGEvent]()
            let sink = DesktopOutput { events.append($0) }
            var stream = DesktopStream(size: CGSize(width: 1440, height: 900), verticalFraction: 0.5, now: 0)
            var frames = stream.begin([])
            for down in [true, false] {
                let key = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: down)!
                key.flags = flags
                frames += stream.handle(NSEvent(cgEvent: key)!, now: 0.1)
            }
            for f in frames {
                guard case let .desktop(input) = Frame(f.data) else { fatalError("Invalid shortcut frame") }
                precondition(sink.apply(input))
            }
            sink.releaseAll()
            precondition(events.map(\.type) == [.mouseMoved, .flagsChanged, .keyDown, .keyUp, .flagsChanged])
            precondition(events[2].getIntegerValueField(.keyboardEventKeycode) == Int64(code))
            precondition(events[2].flags.contains(flags) && !events.last!.flags.contains(flags))
        }
        print("PASS: simulated Quartz shortcuts reach B once and release all modifiers")
        let event = CGEvent(mouseEventSource: source, mouseType: .mouseMoved,
                            mouseCursorPosition: CGPoint(x: 1400, y: 30), mouseButton: .left)!
        event.setIntegerValueField(.mouseEventDeltaX, value: 16)
        event.setIntegerValueField(.mouseEventDeltaY, value: -6)
        var stream = DesktopStream(size: CGSize(width: 1440, height: 901), verticalFraction: 0.5, now: 0)
        _ = stream.begin([])
        let move = stream.handle(NSEvent(cgEvent: event)!, now: 0.01)
        precondition(move == [.desktop(.move(36, 444))])
        print("PASS: relative Quartz motion after crossing")
    }
}
