import CoreGraphics

/// Construct Quartz events in memory. The test sink never posts to the desktop.
@main
struct DesktopOutputTests {
    static func main() {
        var events = [CGEvent]()
        let output = DesktopOutput { events.append($0) }
        precondition(!output.apply(.button(0, true, 1)))
        precondition(!output.apply(.key(0, true, false, 0)))
        precondition(!output.apply(.modifiers(1)) && events.isEmpty)
        let down: [CGEventType] = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        let drag: [CGEventType] = [.leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        let up: [CGEventType] = [.leftMouseUp, .rightMouseUp, .otherMouseUp]
        for index in 0..<3 {
            let id = UInt8(index)
            events.removeAll()
            precondition(output.apply(.move(4, 10)))
            precondition(output.apply(.button(id, true, 2)))
            precondition(!output.apply(.button(id, true, 2)))
            precondition(output.apply(.move(8, 7)))
            precondition(output.apply(.button(id, false, 2)))
            precondition(events.map(\.type) == [.mouseMoved, down[index], drag[index], up[index]])
            for event in events.dropFirst() {
                precondition(event.getIntegerValueField(.mouseEventButtonNumber) == Int64(id))
                precondition(event.getIntegerValueField(.mouseEventClickState) == 2)
            }
            precondition(events[2].getIntegerValueField(.mouseEventDeltaX) == 4)
            precondition(events[2].getIntegerValueField(.mouseEventDeltaY) == -3)
            precondition(events[3].location == CGPoint(x: 8, y: 7))
        }
        precondition(!output.apply(.button(3, true, 1)))
        precondition(!output.apply(.button(0, false, 1)))
        events.removeAll()
        precondition(output.apply(.modifiers(9)))
        precondition(output.apply(.scroll(-30, 17)))
        precondition(events.map(\.type) == [.flagsChanged, .flagsChanged, .scrollWheel])
        precondition(events[2].flags == [.maskCommand, .maskShift])
        precondition(events[2].location == CGPoint(x: 8, y: 7))
        precondition(events[2].getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == -30)
        precondition(events[2].getIntegerValueField(.scrollWheelEventPointDeltaAxis2) == 17)
        print("PASS: desktop movement, clicks, drag, button pairing, two-axis scrolling")

        events.removeAll()
        precondition(output.apply(.key(0, false, false, 9)) && events.isEmpty)
        precondition(!output.apply(.key(0, true, true, 9)))
        precondition(output.apply(.key(0, true, false, 9)))
        precondition(!output.apply(.key(0, true, false, 9)))
        precondition(output.apply(.key(0, true, true, 9)))
        precondition(output.apply(.key(0, false, false, 9)))
        precondition(events.map(\.type) == [.keyDown, .keyDown, .keyUp])
        precondition(events[0].flags == [.maskCommand, .maskShift])
        precondition(events[0].getIntegerValueField(.keyboardEventAutorepeat) == 0)
        precondition(events[1].getIntegerValueField(.keyboardEventAutorepeat) == 1)
        precondition(output.apply(.modifiers(6)))
        precondition(output.apply(.key(8, true, false, 54)))
        precondition(events.last?.flags == [.maskControl, .maskAlternate, .maskAlphaShift, .maskSecondaryFn])
        precondition(output.apply(.button(0, true, 1)))
        precondition(events.last?.flags == [.maskControl, .maskAlternate])
        precondition(output.apply(.modifiers(54)))
        events.removeAll()
        output.releaseAll()
        output.releaseAll()
        precondition(events.map(\.type) == [.keyUp, .leftMouseUp, .flagsChanged, .flagsChanged])
        precondition(events[0].getIntegerValueField(.keyboardEventKeycode) == 8)
        precondition(events.last?.flags == [])
        precondition(!output.apply(.scroll(5, 0)))
        precondition(output.apply(.move(20, 30)))
        precondition(events.last?.type == .mouseMoved && events.last?.flags == [])
        precondition(events.last?.getIntegerValueField(.mouseEventDeltaX) == 0)
        print("PASS: desktop modifiers, repeat, held-input release, clean re-entry")

        // Verify only event construction on B, independent of whether the OS
        // lets A receive the original shortcut. The sink stays in memory.
        let chords: [(UInt8, CGEventFlags, Int64)] = [(2, .maskControl, 59), (8, .maskCommand, 55)]
        for (bits, flags, key) in chords {
            events.removeAll()
            precondition(output.apply(.modifiers(bits)))
            precondition(output.apply(.key(48, true, false, bits)))
            precondition(output.apply(.key(48, false, false, bits)))
            precondition(output.apply(.modifiers(0)))
            precondition(events.map(\.type) == [.flagsChanged, .keyDown, .keyUp, .flagsChanged])
            precondition(events.map { $0.getIntegerValueField(.keyboardEventKeycode) } == [key, 48, 48, key])
            precondition(events.map(\.flags) == [flags, flags, flags, []])
        }
        print("PASS: synthetic Control-Tab and Command-Tab event order and release in memory")

        // A cable pull can interrupt several overlapping presses, including
        // ordinary keys that were already held when the chord started.
        events.removeAll()
        precondition(output.apply(.key(0, true, false, 0)))
        precondition(output.apply(.modifiers(15)))
        precondition(output.apply(.key(48, true, false, 15)))
        for button in UInt8(0)...2 { precondition(output.apply(.button(button, true, 1))) }
        events.removeAll()
        output.releaseAll()
        output.releaseAll()
        let released = events.filter { $0.type == .keyUp }.map { $0.getIntegerValueField(.keyboardEventKeycode) }
        precondition(released.sorted() == [0, 48] && events.count == 9)
        precondition(events.filter { $0.type == .flagsChanged }.count == 4 && events.last?.flags == [])
        for type in up { precondition(events.filter { $0.type == type }.count == 1) }
        precondition(output.apply(.move(99, 123)) && events.last?.flags == [])
        precondition(events.last?.type == .mouseMoved)
        print("PASS: disconnect releases overlapping chords and all three mouse buttons once")
    }
}
