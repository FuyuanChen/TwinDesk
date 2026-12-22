import AppKit

// Synthetic events are passed to the sender in memory, never sent to macOS.
@main
struct DesktopInputTests {
    static let size = CGSize(width: 1440, height: 901)
    static func main() {
        wire()
        edge(.right)
        edge(.left)
        multipleDisplays()
        entryAndReturn()
        leftEntryAndReturn()
        motion()
        keyboard()
        print("PASS: desktop protocol, edge switching, input ordering, shortcuts and return")
    }

    static func wire() {
        let inputs: [DesktopInput] = [
            .move(0, 0), .move(1439, 900), .scroll(-23, 9), .scroll(.min, .max),
            .button(0, true, 1), .button(2, false, 3), .key(126, true, true, 63),
            .key(0, false, false, 0), .modifiers(63)
        ]
        for f in [Frame.requestDesktop, .allowDesktop(1440, 901)] + inputs.map(Frame.desktop) {
            precondition(Frame(f.data) == f && f.data.count == Frame.size)
        }
        let bad: [DesktopInput] = [
            .modifiers(64), .button(3, true, 1), .button(0, true, 4),
            .key(0, false, true, 0), .key(127, true, false, 0),
            .key(54, true, false, 8), .key(12, true, false, 64)
        ]
        for input in bad { precondition(Frame(Frame.desktop(input).data) == nil) }
        precondition(Frame(Frame.allowDesktop(0, 99).data) == nil)
        precondition(Frame(Data([0xd1, 13, 0, 4, 128, 0])) == nil)

        var gate = Gate(role: .receiver, mode: .desktop)
        let first = Frame.desktop(.move(0, 480))
        precondition(!gate.accept(.request, from: .sender))
        precondition(gate.accept(.requestDesktop, from: .sender))
        precondition(!gate.accept(.allow, from: .receiver))
        precondition(!gate.accept(first, from: .sender))
        precondition(gate.accept(.allowDesktop(1440, 901), from: .receiver))
        precondition(!gate.accept(.desktop(.key(0, true, false, 0)), from: .sender))
        precondition(!gate.accept(first, from: .receiver))
        precondition(!gate.accept(.point(1, 1), from: .sender))
        precondition(!gate.accept(.desktop(.move(1440, 0)), from: .sender))
        precondition(!gate.overB && gate.accept(first, from: .sender))
        precondition(!gate.accept(.desktop(.move(0, 901)), from: .sender))
        precondition(!gate.accept(.symbol(1), from: .sender))
        precondition(gate.accept(.leave, from: .sender))
        precondition(!gate.accept(.desktop(.scroll(1, 0)), from: .sender))
        var test = Gate(role: .sender)
        precondition(!test.accept(.requestDesktop, from: .sender))
        precondition(test.accept(.request, from: .sender) && test.accept(.allow, from: .receiver))
        precondition(test.accept(.point(10, 10), from: .sender))
        precondition(!test.accept(first, from: .sender))
    }

    static func edge(_ side: DesktopSide) {
        var edge = DesktopEdge(side: side)
        let frame = CGRect(origin: .zero, size: size)
        let screen = CaptureScreen(id: 1, frame: frame, bounds: frame)
        let border: CGFloat = side == .left ? 0 : size.width - 1
        let inward: CGFloat = side == .left ? 1 : -1
        func hit(_ x: CGFloat, _ time: Double, _ buttons: Int = 0) -> Bool {
            edge.reached(CGPoint(x: x, y: 400), in: [screen], buttons: buttons, now: time) != nil
        }
        precondition(!hit(border, 1) && !hit(border, 2))
        precondition(!hit(100, 3) && !hit(border, 4, 1) && !hit(border, 5))
        precondition(!hit(100, 6) && !hit(border, 7) && !hit(border, 7.03) && hit(border, 7.09))
        precondition(!hit(border, 8))
        // Restoring A's cursor must not re-arm the next trip by itself.
        let restored = screen.returnPoint(fraction: 0.5, side: side)
        precondition(!hit(restored.x, 9) && !hit(border, 10) && !hit(border, 11))
        precondition(!hit(border + inward * 32, 12))
        precondition(!hit(border + inward, 12.2) && !hit(border + inward, 12.4))
        precondition(!hit(border, 13) && hit(border, 13.1))
        let opposite = size.width - 1 - border
        precondition(!hit(opposite, 14) && !hit(opposite, 15))
    }

