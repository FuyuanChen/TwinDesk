import AppKit

// B's physical position relative to A. Mouse deltas always keep their sign.
enum DesktopSide: String { case left, right }

// AppKit uses a bottom-left origin for screens and NSEvent.mouseLocation.
// Quartz uses a top-left origin for cursor placement. Both use global points.
struct CaptureScreen: Equatable {
    let id: CGDirectDisplayID
    let frame: CGRect
    let bounds: CGRect

    func contains(_ p: CGPoint) -> Bool {
        p.x >= frame.minX && p.x < frame.maxX && covers(y: p.y)
    }

    func covers(y: CGFloat) -> Bool { y > frame.minY && y <= frame.maxY }

    func isOuterEdge(_ p: CGPoint, side: DesktopSide, in screens: [CaptureScreen]) -> Bool {
        guard contains(p) else { return false }
        let distance = side == .left ? p.x - frame.minX : frame.maxX - 1 - p.x
        return distance <= 0.5 && !screens.contains { other in
            guard other.covers(y: p.y) else { return false }
            return side == .left ? other.frame.minX < frame.minX : other.frame.maxX > frame.maxX
        }
    }

    func fraction(at p: CGPoint) -> CGFloat {
        min(1, max(0, (frame.maxY - p.y) / max(1, frame.height - 1)))
    }

    func returnPoint(fraction: CGFloat, side: DesktopSide, overflow: CGFloat? = nil) -> CGPoint {
        // Continue a sweep onto A. Leave enough room for a fresh approach,
        // but stay below the distance that would re-arm the edge immediately.
        let defaultInset: CGFloat = side == .left ? 14 : 13
        let inset = min(overflow.map { min(30, max(6, $0)) } ?? defaultInset, (bounds.width - 1) / 2)
        return CGPoint(x: side == .left ? bounds.minX + inset : bounds.maxX - 1 - inset,
                       y: bounds.minY + min(1, max(0, fraction)) * (bounds.height - 1))
    }
}

// Only sample the cursor on A while both users have approved desktop control.
// Require a fresh approach to the edge, without a local drag in progress.
struct DesktopEdge {
    static let tickInterval: TimeInterval = 1.0 / 120
    let side: DesktopSide
    private let shortApproachAfter: TimeInterval
    private var armed = false
    private typealias Sample = (display: CGDirectDisplayID, distance: CGFloat, time: TimeInterval)
    private var previous: Sample?
    private var earlier: Sample?
    private var dwell: (display: CGDirectDisplayID, since: TimeInterval)?

    init(side: DesktopSide, returnedAt: TimeInterval? = nil) {
        self.side = side
        shortApproachAfter = returnedAt.map { $0 + 0.12 } ?? -.infinity
    }

    mutating func reached(_ p: CGPoint, in screens: [CaptureScreen], buttons: Int, now: TimeInterval) -> CaptureScreen? {
        guard buttons == 0, let screen = screens.first(where: { $0.contains(p) }) else {
            armed = false
            previous = nil
            earlier = nil
            dwell = nil
            return nil
        }
        // minX and maxX - 1 are the two outermost cursor positions.
        let distance = side == .left ? p.x - screen.frame.minX : screen.frame.maxX - 1 - p.x
        let prior = previous
        let start = earlier
        earlier = prior
        previous = (screen.id, distance, now)
        // Returning places the local cursor a few points inside the edge.
        // Resist the immediate rebound, then accept short deliberate retries.
        // An application switch may delay the timer. The previous point
        // may be the last inner sample before the cursor reaches the edge.
        let wasInside = prior.map { $0.display == screen.id && $0.distance >= 6 } ?? false
        // A real inward movement after the return warp distinguishes an
        // immediate retry from the tail of the movement that just left B.
        let deliberateRetry = prior.map {
            $0.display == screen.id && $0.distance >= 6 && distance - $0.distance >= 6
        } ?? false
        if distance >= 32 || deliberateRetry ||
            (now >= shortApproachAfter && (distance >= 6 || wasInside)) { armed = true }
        // A seam between local displays must never activate the receiver.
        guard armed, screen.isOuterEdge(p, side: side, in: screens) else {
            dwell = nil
            return nil
        }
        // A clear outward push can cross on the first sample at the edge.
        // A stale sample or a screen change must never count as a fast push.
        // A quick sweep may land a few points inside the edge for one
        // poll. Count both samples only if they form a continuous approach.
        let fast = prior.map { last in
            guard last.display == screen.id, now > last.time, now - last.time <= 0.020,
                  last.distance > distance else { return false }
            if last.distance - distance >= 8 { return true }
            guard let start, start.display == screen.id, start.time < last.time,
                  now - start.time <= 0.020, start.distance > last.distance else { return false }
            return start.distance - distance >= 8
        } ?? false
        if !fast {
            if dwell?.display != screen.id { dwell = (screen.id, now) }
            guard let dwell, now - dwell.since >= 0.012 else { return nil }
        }
        self = DesktopEdge(side: side)
        return screen
    }
}

