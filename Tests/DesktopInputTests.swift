import AppKit

// Synthetic events are passed to the sender in memory, never sent to macOS.
@main
struct DesktopInputTests {
    static let size = CGSize(width: 1440, height: 901)
    static func main() {
        wire()
        edge()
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

    static func edge() {
        var edge = RightEdge()
        func hit(_ x: CGFloat, _ time: Double, _ buttons: Int = 0) -> Bool {
            edge.reached(CGPoint(x: x, y: 400), in: CGRect(origin: .zero, size: size), buttons: buttons, now: time)
        }
        precondition(!hit(1439, 1) && !hit(1439, 2))
        precondition(!hit(100, 3) && !hit(1439, 4, 1) && !hit(1439, 5))
        precondition(!hit(100, 6) && !hit(1439, 7) && !hit(1439, 7.03) && hit(1439, 7.09))
        precondition(!hit(1439, 8))
    }

    static func mouse(_ type: NSEvent.EventType) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                           context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
    }
    static func motion() {
        var s = DesktopStream(size: size, verticalFraction: 0.5)
        precondition(s.begin([]) == [.desktop(.move(0, 450))])
        precondition(s.move(dx: 20, dy: -1000, now: 1) == [.desktop(.move(20, 0))])
        precondition(s.move(dx: 0.3, dy: 2, now: 1.001).isEmpty)
        precondition(s.move(dx: 0.3, dy: 3, now: 1.002).isEmpty)
        precondition(s.handle(mouse(.leftMouseDown), now: 1.003) == [.desktop(.move(21, 5)), .desktop(.button(0, true, 1))])
        precondition(s.move(dx: -40, dy: 999, now: 1.015) == [.desktop(.move(0, 900))])
        precondition(s.handle(mouse(.leftMouseUp), now: 1.02) == [.desktop(.button(0, false, 1))])
        precondition(s.handle(mouse(.leftMouseDown), now: 1.03) == [.desktop(.button(0, true, 1))])
        _ = s.handle(mouse(.leftMouseUp), now: 1.04)
        precondition(s.handle(mouse(.leftMouseDown), now: 1.05) == [.desktop(.button(0, true, 2))])
        _ = s.handle(mouse(.leftMouseUp), now: 1.06)
        for _ in 0..<4 { precondition(s.move(dx: -1, dy: 0, now: 2).isEmpty) }
        precondition(s.move(dx: -1, dy: 0, now: 2.1) == [.leave])
        precondition(s.closed && s.flush(now: 3).isEmpty)
    }

    static func keyboard() {
        var s = DesktopStream(size: size, verticalFraction: 0)
        func key(_ type: NSEvent.EventType, _ code: UInt16, _ flags: NSEvent.ModifierFlags = [], repeatKey: Bool = false) -> [Frame] {
            let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: repeatKey, keyCode: code)!
            return s.handle(e, now: 3)
        }
        precondition(s.begin(.shift) == [.desktop(.move(0, 0)), .desktop(.modifiers(1))])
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
