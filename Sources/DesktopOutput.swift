import CoreGraphics
import Carbon.HIToolbox

/// The receiver owns one output for the duration of an approved desktop session.
/// Only events from the session's validated, ordered stream reach this object.
final class DesktopOutput {
    private let source = CGEventSource(stateID: .privateState)
    private let post: (CGEvent) -> Void
    private var position: CGPoint?
    private var buttons = [UInt8: UInt8]() // button -> click count
    private var keys = Set<CGKeyCode>()
    private var modifiers: CGEventFlags = []

    init(sink: @escaping (CGEvent) -> Void = { $0.post(tap: .cghidEventTap) }) {
        post = sink
        source?.localEventsSuppressionInterval = 0
    }

    deinit { releaseAll() }

    private static func flags(_ bits: UInt8) -> CGEventFlags {
        var result: CGEventFlags = []
        if bits & 1 != 0 { result.insert(.maskShift) }
        if bits & 2 != 0 { result.insert(.maskControl) }
        if bits & 4 != 0 { result.insert(.maskAlternate) }
        if bits & 8 != 0 { result.insert(.maskCommand) }
        if bits & 16 != 0 { result.insert(.maskAlphaShift) }
        if bits & 32 != 0 { result.insert(.maskSecondaryFn) }
        return result
    }

    // Caps Lock and Fn travel as flags. Avoid toggling the local keyboard's
    // lock state or triggering the standalone Globe action on the receiver.
    private func changeModifiers(to next: CGEventFlags) -> Bool {
        let flagsOnly: CGEventFlags = [.maskAlphaShift, .maskSecondaryFn]
        modifiers.subtract(flagsOnly)
        modifiers.formUnion(next.intersection(flagsOnly))
        let codes: [(CGEventFlags, Int)] = [
            (.maskShift, kVK_Shift), (.maskControl, kVK_Control),
            (.maskAlternate, kVK_Option), (.maskCommand, kVK_Command)
        ]
        for (flag, code) in codes where modifiers.contains(flag) != next.contains(flag) {
            let down = next.contains(flag)
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code),
                                      keyDown: down) else { return false }
            modifiers.formSymmetricDifference(flag)
            event.flags = modifiers
            post(event)
        }
        return true
    }

    private func mouse(_ type: CGEventType, _ id: UInt8, at point: CGPoint, clicks: UInt8) -> Bool {
        guard let button = CGMouseButton(rawValue: UInt32(id)),
              let event = CGEvent(mouseEventSource: source, mouseType: type,
                                  mouseCursorPosition: point, mouseButton: button) else { return false }
        let previous = position ?? point
        event.setIntegerValueField(.mouseEventDeltaX, value: Int64(point.x - previous.x))
        event.setIntegerValueField(.mouseEventDeltaY, value: Int64(point.y - previous.y))
        event.setIntegerValueField(.mouseEventClickState, value: Int64(clicks))
        event.flags = modifiers
        post(event)
        position = point
        return true
    }

    func apply(_ input: DesktopInput) -> Bool {
        switch input {
        case .move(let x, let y):
            let point = CGPoint(x: Int(x), y: Int(y))
            guard let id = buttons.keys.min() else { return mouse(.mouseMoved, 0, at: point, clicks: 0) }
            let drag: [CGEventType] = [.leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
            return mouse(drag[Int(id)], id, at: point, clicks: buttons[id] ?? 1)
        case .button(let id, let down, let count):
            guard let position, id < 3, (1...3).contains(count),
                  down == (buttons[id] == nil) else { return false }
            let types: [CGEventType] = down ? [.leftMouseDown, .rightMouseDown, .otherMouseDown]
                                            : [.leftMouseUp, .rightMouseUp, .otherMouseUp]
            guard mouse(types[Int(id)], id, at: position, clicks: buttons[id] ?? count) else { return false }
            buttons[id] = down ? count : nil
        case .scroll(let vertical, let horizontal):
            guard let position,
                  let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                                      wheel1: Int32(vertical), wheel2: Int32(horizontal), wheel3: 0)
            else { return false }
            event.location = position
            event.flags = modifiers
            post(event)
        case .key(let code, let down, let repeated, let bits):
            guard position != nil else { return false }
            // An up event for a key initially held on A must not release a B key.
            if !down && !keys.contains(code) { return true }
            if down && repeated != keys.contains(code) { return false }
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: code,
                                      keyDown: down) else { return false }
            event.flags = Self.flags(bits).union(event.flags.intersection([.maskNumericPad, .maskSecondaryFn]))
            event.setIntegerValueField(.keyboardEventAutorepeat, value: repeated ? 1 : 0)
            post(event)
            if down { keys.insert(code) } else { keys.remove(code) }
        case .modifiers(let bits):
            return position != nil && changeModifiers(to: Self.flags(bits))
        }
        return true
    }

    func releaseAll() {
        for code in keys {
            if let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false) {
                event.flags = modifiers
                post(event)
            }
        }
        for (id, clicks) in buttons { _ = apply(.button(id, false, clicks)) }
        _ = changeModifiers(to: [])
        keys.removeAll()
        buttons.removeAll()
        modifiers = []
        position = nil
    }
}