    static func multipleDisplays() {
        let main = CaptureScreen(id: 1, frame: CGRect(origin: .zero, size: size), bounds: CGRect(origin: .zero, size: size))
        // External screen to the right and higher, with a different resolution.
        let right = CaptureScreen(id: 2, frame: CGRect(x: 1440, y: 100, width: 1920, height: 1081),
                                 bounds: CGRect(x: 1440, y: -280, width: 1920, height: 1081))
        let above = CaptureScreen(id: 3, frame: CGRect(x: -480, y: 901, width: 1920, height: 1081),
                                 bounds: CGRect(x: -480, y: -1081, width: 1920, height: 1081))
        var screens = [main, right]
        var edge = DesktopEdge(side: .right)
        func test(_ x: CGFloat, _ y: CGFloat, _ time: Double, buttons: Int = 0) -> CaptureScreen? {
            edge.reached(CGPoint(x: x, y: y), in: screens, buttons: buttons, now: time)
        }
        precondition(test(100, 450, 1) == nil && test(1439, 450, 2) == nil && test(1439, 450, 3) == nil)
        precondition(test(1500, 450, 4) == nil && test(3359, 450, 5) == nil && test(3359, 450, 5.1) == right)
        let fraction = right.fraction(at: CGPoint(x: 3359, y: 641))
        precondition(fraction == 0.5 && right.returnPoint(fraction: fraction, side: .right) == CGPoint(x: 3346, y: 260))
        precondition(right.returnPoint(fraction: 0, side: .right).y == -280 && right.returnPoint(fraction: 1, side: .right).y == 800)
        // Only the exposed bottom strip of the main display can trigger here.
        precondition(test(400, 42, 6) == nil && test(1439, 42, 7) == nil && test(1439, 42, 7.1) == main)
        precondition(test(1500, 500, 8) == nil && test(3359, 500, 9, buttons: 1) == nil)
        precondition(test(3359, 500, 10) == nil && test(3359, 500, 11) == nil)
        screens = [main, above]
        edge = DesktopEdge(side: .right)
        // Same right edge on two vertically stacked displays. Dwell must not carry over.
        precondition(test(-300, 1800, 12) == nil && test(1439, 899, 13) == nil)
        precondition(test(1439, 903, 13.1) == nil && test(1439, 903, 13.2) == above)
        precondition(above.returnPoint(fraction: 1, side: .right) == CGPoint(x: 1426, y: -1))
        precondition(above.contains(CGPoint(x: -100, y: 1982)) && !above.contains(CGPoint(x: -100, y: 901)))
        // An external display to the left has negative global coordinates.
        let left = CaptureScreen(id: 4, frame: CGRect(x: -1920, y: 100, width: 1920, height: 1081),
                                bounds: CGRect(x: -1920, y: -280, width: 1920, height: 1081))
        screens = [left, main]
        edge = DesktopEdge(side: .left)
        precondition(test(100, 450, 14) == nil && test(0, 450, 15) == nil && test(0, 450, 16) == nil)
        precondition(test(-100, 450, 17) == nil && test(-1920, 450, 18) == nil && test(-1920, 450, 18.1) == left)
        precondition(left.returnPoint(fraction: 0.5, side: .left) == CGPoint(x: -1906, y: 260))
        precondition(test(400, 42, 19) == nil && test(0, 42, 20) == nil && test(0, 42, 20.1) == main)
        print("PASS: local seams, exposed edges, stacked screens, global return coordinates, drag and re-arming")
    }

    static func entryAndReturn() {
        var s = DesktopStream(size: size, verticalFraction: 0.5, now: 10)
        precondition(s.begin([]) == [.desktop(.move(20, 450))])
        // Even if the user waits before moving, the first event cannot
        // bounce straight back to A or move the pointer vertically by half a screen.
        precondition(s.move(dx: 0, dy: 0, now: 10.02).isEmpty)
        precondition(s.move(dx: -719, dy: 360, now: 12).isEmpty && !s.closed)
        precondition(s.move(dx: 12, dy: 2, now: 12.1) == [.desktop(.move(32, 452))])
        precondition(s.move(dx: -60, dy: 0, now: 12.2) == [.leave])
        s = DesktopStream(size: size, verticalFraction: 0.5, now: 20)
        _ = s.begin([])
        precondition(s.move(dx: -5, dy: 0, now: 20.01) == [.desktop(.move(15, 450))])
        precondition(s.move(dx: -800, dy: 0, now: 20.03) == [.desktop(.move(0, 450))])
        precondition(s.move(dx: -11, dy: 0, now: 20.3).isEmpty && !s.closed)
        precondition(s.move(dx: 1, dy: 0, now: 20.4) == [.desktop(.move(1, 450))])
        precondition(s.move(dx: -10, dy: 0, now: 20.5) == [.desktop(.move(0, 450))])
        precondition(s.move(dx: -3, dy: 0, now: 20.6) == [.leave])
        print("PASS: delayed first motion, initial jitter, sustained left return and immediate reversal")
    }

