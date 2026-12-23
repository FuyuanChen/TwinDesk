import AppKit
import Carbon.HIToolbox

// Deliberately do not install an event tap or post any input. Exercise the
// routing decisions with locally constructed events through the B test sink.
@main
struct DesktopHandoffTests {
    static func testCursorAnchor() {
        let source = CGEventSource(stateID: .privateState)
        let screen = CaptureScreen(id: 23, frame: CGRect(x: -1600, y: 400, width: 1600, height: 1000),
                                   bounds: CGRect(x: -1600, y: -500, width: 1600, height: 1000))
        func motion(_ type: CGEventType, at p: CGPoint, dx: Int64 = 0, dy: Int64) -> NSEvent {
            let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: .left)!
            e.setIntegerValueField(.mouseEventDeltaX, value: dx)
            e.setIntegerValueField(.mouseEventDeltaY, value: dy)
            e.flags = []
            return NSEvent(cgEvent: e)!
        }
        for side: DesktopSide in [.left, .right] {
            let entry = CGPoint(x: side == .left ? -1600 : -1, y: -120)
            var local = entry
            var warps = 0
            let anchor = DesktopCursorAnchor(on: screen, read: { local }, warp: { point in
                precondition(point == entry)
                warps += 1
                local = point
                return true
            })!
            let transfer = DesktopHandoff(cursor: anchor)
            var now = 0.0
            var stream = DesktopStream(size: CGSize(width: 1440, height: 901), verticalFraction: 0.5, now: now, side: side)
            var remote = [CGPoint]()
            let sink = DesktopOutput { remote.append($0.location) }
            func send(_ frames: [Frame]) {
                for frame in frames {
                    if case .desktop(let input) = frame { precondition(sink.apply(input)) }
                }
            }
            send(stream.begin([]))
            transfer.finish = { _ in fatalError("unexpected cursor error") }
            transfer.deliver = { [weak transfer] input in
                let frames = stream.handle(input, now: now)
                if frames.contains(.leave) {
                    transfer?.stop()
                    local = screen.returnPoint(fraction: stream.verticalFraction, side: side)
                } else { send(frames) }
            }

            precondition(transfer.checkCursor() && warps == 0)
            for i in 0..<200 {
                now += 0.001
                let dy: Int64 = i < 100 ? 3 : -2
                local.y += CGFloat(dy)  // WindowServer moved A before the tap.
                transfer.forward(motion(.mouseMoved, at: local, dy: dy))
                precondition(local == entry && warps == i + 1)
            }
            send(stream.flush(now: now))
            precondition(remote.last == CGPoint(x: side == .left ? 1419 : 20, y: 550))
            precondition(remote.count < 201)   // A stays fixed even between coalesced moves.
            for type: CGEventType in [.leftMouseDragged, .rightMouseDragged, .otherMouseDragged] {
                now += 0.01
                local.x += 9
                transfer.forward(motion(type, at: local, dy: -10))
                precondition(local == entry)
            }
            precondition(remote.last?.y == 520 && warps == 203)
            local.y += 18   // late cursor update after the last tap
            precondition(transfer.checkCursor() && local == entry && warps == 204)
            precondition(transfer.checkCursor() && warps == 204)

            now += 0.1
            transfer.forward(motion(.mouseMoved, at: .zero, dx: side == .left ? 40 : -40, dy: 0))
            let returned = screen.returnPoint(fraction: 520.0 / 900, side: side)
            precondition(stream.closed && local == returned && warps == 204)
            transfer.stop()
            transfer.forward(motion(.mouseMoved, at: .zero, dy: 50))
            precondition(!transfer.checkCursor() && local == returned && warps == 204)
        }
        print("PASS: both edges keep A fixed across coalesced vertical motion, drags and late drift while B moves, then release once")

        let manual = CGPoint(x: -650, y: 202.5)
        var position: CGPoint? = manual
        precondition(DesktopCursorAnchor(on: screen, read: { nil }) == nil)
        precondition(DesktopCursorAnchor(on: screen, read: { .zero }) == nil)
        let refused = DesktopCursorAnchor(on: screen, read: { position }, warp: { _ in false })!
        let transfer = DesktopHandoff(cursor: refused)
        var failures = [DesktopHandoff.Route]()
        transfer.finish = { [weak transfer] in failures.append($0); transfer?.stop() }
        transfer.forward(motion(.mouseMoved, at: manual, dy: 4))
        precondition(failures.isEmpty)
        transfer.forward(motion(.mouseMoved, at: .zero, dy: 4))
        precondition(failures == [.unavailable(.cursor)] && !transfer.checkCursor())

        let ignored = DesktopCursorAnchor(on: screen, read: { position }, warp: { $0 == manual })!
        position = CGPoint(x: -655, y: 305)
        for _ in 0..<3 {
            precondition(ignored.hold(at: position!) && ignored.check())
        }
        precondition(!ignored.check())
        position = nil
        precondition(!ignored.check())
        print("PASS: manual entry, missing positions, wrong screen and refused or ineffective cursor corrections")
    }

    static func main() {
        testCursorAnchor()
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
