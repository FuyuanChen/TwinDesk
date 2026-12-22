import AppKit

// Only sample the cursor on A while both users have approved desktop control.
// Require a fresh approach to the edge, without a local drag in progress.
struct RightEdge {
    private var armed = false
    private var since: TimeInterval?

    mutating func reached(_ p: CGPoint, in screen: CGRect, buttons: Int, now: TimeInterval) -> Bool {
        if buttons != 0 || !screen.contains(p) {
            self = RightEdge()
            return false
        }
        if p.x < screen.maxX - 1.5 {
            if p.x <= screen.maxX - 6 { armed = true }
            since = nil
            return false
        }
        guard armed else { return false }
        if since == nil { since = now }
        guard let since, now - since >= 0.08 else { return false }
        self = RightEdge()
        return true
    }
}

extension NSEvent.ModifierFlags {
    var desktopBits: UInt8 {
        let supported: [Self] = [.shift, .control, .option, .command, .capsLock, .function]
        return supported.enumerated().reduce(0) { bits, item in
            contains(item.element) ? bits | (1 << item.offset) : bits
        }
    }
}

// The active capture window supplies relative deltas. Retain fractional motion
// and combine consecutive moves, flushing before clicks and keyboard events.
struct DesktopStream {
    private let size: CGSize
    private let doubleClickInterval: TimeInterval
    private var x: CGFloat = 0
    private var y: CGFloat
    private var buttons = Set<UInt8>()
    private var click: (id: UInt8, x: CGFloat, y: CGFloat, time: TimeInterval, count: UInt8)?
    private var keys = Set<UInt16>()
    private var modifiers: UInt8 = 0
    private var pending: Frame?
    private var last: Frame?
    private var lastSent: TimeInterval = 0
    private var scrollX: CGFloat = 0
    private var scrollY: CGFloat = 0
    private(set) var closed = false

    init(size: CGSize, verticalFraction: CGFloat, doubleClickInterval: TimeInterval = 0.5) {
        self.doubleClickInterval = doubleClickInterval
        self.size = size
        y = (size.height - 1) * min(1, max(0, verticalFraction))
    }
    var verticalFraction: CGFloat { y / (size.height - 1) }
    private var position: Frame {
        .desktop(.move(UInt16(max(x, 0).rounded()), UInt16(y.rounded())))
    }

    mutating func begin(_ flags: NSEvent.ModifierFlags) -> [Frame] {
        last = position
        modifiers = flags.desktopBits
        return [position] + (modifiers == 0 ? [] : [.desktop(.modifiers(modifiers))])
    }

    mutating func flush(now: TimeInterval) -> [Frame] {
        guard !closed, let pending else { return [] }
        self.pending = nil
        guard last != pending else { return [] }
        last = pending
        lastSent = now
        return [pending]
    }

    mutating func move(dx: CGFloat, dy: CGFloat, now: TimeInterval) -> [Frame] {
        guard !closed, dx.isFinite, dy.isFinite else { return [] }
        x = min(size.width - 1, x + dx)
        y = min(size.height - 1, max(0, y + dy))
        if !buttons.isEmpty { x = max(0, x) }
        if x < -4 {
            closed = true
            return [.leave]
        }
        pending = position
        return now - lastSent >= 0.01 ? flush(now: now) : []
    }

    mutating func handle(_ e: NSEvent, now: TimeInterval) -> [Frame] {
        guard !closed else { return [] }
        switch e.type {
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            return move(dx: e.deltaX, dy: e.deltaY, now: now)
        case .keyDown where e.keyCode == 53:
            closed = true
            return [.leave]
        default: break
        }

        var frames = flush(now: now)
        switch e.type {
        case .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp:
            guard (0...2).contains(e.buttonNumber) else { break }
            let id = UInt8(e.buttonNumber)
            let down = [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(e.type)
            guard down ? buttons.insert(id).inserted : buttons.remove(id) != nil else { break }
            // A's pointer is stationary. Compare B's coordinates so a quick
            // click in a different target does not become a double click.
            var count: UInt8 = 1
            if let click, click.id == id {
                if !down { count = click.count }
                else if now - click.time <= doubleClickInterval,
                        abs(x - click.x) <= 4, abs(y - click.y) <= 4 {
                    count = min(3, click.count + 1)
                }
            }
            if down { click = (id, x, y, now, count) }
            frames.append(.desktop(.button(id, down, count)))
        case .scrollWheel:
            let scale: CGFloat = e.hasPreciseScrollingDeltas ? 1 : 12
            scrollX += e.scrollingDeltaX * scale
            scrollY += e.scrollingDeltaY * scale
            func pixels(_ amount: inout CGFloat) -> Int16 {
                let n = Int16(min(32767, max(-32768, amount.rounded())))
                amount -= CGFloat(n)
                return n
            }
            let v = pixels(&scrollY), h = pixels(&scrollX)
            if v != 0 || h != 0 { frames.append(.desktop(.scroll(v, h))) }
        case .flagsChanged:
            let next = e.modifierFlags.desktopBits
            if modifiers & 8 != 0, next & 8 == 0 {
                // AppKit can omit the key-up for a Command shortcut.
                for key in keys.sorted() { frames.append(.desktop(.key(key, false, false, modifiers))) }
                keys.removeAll()
            }
            if next != modifiers {
                modifiers = next
                frames.append(.desktop(.modifiers(next)))
            }
        case .keyDown, .keyUp:
            let key = e.keyCode
            guard key < 127, !(54...63).contains(key) else { break }
            let down = e.type == .keyDown
            if down {
                if e.isARepeat && !keys.contains(key) { break }
                if !keys.insert(key).inserted && !e.isARepeat {
                    // Repeating a shortcut while holding Command can yield
                    // distinct key-downs without the intervening key-up.
                    guard e.modifierFlags.contains(.command) else { break }
                    frames.append(.desktop(.key(key, false, false, e.modifierFlags.desktopBits)))
                }
            } else if keys.remove(key) == nil { break }
            frames.append(.desktop(.key(key, down, down && e.isARepeat, e.modifierFlags.desktopBits)))
        default: break
        }
        return frames
    }
}