    static func leftEntryAndReturn() {
        var s = DesktopStream(size: size, verticalFraction: 0.5, now: 10, side: .left)
        precondition(s.begin([]) == [.desktop(.move(1419, 450))])
        precondition(s.move(dx: 719, dy: 360, now: 12).isEmpty && !s.closed)
        precondition(s.move(dx: -12, dy: 2, now: 12.1) == [.desktop(.move(1407, 452))])
        // The far side of B must only clamp the cursor. Only the side facing A exits.
        precondition(s.move(dx: -1800, dy: 0, now: 12.2) == [.desktop(.move(0, 452))])
        precondition(s.move(dx: 1500, dy: 0, now: 12.3) == [.leave])
        s = DesktopStream(size: size, verticalFraction: 0.5, now: 20, side: .left)
        _ = s.begin([])
        precondition(s.move(dx: 5, dy: 0, now: 20.01) == [.desktop(.move(1424, 450))])
        precondition(s.move(dx: 800, dy: 0, now: 20.03) == [.desktop(.move(1439, 450))])
        precondition(s.move(dx: 11, dy: 0, now: 20.3).isEmpty && !s.closed)
        precondition(s.move(dx: -1, dy: 0, now: 20.4) == [.desktop(.move(1438, 450))])
        precondition(s.move(dx: 10, dy: 0, now: 20.5) == [.desktop(.move(1439, 450))])
        _ = s.handle(mouse(.leftMouseDown), now: 20.6)
        precondition(s.move(dx: 100, dy: 0, now: 20.7).isEmpty && !s.closed)
        _ = s.handle(mouse(.leftMouseUp), now: 20.8)
        precondition(s.move(dx: 11, dy: 0, now: 20.9).isEmpty && !s.closed)
        precondition(s.move(dx: 1, dy: 0, now: 21) == [.leave])
        print("PASS: B on the left, unmodified deltas, right return, drag and entry protection")
    }

    static func mouse(_ type: NSEvent.EventType) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                           context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
    }
    static func motion() {
        var s = DesktopStream(size: size, verticalFraction: 0.5, now: 0)
        precondition(s.begin([]) == [.desktop(.move(20, 450))])
        precondition(s.move(dx: 0, dy: -1000, now: 1) == [.desktop(.move(20, 0))])
        precondition(s.move(dx: 0.3, dy: 2, now: 1.001).isEmpty)
        precondition(s.move(dx: 0.3, dy: 3, now: 1.002).isEmpty)
        precondition(s.handle(mouse(.leftMouseDown), now: 1.003) == [.desktop(.move(21, 5)), .desktop(.button(0, true, 1))])
        precondition(s.move(dx: -40, dy: 999, now: 1.015) == [.desktop(.move(0, 900))])
        precondition(s.handle(mouse(.leftMouseUp), now: 1.02) == [.desktop(.button(0, false, 1))])
        precondition(s.handle(mouse(.leftMouseDown), now: 1.03) == [.desktop(.button(0, true, 1))])
        _ = s.handle(mouse(.leftMouseUp), now: 1.04)
        precondition(s.handle(mouse(.leftMouseDown), now: 1.05) == [.desktop(.button(0, true, 2))])
        _ = s.handle(mouse(.leftMouseUp), now: 1.06)
        for _ in 0..<11 { precondition(s.move(dx: -1, dy: 0, now: 2).isEmpty) }
        precondition(s.move(dx: -1, dy: 0, now: 2.1) == [.leave])
        precondition(s.closed && s.flush(now: 3).isEmpty)
    }

    static func keyboard() {
        var s = DesktopStream(size: size, verticalFraction: 0, now: 3)
        func key(_ type: NSEvent.EventType, _ code: UInt16, _ flags: NSEvent.ModifierFlags = [], repeatKey: Bool = false) -> [Frame] {
            let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: repeatKey, keyCode: code)!
            return s.handle(e, now: 3)
        }
        precondition(s.begin(.shift) == [.desktop(.move(20, 0)), .desktop(.modifiers(1))])
        precondition(key(.flagsChanged, 56) == [.desktop(.modifiers(0))])
        precondition(key(.keyUp, 0).isEmpty && key(.keyDown, 0, repeatKey: true).isEmpty)
        precondition(key(.flagsChanged, 55, .command) == [.desktop(.modifiers(8))])
        precondition(key(.keyDown, 8, .command) == [.desktop(.key(8, true, false, 8))])
        precondition(key(.keyDown, 8, .command) == [.desktop(.key(8, false, false, 8)), .desktop(.key(8, true, false, 8))])
        precondition(key(.flagsChanged, 55) == [.desktop(.key(8, false, false, 8)), .desktop(.modifiers(0))])
        precondition(key(.keyUp, 8).isEmpty)
        precondition(key(.keyDown, 53) == [.leave])
        precondition(key(.keyDown, 0).isEmpty)
    }
}