extension NSEvent.ModifierFlags {
    var desktopBits: UInt8 {
        // This also runs on every move. Keep the wire bit order explicit
        // without constructing a collection in the event callback.
        var bits: UInt8 = 0
        if contains(.shift) { bits |= 1 }
        if contains(.control) { bits |= 2 }
        if contains(.option) { bits |= 4 }
        if contains(.command) { bits |= 8 }
        if contains(.capsLock) { bits |= 16 }
        if contains(.function) { bits |= 32 }
        return bits
    }
}

// The active capture window supplies relative deltas. Retain fractional motion
// and combine consecutive moves, flushing before clicks and keyboard events.
struct DesktopStream {
    static let moveInterval: TimeInterval = 0.004
    private let size: CGSize
    private let side: DesktopSide
    private let doubleClickInterval: TimeInterval
    private var x: CGFloat
    private var y: CGFloat
    private let entryTime: TimeInterval
    private var firstMotion = true
    private var movedIntoB = false
    private var approach: (start: CGFloat, time: TimeInterval)?
    private(set) var returnOverflow: CGFloat?
    private var returnOvershoot: CGFloat = 0
    private var lastReturnPush: TimeInterval = -.infinity
    private var buttons = Set<UInt8>()
    private var click: (id: UInt8, x: CGFloat, y: CGFloat, time: TimeInterval, count: UInt8)?
    private var keyDownModifiers = [UInt16: UInt8]()
    private var modifiers: UInt8 = 0
    private var pending: Frame?
    var movePending: Bool { pending != nil && !closed }
    private var last: Frame?
    private var lastSent: TimeInterval = -.infinity
    private var scrollX: CGFloat = 0
    private var scrollY: CGFloat = 0
    private(set) var closed = false

    init(size: CGSize, verticalFraction: CGFloat, now: TimeInterval, side: DesktopSide = .right,
         doubleClickInterval: TimeInterval = 0.5) {
        self.doubleClickInterval = doubleClickInterval
        self.size = size
        self.side = side
        entryTime = now
        let inset = min(20, (size.width - 1) / 2)
        x = side == .left ? size.width - 1 - inset : inset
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
        guard dx != 0 || dy != 0 else { return [] }
        // The first delta may arrive long after focus changed. Never let a
        // single stale sample take us straight back to A.
        let initial = firstMotion
        firstMotion = false
        let distance = side == .left ? size.width - 1 - x : x
        let towardA = side == .left ? dx : -dx
        let nextX = x + dx
        let beyondReturnEdge = towardA - distance
        if initial && buttons.isEmpty && beyondReturnEdge > 12 { return [] }
        x = min(size.width - 1, max(0, nextX))
        y = min(size.height - 1, max(0, y + dy))
        if (side == .left ? size.width - 1 - x : x) >= 28 { movedIntoB = true }
        let canReturn = !initial && buttons.isEmpty && (movedIntoB || now - entryTime >= 0.060)
        // A continuous sweep should cross on the same sample that reaches
        // the edge. An isolated nudge while aiming at a scrollbar should not.
        if towardA > 0 && buttons.isEmpty && distance > 0 {
            let prior = approach.flatMap { now >= $0.time && now - $0.time <= 0.050 ? $0.start : nil }
            approach = (prior ?? distance, now)
            if canReturn && beyondReturnEdge >= 0 && (distance >= 24 || (prior ?? 0) >= 6) {
                returnOverflow = beyondReturnEdge
                closed = true
                return [.leave]
            }
        } else if towardA < 0 || !buttons.isEmpty || distance <= 0 {
            // A diagonal sweep can contain vertical-only samples. They
            // neither cancel the approach nor extend its 50 ms lifetime.
            approach = nil
        }
        // Keep the deliberate push fallback for an ambiguous start right
        // at the edge, including after a drag or initial bounce protection.
        if beyondReturnEdge > 0 && canReturn {
            if now - lastReturnPush > 0.20 || now < lastReturnPush { returnOvershoot = 0 }
            lastReturnPush = now
            returnOvershoot += beyondReturnEdge
        } else if dx != 0 || !buttons.isEmpty {
            returnOvershoot = 0
        }
        if returnOvershoot >= 12 {
            returnOverflow = beyondReturnEdge
            closed = true
            return [.leave]
        }
        pending = position
        return now >= lastSent + Self.moveInterval ? flush(now: now) : []
    }

