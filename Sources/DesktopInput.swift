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

    func returnPoint(fraction: CGFloat, side: DesktopSide, overflow: CGFloat? = nil, remainingY: CGFloat = 0) -> CGPoint {
        // A pointer crossing owns exactly the motion left over from B.
        // Only non-pointer exits (Esc, disconnect) use a fixed safe inset.
        let inset = min(bounds.width - 1, max(0, overflow ?? (side == .left ? 14 : 13)))
        let y = min(bounds.height - 1, max(0, fraction * (bounds.height - 1) + remainingY))
        return CGPoint(x: side == .left ? bounds.minX + inset : bounds.maxX - 1 - inset,
                       y: bounds.minY + y)
    }
}

// Only sample the cursor on A while both users have approved desktop control.
// Require a fresh approach to the edge, without a local drag in progress.
struct DesktopEdge {
    static let tickInterval: TimeInterval = 1.0 / 120
    let side: DesktopSide
    private let shortApproachAfter: TimeInterval
    private let verifiedReentry: Bool
    private var armed = false
    private typealias Sample = (display: CGDirectDisplayID, distance: CGFloat, time: TimeInterval)
    private var previous: Sample?
    private var earlier: Sample?
    private var dwell: (display: CGDirectDisplayID, since: TimeInterval)?