    mutating func handle(_ e: NSEvent, now: TimeInterval, capsLock: Bool? = nil) -> [Frame] {
        guard !closed else { return [] }
        var flags = e.modifierFlags.desktopBits
        if let capsLock {
            let bit = NSEvent.ModifierFlags.capsLock.desktopBits
            flags = capsLock ? flags | bit : flags & ~bit
        }
        switch e.type {
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            if flags == modifiers { return move(dx: e.deltaX, dy: e.deltaY, now: now) }
            var frames = flush(now: now)
            syncModifiers(flags, into: &frames)
            frames += move(dx: e.deltaX, dy: e.deltaY, now: now)
            return frames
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
            // Mouse events can be the first indication of a missed modifier
            // transition. Flush older moves before changing their flags.
            syncModifiers(flags, into: &frames)
            returnOvershoot = 0
            approach = nil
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
            syncModifiers(flags, into: &frames)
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
            syncModifiers(flags, into: &frames)
        case .keyDown, .keyUp:
            let key = e.keyCode
            guard key < 127, !(54...63).contains(key) else { break }
            let down = e.type == .keyDown
            // Ignore stale releases and repeats from before control began.
            if (!down || e.isARepeat) && keyDownModifiers[key] == nil { break }
            // A shortcut can arrive without a preceding flagsChanged event.
            // Send the modifier transition before its associated key.
            syncModifiers(flags, into: &frames)
            if down {
                if e.isARepeat {
                    guard keyDownModifiers[key] != nil else { break }
                } else {
                    // Repeating a shortcut while holding Command can yield
                    // distinct key-downs without the intervening key-up.
                    if keyDownModifiers[key] != nil {
                        guard e.modifierFlags.contains(.command) else { break }
                        frames.append(.desktop(.key(key, false, false, modifiers)))
                    }
                    keyDownModifiers[key] = modifiers
                }
            } else if keyDownModifiers.removeValue(forKey: key) == nil { break }
            frames.append(.desktop(.key(key, down, down && e.isARepeat, modifiers)))
        default: break
        }
        return frames
    }

    private mutating func syncModifiers(_ next: UInt8, into frames: inout [Frame]) {
        guard next != modifiers else { return }
        let command = NSEvent.ModifierFlags.command.desktopBits
        if modifiers & command != 0, next & command == 0 {
            // AppKit can omit Command shortcut key-ups. Release only those
            // keys, preserving ordinary keys held before Command went down.
            let pending = keyDownModifiers.filter { $0.value & command != 0 }
            for key in pending.keys.sorted() {
                frames.append(.desktop(.key(key, false, false, modifiers)))
                keyDownModifiers[key] = nil
            }
        }
        modifiers = next
        frames.append(.desktop(.modifiers(next)))
    }
}