    init(side: DesktopSide, returnedAt: TimeInterval? = nil, verifiedReentry: Bool = false) {
        self.side = side
        self.verifiedReentry = verifiedReentry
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
        // Separate the landing from re-entry. Even a large return warp
        // must not arm this edge by itself during the rebound interval.
        let sameDisplay = prior?.display == screen.id
        let wasInside = sameDisplay && (prior?.distance ?? 0) >= 6
        let deliberateRetry = sameDisplay && distance - (prior?.distance ?? 0) >= 6
        let shortRetry = shortApproachAfter.isFinite && sameDisplay &&
            (prior?.distance ?? 0) > 0.5 && distance <= 0.5
        // Exclusive mode also checks a fresh outward report in the worker.
        // A short return stroke can immediately re-enter from 1–2 points
        // inside A. A stationary landing on the edge cannot trigger it.
        let freshStroke = verifiedReentry && sameDisplay && distance <= 0.5 &&
            prior.map { $0.distance > 0.5 && now > $0.time && now - $0.time <= 0.020 } == true
        if freshStroke || deliberateRetry || (now >= shortApproachAfter && (distance >= 6 || wasInside || shortRetry)) {
            armed = true
        }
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
        if !fast && !freshStroke {
            if dwell?.display != screen.id { dwell = (screen.id, now) }
            guard let dwell, now - dwell.since >= 0.012 else { return nil }
        }
        self = DesktopEdge(side: side, verifiedReentry: verifiedReentry)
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

// An explicit control action has no crossing sample. A natural entry carries
// only the remaining movement in logical points, after reaching the seam.
enum DesktopEntry {
    case manual
    case edge(overflow: CGFloat, remainingY: CGFloat, gain: CGFloat)
}

// The exclusive mouse reports wheel counts, not AppKit scrolling deltas.
// Track only the current stroke, with no delayed events or momentum.
private struct M240Wheel {
    private static let base: CGFloat = 32
    let factor: CGFloat
    private var last: (time: TimeInterval, direction: Int)?
    private var interval: TimeInterval?
    private var step = Self.base

    init(factor: CGFloat) { self.factor = factor }

    mutating func pixels(_ counts: Int, at time: TimeInterval?) -> CGFloat {
        let direction = counts.signum()
        let ticks = abs(counts)
        defer { last = time.map { ($0, direction) } }
        // Independently rounded uptimes can straddle an exact deadline
        // by one representable step, even within a single stroke.
        guard let time, let last, last.direction == direction,
              time >= last.time, time.nextUp < last.time + 0.160 else {
            interval = nil
            step = Self.base
            return CGFloat(counts) * step * factor
        }

        // Use the worker clock. A main-queue stall can deliver an entire
        // stroke at once. Bunched callbacks alone don't prove higher speed.
        let gap = time - last.time
        var total = CGFloat(ticks) * Self.base
        let accelerated = min(ticks, 4)
        if time.nextUp >= last.time + 0.002 {
            let period = gap / Double(ticks)
            // A multi-count report has no intermediate clock. Assume even
            // spacing and integrate the ramp once per count, still producing
            // a single scroll. Bound the amplified portion of outlier reports.
            for _ in 0..<accelerated {
                // Average adjacent intervals to damp alternating Bluetooth
                // jitter. Limit smoothing when deliberately slowing down.
                let filtered = interval.map { max(period - 0.018, (period + $0) / 2) } ?? period
                interval = period
                let pace = min(1, max(0, (0.160 - filtered) / 0.145))
                let target = Self.base + 88 * CGFloat(pace * pace)
                step = min(step + 24, target)
                total += step - Self.base
            }
        } else {
            total += CGFloat(accelerated) * (step - Self.base)
        }
        return CGFloat(direction) * total * factor
    }
}

// AppKit and the exclusive mouse share the same receiver coordinates and
// event order. Keep fractional motion and flush before clicks and keys.
struct DesktopStream {
    static let moveInterval: TimeInterval = 0.004
    private static let wheelStep: CGFloat = 12
    private let size: CGSize
    private let side: DesktopSide
    private(set) var gain: CGFloat
    private var motion: M240Motion?
    private var adaptiveWheel: M240Wheel?
    private let doubleClickInterval: TimeInterval
    private var x: CGFloat
    private var y: CGFloat
    private let entryTime: TimeInterval
    private var firstMotion = true
    private var movedIntoB = false
    private var approach: (start: CGFloat, time: TimeInterval)?
    private(set) var returnOverflow: CGFloat?
    private var remainingY: CGFloat = 0
    private var buttons = [UInt8: Click]() // each hold has its own drag origin
    private var lastM240Time: (delivery: TimeInterval, sample: TimeInterval)?
    private struct Click {
        enum Motion { case tap, pendingDrag, sentDrag }
        let id: UInt8
        let x, y: CGFloat
        let time: TimeInterval
        let count: UInt8
        var motion = Motion.tap

        func contains(_ x: CGFloat, _ y: CGFloat) -> Bool {
            abs(x - self.x) <= 4 && abs(y - self.y) <= 4
        }
    }
    private var click: Click?
    private var keyDownModifiers = [UInt16: UInt8]()
    private var modifiers: UInt8 = 0
    private var pending: Frame?
    var movePending: Bool { pending != nil && !closed }
    private var last: Frame?
    private var lastSent: TimeInterval = -.infinity

    // A burst tail is due relative to the last frame sent, not its arrival.
    func pendingDelay(now: TimeInterval) -> TimeInterval? {
        guard movePending else { return nil }
        guard motion != nil else { return Self.moveInterval }
        return max(0, min(Self.moveInterval, lastSent + Self.moveInterval - now))
    }

    mutating func followSpeed(_ profile: M240SpeedProfile) {
        motion = M240Motion(profile, entryTime: entryTime)
    }

    mutating func followWheelSpeed(factor: CGFloat) {
        adaptiveWheel = M240Wheel(factor: factor)
    }
    private var scrollX: CGFloat = 0
    private var scrollY: CGFloat = 0
    private(set) var closed = false

    init(size: CGSize, verticalFraction: CGFloat, now: TimeInterval, side: DesktopSide = .right,
         doubleClickInterval: TimeInterval = 0.5, entry: DesktopEntry = .manual) {
        self.doubleClickInterval = doubleClickInterval
        self.size = size
        self.side = side
        entryTime = now
        let inset: CGFloat
        let seamY = (size.height - 1) * min(1, max(0, verticalFraction))
        switch entry {
        case .manual:
            inset = min(20, (size.width - 1) / 2)
            gain = 1
            y = seamY
        case .edge(let overflow, let remainingY, let scale):
            // Map the seam height across displays before applying the Y
            // remainder. Keep fractional positions until wire serialization.
            inset = min(size.width - 1, max(0, overflow.isFinite ? overflow : 0))
            gain = scale.isFinite && scale > 0 ? scale : 1
            y = min(size.height - 1, max(0, seamY + (remainingY.isFinite ? remainingY : 0)))
        }
        x = side == .left ? size.width - 1 - inset : inset
    }
    var verticalFraction: CGFloat { y / (size.height - 1) }
    func returnPoint(on screen: CaptureScreen) -> CGPoint {
        screen.returnPoint(fraction: verticalFraction, side: side, overflow: returnOverflow, remainingY: remainingY)
    }

    // A coalesced final movement still has to reach the seam on B.
    var edgeFrame: Frame? { returnOverflow != nil && position != last ? position : nil }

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
        for press in buttons.values where press.motion == .pendingDrag {
            buttons[press.id]?.motion = .sentDrag
        }
        guard last != pending else { return [] }
        last = pending
        lastSent = now
        return [pending]
    }

    mutating func move(dx: CGFloat, dy: CGFloat, now: TimeInterval) -> [Frame] {
        move(dx: dx, dy: dy, now: now, reportButtons: nil, sampledAt: now)
    }

    // Subtracting two large uptimes can round an exact interval up.
    // Allow one representable step for independently rounded HID clocks.
    private static func timely(_ end: TimeInterval, since start: TimeInterval,
                               within interval: TimeInterval, exclusive: Bool) -> Bool {
        guard exclusive else { return end - start <= interval }
        return end >= start && end <= (start + interval).nextUp
    }

    private mutating func move(dx: CGFloat, dy: CGFloat, now: TimeInterval, reportButtons: UInt8?,
                               sampledAt: TimeInterval) -> [Frame] {
        guard !closed, dx.isFinite, dy.isFinite else { return [] }
        guard dx != 0 || dy != 0 else { return [] }
        // AppKit can deliver stale motion after focus changes. Exclusive
        // reports are fresh, including a reversal just after entering B.
        // A press or release in this report still belongs to B.
        let free = buttons.isEmpty && (reportButtons ?? 0) == 0
        let initial = firstMotion
        firstMotion = false
        let distance = side == .left ? size.width - 1 - x : x
        let towardA = side == .left ? dx : -dx
        // Subtracting a fractional gain from the rightmost X and back can
        // make an exact touch look like a tiny overshoot on the left only.
        let gap = towardA - distance
        let exact = reportButtons != nil && towardA > 0 && abs(gap) <= 1e-9
        let nextX = exact ? (side == .left ? size.width - 1 : 0) : x + dx
        let beyondReturnEdge = exact ? 0 : gap
        if reportButtons == nil && initial && free && beyondReturnEdge > 12 { return [] }
        x = min(size.width - 1, max(0, nextX))
        if (side == .left ? size.width - 1 - x : x) >= 28 { movedIntoB = true }
        let canReturn = free && (reportButtons != nil || movedIntoB || now - entryTime >= 0.060)
        // Only an exact touch is ambiguous. Once motion actually crosses
        // the seam it belongs to A, even after a pause, click or reversal.
        var reached = beyondReturnEdge > 0
        if towardA > 0 && free && distance > 0 {
            let prior = approach.flatMap { sample -> CGFloat? in
                guard sampledAt >= sample.time,
                      Self.timely(sampledAt, since: sample.time, within: 0.050, exclusive: reportButtons != nil)
                else { return nil }
                return sample.start
            }
            approach = (prior ?? distance, sampledAt)
            if beyondReturnEdge == 0 && (distance >= 24 || (prior ?? 0) >= 6) { reached = true }
        } else if towardA < 0 || !free || distance <= 0 {
            approach = nil
        }
        if canReturn && reached && towardA > 0 {
            // Split diagonal events at the seam. Scale the crossing height
            // between displays only once, then apply A's share in A points.
            let consumedY = exact ? dy : dy * (distance / towardA)
            y = min(size.height - 1, max(0, y + consumedY))
            remainingY = dy - consumedY
            returnOverflow = beyondReturnEdge
            closed = true
            return [.leave]
        }
        y = min(size.height - 1, max(0, y + dy))
        // Check every held sample, including movement in the release report.
        // Preserve one outside point if a whole drag folds back into the
        // click area before the normal coalescing timer can send it.
        if !buttons.isEmpty {
            let folded = buttons.values.contains { $0.motion == .pendingDrag && $0.contains(x, y) }
            // Flush the previous point before testing the new one. A second
            // button may be leaving its own click area on this same report.
            let frames = folded ? flush(now: now) : []
            for press in buttons.values where press.motion == .tap && !press.contains(x, y) {
                buttons[press.id]?.motion = .pendingDrag
            }
            if folded { pending = position; return frames }
        }
        pending = position
        return now >= lastSent + Self.moveInterval ? flush(now: now) : []
    }

    // One complete report, with X and Y from the same sample. The caller
    // chooses the wheel direction (negating the signed byte can yield +128).
    mutating func handleM240(dx: Int, dy: Int, buttons: UInt8, wheel: Int, now: TimeInterval,
                             sampledAt: TimeInterval? = nil) -> [Frame] {
        guard !closed, buttons <= 7, (-2048...2047).contains(dx), (-2048...2047).contains(dy),
              (-128...128).contains(wheel), now.isFinite, now >= (lastM240Time?.delivery ?? entryTime) else { return [] }
        // The controller checks report age. A queued first callback can
        // precede stream creation. Use its clock for gestures in either
        // speed mode, while throttling packets by actual delivery time.
        let sample = sampledAt ?? now
        let previous = lastM240Time?.sample ?? 0
        let trusted = sample > 0 && sample <= now && sample >= previous
        let gestureTime = trusted ? sample : now
        // A bad clock must not invalidate later samples in the same batch.
        lastM240Time = (now, trusted ? sample : previous)
        if trusted, let scale = motion?.scale(dx: dx, dy: dy, at: sample, current: gain) {
            gain = scale
        }
        var frames = move(dx: CGFloat(dx) * gain, dy: CGFloat(dy) * gain, now: now,
                          reportButtons: buttons, sampledAt: gestureTime)
        var changed = buttons
        for id in self.buttons.keys { changed ^= 1 << id }
        guard changed != 0 || wheel != 0 else { return frames }

        // A drag ends at the new position. Release old buttons before any
        // new presses, even when both transitions share a report.
        if closed {
            // A wheel tick on the crossing sample is B's last event. Send
            // the edge here so leave() doesn't send it again after scrolling.
            frames = []
            if let edgeFrame { frames.append(edgeFrame); last = edgeFrame }
        } else {
            frames += flush(now: now)
            for down in [false, true] {
                for id: UInt8 in 0...2 where changed & (1 << id) != 0 && (buttons & (1 << id) != 0) == down {
                    button(id, down: down, flags: nil, now: gestureTime, into: &frames)
                }
            }
        }
        if wheel != 0 {
            // Keep zoom and other modified wheel shortcuts at the legacy
            // step, and never carry a burst through a modified gesture.
            let shortcut = modifiers & NSEvent.ModifierFlags([.control, .option, .command]).desktopBits != 0
            let dy: CGFloat
            if shortcut {
                if let factor = adaptiveWheel?.factor { adaptiveWheel = M240Wheel(factor: factor) }
                dy = CGFloat(wheel) * Self.wheelStep
            } else {
                dy = adaptiveWheel?.pixels(wheel, at: trusted ? sample : nil) ?? CGFloat(wheel) * Self.wheelStep
            }
            scroll(dx: 0, dy: dy, into: &frames)
        }
        if closed { frames.append(.leave) }
        return frames
    }

    private mutating func button(_ id: UInt8, down: Bool, flags: UInt8?, now: TimeInterval, into frames: inout [Frame]) {
        guard down == (buttons[id] == nil) else { return }
        // Only AppKit mouse events carry modifier snapshots. A HID report
        // leaves the latest keyboard modifiers in effect.
        if let flags { syncModifiers(flags, into: &frames) }
        approach = nil
        // A's pointer is stationary. Compare B's coordinates for clicks.
        var count: UInt8 = 1
        if down {
            if let click, click.id == id, click.motion == .tap, click.contains(x, y),
               Self.timely(now, since: click.time, within: doubleClickInterval, exclusive: flags == nil) {
                count = min(3, click.count + 1)
            }
            let press = Click(id: id, x: x, y: y, time: now, count: count)
            click = press
            buttons[id] = press
        } else if let held = buttons.removeValue(forKey: id) {
            // Only the most recent press can seed the next click sequence.
            if click?.id == id { click = held }
            count = flags == nil || click?.id == id ? held.count : 1
        }
        frames.append(.desktop(.button(id, down, count)))
    }

    private mutating func scroll(dx: CGFloat, dy: CGFloat, into frames: inout [Frame]) {
        scrollX += dx
        scrollY += dy
        func pixels(_ amount: inout CGFloat) -> Int16 {
            let n = Int16(min(32767, max(-32768, amount.rounded())))
            amount -= CGFloat(n)
            return n
        }
        let v = pixels(&scrollY), h = pixels(&scrollX)
        if v != 0 || h != 0 { frames.append(.desktop(.scroll(v, h))) }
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
            button(id, down: down, flags: flags, now: now, into: &frames)
        case .scrollWheel:
            syncModifiers(flags, into: &frames)
            let scale: CGFloat = e.hasPreciseScrollingDeltas ? 1 : Self.wheelStep
            scroll(dx: e.scrollingDeltaX * scale, dy: e.scrollingDeltaY * scale, into: &frames)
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
