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
        backgroundReentry()
        entryAndReturn()
        leftEntryAndReturn()
        motion()
        highRateMotion(.right)
        highRateMotion(.left)
        immediateReturn(.right)
        immediateReturn(.left)
        returnDisplacement(.right)
        returnDisplacement(.left)
        keyboard()
        pointerModifiers()
        m240Crossings(.left)
        m240Crossings(.right)
        m240NaturalEntries(.left)
        m240NaturalEntries(.right)
        m240RoundTrips()
        m240ButtonsAndWheel()
        dragAndClick()
        m240InputBounds()
        m240GestureTiming()
        m240Coalescing()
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
        let tick = DesktopEdge.tickInterval
        precondition(tick > 0 && tick <= 1.0 / 120)
        func hit(_ x: CGFloat, _ time: Double, _ buttons: Int = 0) -> Bool {
            edge.reached(CGPoint(x: x, y: 400), in: [screen], buttons: buttons, now: time) != nil
        }
        precondition(!hit(border, 1) && !hit(border, 2))
        precondition(!hit(100, 3) && !hit(border, 3 + tick, 1) && !hit(border, 5))
        // A large stale jump must still wait briefly for confirmation.
        precondition(!hit(100, 6) && !hit(border, 7) && !hit(border, 7 + tick) && hit(border, 7 + 2*tick))
        precondition(!hit(border, 8))
        // Restoring A's cursor must not re-arm the next trip by itself.
        let restored = screen.returnPoint(fraction: 0.5, side: side)
        edge = DesktopEdge(side: side, returnedAt: 9)
        precondition(!hit(restored.x, 9) && !hit(border, 9 + tick) && !hit(border, 11))
        // On returning from B we may switch applications and head straight
        // back out, without travelling 32 points into A.
        edge = DesktopEdge(side: side, returnedAt: 11.1)
        precondition(!hit(restored.x, 11.1) && !hit(restored.x, 11.3) && hit(border, 11.3 + tick))
        // A failed attempt cannot retry at rest. Move in a few points and out.
        precondition(!hit(border, 11.4) && !hit(border, 11.5))
        precondition(!hit(border + inward * 6, 11.6) && !hit(border, 11.7) && hit(border, 11.72))
        precondition(!hit(border + inward * 10, 11.8, 1) && !hit(border, 11.9) && !hit(border, 11.95))
        precondition(!hit(border + inward * 32, 12))
        precondition(!hit(border + inward, 12.2) && !hit(border + inward, 12.4))
        precondition(!hit(border, 12.4 + tick) && hit(border, 12.4 + 3*tick))
        // A fast approach can switch on the very first edge sample.
        precondition(!hit(border + inward * 55, 13) && !hit(border + inward * 11, 13 + tick))
        precondition(hit(border, 13 + 2*tick) && !hit(border, 13 + 3*tick))
        let opposite = size.width - 1 - border
        precondition(!hit(opposite, 14) && !hit(opposite, 15))

        // A sweep split across two polls still reaches the target immediately.
        precondition(!hit(border + 12 * inward, 16))
        precondition(!hit(border + 2 * inward, 16 + tick))
        precondition(hit(border, 16 + 2 * tick))
        // Waiting at the penultimate position or turning around requires dwell.
        precondition(!hit(border + 12 * inward, 17))
        precondition(!hit(border + 2 * inward, 18) && !hit(border, 18 + tick))
        precondition(hit(border, 18 + 3 * tick))
        edge = DesktopEdge(side: side, returnedAt: 19)
        precondition(!hit(restored.x, 19.001) && !hit(restored.x + 7 * inward, 19.04))
        precondition(hit(border, 19.04 + tick))
        edge = DesktopEdge(side: side, returnedAt: 20)
        precondition(!hit(restored.x, 20.001) && !hit(restored.x + inward, 20.04))
        precondition(!hit(border, 20.04 + tick) && !hit(border, 20.3))

        // The return warp alone must never arm a rebound, regardless of how
        // much of the motion crossed the seam. A fresh inward stroke can.
        for overflow: CGFloat in [0, 0.25, 1, 2, 8, 32, 600] {
            let landed = screen.returnPoint(fraction: 0.5, side: side, overflow: overflow)
            edge = DesktopEdge(side: side, returnedAt: 21)
            precondition(!hit(landed.x, 21.001) && !hit(border, 21.01) && !hit(border, 21.3))
            edge = DesktopEdge(side: side, returnedAt: 22)
            precondition(!hit(landed.x, 22.001) && !hit(landed.x + 8 * inward, 22.04))
            precondition(hit(border, 22.04 + tick))
        }
        // A one-point landing can retry after cooldown without first
        // traveling six more points into A. Waiting on the seam cannot.
        edge = DesktopEdge(side: side, returnedAt: 23)
        precondition(!hit(border + inward, 23.001) && !hit(border, 23.2) && hit(border, 23.22))
        edge = DesktopEdge(side: side, returnedAt: 24)
        precondition(!hit(border, 24.001) && !hit(border, 24.2) && !hit(border, 24.5))
    }

    static func backgroundReentry() {
        let frame = CGRect(origin: .zero, size: size)
        let screen = CaptureScreen(id: 1, frame: frame, bounds: frame)
        for side in [DesktopSide.left, .right] {
            let border: CGFloat = side == .left ? 0 : size.width - 1
            let restored = screen.returnPoint(fraction: 0.5, side: side)
            for i in 0..<1000 {
                // Switching apps can leave only one inner sample in the
                // rebound guard, followed by a delayed sample at the edge.
                let start = Double(i) * 10
                var edge = DesktopEdge(side: side, returnedAt: start)
                func sample(_ x: CGFloat, _ time: Double) -> Bool {
                    edge.reached(CGPoint(x: x, y: CGFloat(i % 800 + 50)),
                                 in: [screen], buttons: 0, now: start + time) != nil
                }
                let delay = 0.125 + Double(i % 200) / 100
                precondition(!sample(restored.x, 0.005))
                precondition(!sample(border, delay))
                precondition(sample(border, delay + 0.015))
                precondition(!sample(border, delay + 0.03) && !sample(border, delay + 0.2))
            }
        }
        print("PASS: 2000 delayed background re-entries on both sides, no repeat at rest")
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
        let tick = DesktopEdge.tickInterval
        precondition(test(100, 450, 1) == nil && test(1439, 450, 1 + tick) == nil && test(1439, 450, 3) == nil)
        precondition(test(3320, 450, 4) == nil && test(3359, 450, 4 + tick) == right)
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
        precondition(test(-300, 1800, 12) == nil && test(1439, 899, 12 + tick) == nil)
        precondition(test(1439, 903, 13.1) == nil && test(1439, 903, 13.2) == above)
        precondition(above.returnPoint(fraction: 1, side: .right) == CGPoint(x: 1426, y: -1))
        precondition(above.contains(CGPoint(x: -100, y: 1982)) && !above.contains(CGPoint(x: -100, y: 901)))
        // An external display to the left has negative global coordinates.
        let left = CaptureScreen(id: 4, frame: CGRect(x: -1920, y: 100, width: 1920, height: 1081),
                                bounds: CGRect(x: -1920, y: -280, width: 1920, height: 1081))
        screens = [left, main]
        edge = DesktopEdge(side: .left)
        precondition(test(100, 450, 14) == nil && test(0, 450, 14 + tick) == nil && test(0, 450, 16) == nil)
        precondition(test(-1880, 450, 17) == nil && test(-1920, 450, 17 + tick) == left)
        precondition(left.returnPoint(fraction: 0.5, side: .left) == CGPoint(x: -1906, y: 260))
        precondition(test(400, 42, 19) == nil && test(0, 42, 20) == nil && test(0, 42, 20.1) == main)
        print("PASS: local seams, exposed edges, stacked screens, global return coordinates, drag and re-arming")
    }

    static func entryAndReturn() {
        var s = DesktopStream(size: size, verticalFraction: 0.5, now: 10)
        precondition(s.begin([]) == [.desktop(.move(20, 450))])
        // Even after a wait, a huge stale first event cannot bounce back
        // to A or move the pointer vertically by half a screen.
        precondition(s.move(dx: 0, dy: 0, now: 10.02).isEmpty)
        precondition(s.move(dx: -719, dy: 360, now: 12).isEmpty && !s.closed)
        precondition(s.move(dx: 12, dy: 2, now: 12.1) == [.desktop(.move(32, 452))])
        precondition(s.move(dx: -60, dy: 0, now: 12.2) == [.leave])
        precondition(s.returnOverflow == 28 && s.edgeFrame == .desktop(.move(0, 452)))
        s = DesktopStream(size: size, verticalFraction: 0.5, now: 20)
        _ = s.begin([])
        precondition(s.move(dx: -5, dy: 0, now: 20.01) == [.desktop(.move(15, 450))])
        precondition(s.move(dx: -800, dy: 0, now: 20.03) == [.desktop(.move(0, 450))])
        precondition(!s.closed && s.returnOverflow == nil)
        precondition(s.move(dx: -11, dy: 0, now: 20.3) == [.leave])
        precondition(s.returnOverflow == 11 && s.edgeFrame == nil)
        print("PASS: delayed first motion, initial jitter and full return after entry protection")
    }

    static func leftEntryAndReturn() {
        var s = DesktopStream(size: size, verticalFraction: 0.5, now: 10, side: .left)
        precondition(s.begin([]) == [.desktop(.move(1419, 450))])
        precondition(s.move(dx: 719, dy: 360, now: 12).isEmpty && !s.closed)
        precondition(s.move(dx: -12, dy: 2, now: 12.1) == [.desktop(.move(1407, 452))])
        // The far side of B must only clamp the cursor. Only the side facing A exits.
        precondition(s.move(dx: -1800, dy: 0, now: 12.2) == [.desktop(.move(0, 452))])
        precondition(s.move(dx: 1500, dy: 0, now: 12.3) == [.leave])
        precondition(s.returnOverflow == 61 && s.edgeFrame == .desktop(.move(1439, 452)))
        s = DesktopStream(size: size, verticalFraction: 0.5, now: 20, side: .left)
        _ = s.begin([])
        precondition(s.move(dx: 5, dy: 0, now: 20.01) == [.desktop(.move(1424, 450))])
        precondition(s.move(dx: 800, dy: 0, now: 20.03) == [.desktop(.move(1439, 450))])
        precondition(!s.closed && s.returnOverflow == nil)
        _ = s.handle(mouse(.leftMouseDown), now: 20.6)
        precondition(s.move(dx: 100, dy: 0, now: 20.7).isEmpty && !s.closed)
        _ = s.handle(mouse(.leftMouseUp), now: 20.8)
        precondition(s.move(dx: 11, dy: 0, now: 20.9) == [.leave])
        precondition(s.returnOverflow == 11 && s.edgeFrame == nil)
        print("PASS: B on the left, unmodified deltas, right return, drag and entry protection")
    }

    static func mouse(_ type: NSEvent.EventType, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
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
        precondition(s.move(dx: -1, dy: 0, now: 2) == [.leave])
        precondition(s.returnOverflow == 1 && s.edgeFrame == nil)
        precondition(s.closed && s.flush(now: 3).isEmpty)
    }

    static func highRateMotion(_ side: DesktopSide) {
        let direction: CGFloat = side == .right ? 1 : -1
        var quick = DesktopStream(size: size, verticalFraction: 0, now: 0, side: side)
        _ = quick.begin([])
        precondition(quick.move(dx: direction, dy: 0, now: 0.001).count == 1)
        _ = quick.move(dx: -50 * direction, dy: 0, now: 0.040)
        precondition(!quick.closed)
        precondition(quick.move(dx: -12 * direction, dy: 0, now: 0.065) == [.leave])

        // Interleave one second of motion with virtual timer ticks. No wall
        // clock or hardware dependency, including the last sample after a stop.
        for rate in [120, 240, 1000] {
            var s = DesktopStream(size: size, verticalFraction: 0.5, now: 0, side: side)
            _ = s.begin([])
            var sent = 0, lastIndex = 0, tick = 1
            func check(_ frames: [Frame], at index: Int) {
                guard !frames.isEmpty else { return }
                let x = side == .right ? 20 + index : 1419 - index
                precondition(index > lastIndex && frames == [.desktop(.move(UInt16(x), 450))])
                lastIndex = index
                sent += 1
            }
            for i in 1...rate {
                let now = Double(i) / Double(rate)
                while Double(tick) * DesktopEdge.tickInterval <= now {
                    check(s.flush(now: Double(tick) * DesktopEdge.tickInterval), at: i - 1)
                    tick += 1
                }
                check(s.move(dx: direction, dy: 0, now: now), at: i)
                // A timer flush just before an input can date the last sent
                // coordinate one sample earlier than the start of its 4 ms hold.
                precondition(Double(i - lastIndex) / Double(rate) <= 0.005)
            }
            check(s.flush(now: Double(tick) * DesktopEdge.tickInterval), at: rate)
            precondition(lastIndex == rate && !s.closed)
            precondition(rate == 1000 ? (200...370).contains(sent) : sent == rate)
            print("PASS: \(side), \(rate) Hz motion, \(sent) ordered updates, final coordinate retained")
        }
    }

    static func returnDisplacement(_ side: DesktopSide) {
        let towardA: CGFloat = side == .right ? -1 : 1
        let edgeB: UInt16 = side == .right ? 0 : 1439
        // B has 900 points of vertical travel, A has 1080 and a global offset.
        let screen = CaptureScreen(id: 4, frame: CGRect(x: -1920, y: 100, width: 1920, height: 1081),
                                   bounds: CGRect(x: -1920, y: -280, width: 1920, height: 1081))
        let edgeA: CGFloat = side == .right ? -1 : -1920
        func start() -> DesktopStream {
            var s = DesktopStream(size: size, verticalFraction: 0.5, now: 0, side: side)
            _ = s.begin([])
            return s
        }

        var s = start()
        _ = s.move(dx: 0, dy: 1, now: 0.1)
        precondition(s.move(dx: towardA * 31, dy: 0, now: 0.2) == [.leave])
        precondition(s.returnOverflow == 11 && s.edgeFrame == .desktop(.move(edgeB, 451)))

        // With two points left on B, the very next ten-point stroke must
        // land eight points inside A, even without a continuous approach.
        enum Approach: CaseIterable { case pause, click, reverse, continuous }
        for approach in Approach.allCases {
            s = start()
            _ = s.move(dx: towardA * (approach == .reverse ? 19 : 18), dy: 0, now: 0.100)
            switch approach {
            case .click:
                _ = s.handle(mouse(.leftMouseDown), now: 0.105)
                _ = s.handle(mouse(.leftMouseUp), now: 0.110)
            case .reverse:
                _ = s.move(dx: -towardA, dy: 0, now: 0.110)
            case .continuous, .pause: break
            }
            precondition(!s.closed && s.edgeFrame == nil)
            let now = approach == .pause ? 1.2 : 0.120
            precondition(s.move(dx: towardA * 10, dy: 0, now: now) == [.leave])
            precondition(s.closed && s.returnOverflow == 8 && s.edgeFrame == .desktop(.move(edgeB, 450)))
            precondition(s.returnPoint(on: screen) == CGPoint(x: edgeA + towardA * 8, y: 260))
            precondition(s.move(dx: towardA, dy: 0, now: now + 0.01).isEmpty && s.flush(now: now + 0.02).isEmpty)
        }

        // Preserve subpoint position on B and all remaining motion on A.
        // Only the opposite edge of the actual screen can clip the landing.
        for extra: CGFloat in [0.125, 0.5, 0.75, 1, 17, 31, 600, 1500, 2400] {
            s = start()
            _ = s.move(dx: towardA * 18.5, dy: 0, now: 0.100)
            precondition(s.move(dx: towardA * (1.5 + extra), dy: 0, now: 0.500) == [.leave])
            precondition(s.returnOverflow == extra)
            precondition(s.returnPoint(on: screen).x == edgeA + towardA * min(extra, 1919))
        }

        // B consumes 2/10 of the stroke, so the crossing is 10 points
        // above/below its midpoint. Scale that to 12 on A, then add 40.
        for sign: CGFloat in [-1, 1] {
            s = start()
            _ = s.move(dx: towardA * 18, dy: 0, now: 0.100)
            precondition(s.move(dx: towardA * 10, dy: sign * 50, now: 0.101) == [.leave])
            let crossing = 450 + sign * 10
            precondition(s.verticalFraction == crossing / 900)
            precondition(s.edgeFrame == .desktop(.move(edgeB, UInt16(crossing))))
            let point = s.returnPoint(on: screen)
            precondition(point.x == edgeA + towardA * 8 && abs(point.y - (260 + sign * 52)) < 1e-6)
        }
        print("PASS: \(side), B-to-A displacement after pauses, clicks and reversals, fractional and diagonal travel")
    }

    static func immediateReturn(_ side: DesktopSide) {
        let towardA: CGFloat = side == .right ? -1 : 1
        func fresh() -> DesktopStream {
            var s = DesktopStream(size: size, verticalFraction: 0.5, now: 0, side: side)
            _ = s.begin([])
            return s
        }

        let frame = CGRect(origin: .zero, size: size)
        let screen = CaptureScreen(id: 1, frame: frame, bounds: frame)
        let border: CGFloat = side == .left ? 0 : frame.maxX - 1
        let edgeB: UInt16 = side == .right ? 0 : 1439
        // At 120 Hz the entire approach takes longer than 50 ms. Only the
        // time between adjacent samples matters, including the final point.
        for extra in 0...11 {
            var s = fresh()
            for i in 1...19 {
                _ = s.move(dx: towardA, dy: 1, now: Double(i) / 120)
                precondition(!s.closed)
            }
            precondition(s.move(dx: towardA * CGFloat(1 + extra), dy: 7, now: 20.0 / 120) == [.leave])
            let crossingY = 469 + 7 / CGFloat(1 + extra)
            precondition(s.closed && abs(s.verticalFraction * 900 - crossingY) < 1e-6)
            let point = s.returnPoint(on: screen)
            precondition(point.x == border + towardA * CGFloat(extra) && abs(point.y - 476) < 1e-6)
            precondition(s.move(dx: towardA, dy: 3, now: 0.2).isEmpty && s.flush(now: 0.3).isEmpty)
        }

        // A pending move must neither defer the return nor leak out after it.
        var s = fresh()
        _ = s.move(dx: towardA * 8, dy: -2, now: 0.100)
        precondition(s.move(dx: towardA * 7, dy: -3, now: 0.101).isEmpty && s.movePending)
        precondition(s.move(dx: towardA * 5, dy: -4, now: 0.102) == [.leave])
        precondition(s.closed && !s.movePending && s.flush(now: 0.2).isEmpty && s.verticalFraction == 441.0 / 900)
        precondition(s.edgeFrame == .desktop(.move(edgeB, 441)))

        s = fresh()
        _ = s.move(dx: towardA * 17, dy: 1, now: 0.100)
        _ = s.move(dx: 0, dy: 3, now: 0.104)
        precondition(s.move(dx: towardA * 3, dy: 2, now: 0.108) == [.leave])
        precondition(s.returnOverflow == 0 && s.verticalFraction == 456.0 / 900)
        precondition(s.returnPoint(on: screen).x == border)

        // A single sweep is enough from 24 points inside B. During the first
        // 60 ms require eight points of actual travel into B before reversing.
        for (depth, time, shouldLeave) in [(23, 0.100, false), (24, 0.100, true),
                                           (27, 0.025, false), (28, 0.025, true)] {
            s = fresh()
            _ = s.move(dx: -towardA * CGFloat(depth - 20), dy: 0, now: 0.010)
            let frames = s.move(dx: towardA * CGFloat(depth), dy: 0, now: time)
            precondition(s.closed == shouldLeave && (frames == [.leave]) == shouldLeave)
        }

        // Start a new approach after a pause. Six points and 50 ms are
        // inclusive limits, and a nudge starting closer must not cause exit.
        for (distance, gap, shouldLeave) in [(6, 0.050, true), (5, 0.050, false), (6, 0.051, false)] {
            s = fresh()
            _ = s.move(dx: towardA * CGFloat(20 - distance), dy: 0, now: 0.010)
            _ = s.move(dx: towardA, dy: 0, now: 0.075)
            let frames = s.move(dx: towardA * CGFloat(distance - 1), dy: 0, now: 0.075 + gap)
            precondition(s.closed == shouldLeave && (frames == [.leave]) == shouldLeave)
        }

        s = fresh()
        _ = s.move(dx: towardA * 10, dy: 0, now: 0.100)
        _ = s.move(dx: -towardA, dy: 0, now: 0.110)
        _ = s.move(dx: towardA * 11, dy: 0, now: 0.120)
        precondition(!s.closed, "A reversal must cancel the previous approach")

        for dragging in [false, true] {
            s = fresh()
            _ = s.move(dx: towardA * 10, dy: 0, now: 0.100)
            _ = s.handle(mouse(.leftMouseDown), now: 0.105)
            if !dragging { _ = s.handle(mouse(.leftMouseUp), now: 0.110) }
            _ = s.move(dx: towardA * (dragging ? 40 : 10), dy: 0, now: 0.120)
            precondition(!s.closed, "A click or drag must cancel the previous approach")
        }
        print("PASS: \(side), immediate B-to-A return, same-event height and interrupted approaches")
    }

    static func m240Crossings(_ side: DesktopSide) {
        let towardA = side == .left ? 1 : -1
        let edgeB: UInt16 = side == .left ? 1439 : 0
        let screen = CaptureScreen(id: 2, frame: CGRect(x: -1920, y: 100, width: 1920, height: 1081),
                                   bounds: CGRect(x: -1920, y: -280, width: 1920, height: 1081))
        let edgeA: CGFloat = side == .left ? -1920 : -1
        func start() -> DesktopStream {
            var s = DesktopStream(size: size, verticalFraction: 0.5, now: 0, side: side)
            _ = s.begin([])
            return s
        }

        // No stale AppKit sample can appear in a fresh exclusive report.
        // Even a first, immediate return must preserve the full overshoot.
        for depth in [0, 1, 7, 8, 40] {
            var s = start()
            _ = s.handleM240(dx: -towardA * depth, dy: 0, buttons: 0, wheel: 0, now: 0.001)
            precondition(s.handleM240(dx: towardA * (20 + depth + 17), dy: 0, buttons: 0, wheel: 0,
                                      now: 0.002) == [.leave])
            precondition(s.closed && s.returnOverflow == 17 && s.edgeFrame == .desktop(.move(edgeB, 450)))
            precondition(s.returnPoint(on: screen) == CGPoint(x: edgeA + CGFloat(towardA * 17), y: 260))
            precondition(s.handleM240(dx: 3, dy: 4, buttons: 1, wheel: 1, now: 1).isEmpty)
            precondition(s.flush(now: 2).isEmpty && !s.movePending)
        }
        // X and Y must be split at the same instant, even during coalescing.
        for dy in [-50, 50] {
            var s = start()
            _ = s.handleM240(dx: towardA * 11, dy: 0, buttons: 0, wheel: 0, now: 0.001)
            _ = s.handleM240(dx: towardA * 7, dy: 0, buttons: 0, wheel: 0, now: 0.002)
            precondition(s.movePending)
            precondition(s.handleM240(dx: towardA * 10, dy: dy, buttons: 0, wheel: 0, now: 0.003) == [.leave])
            precondition(s.returnOverflow == 8 && s.edgeFrame == .desktop(.move(edgeB, UInt16(450 + dy / 5))))
            let landing = s.returnPoint(on: screen)
            precondition(landing.x == edgeA + CGFloat(towardA * 8))
            precondition(abs(landing.y - CGFloat(dy > 0 ? 312 : 208)) < 1e-6)
        }
        var s = start()
        precondition(s.handleM240(dx: towardA * 30, dy: 3, buttons: 0, wheel: 1, now: 0.01) == [
            .desktop(.move(edgeB, 452)), .desktop(.scroll(12, 0)), .leave])
        precondition(s.edgeFrame == nil && s.returnOverflow == 10)

        // Press, drag and release all remain on B, including motion in
        // those reports. Only subsequent button-free motion can return.
        s = start()
        precondition(s.handleM240(dx: towardA * 60, dy: 1, buttons: 1, wheel: 0, now: 0.01) == [
            .desktop(.move(edgeB, 451)), .desktop(.button(0, true, 1))])
        precondition(s.handleM240(dx: towardA, dy: 1, buttons: 1, wheel: 0, now: 0.011).isEmpty)
        precondition(s.handleM240(dx: towardA, dy: 2, buttons: 0, wheel: 0, now: 0.012) == [
            .desktop(.move(edgeB, 454)), .desktop(.button(0, false, 1))])
        precondition(!s.closed && !s.movePending && s.returnOverflow == nil)
        precondition(s.handleM240(dx: towardA * 8, dy: 0, buttons: 0, wheel: 0, now: 0.013) == [.leave])
        precondition(s.edgeFrame == nil && s.returnOverflow == 8)
        print("PASS: M240 \(side) shallow and diagonal returns, seam wheel and drag release")
    }

    static func m240NaturalEntries(_ side: DesktopSide) {
        let towardA = side == .left ? 1 : -1
        let screen = CaptureScreen(id: 2, frame: CGRect(x: -1920, y: 100, width: 1920, height: 1081),
                                   bounds: CGRect(x: -1920, y: -280, width: 1920, height: 1081))
        let edgeA: CGFloat = side == .left ? -1920 : -1
        let edgeB: CGFloat = side == .left ? 1439 : 0
        func point(_ inside: CGFloat, _ y: Int) -> Frame {
            .desktop(.move(UInt16((edgeB - CGFloat(towardA) * inside).rounded()), UInt16(y)))
        }
        let tick = DesktopEdge.tickInterval
        for returned in [nil, 1.0] as [TimeInterval?] {
            var edge = DesktopEdge(side: side, returnedAt: returned, verifiedReentry: true)
            func hit(_ distance: CGFloat, _ t: Int, buttons: Int = 0) -> CaptureScreen? {
                let p = CGPoint(x: edgeA + CGFloat(towardA) * distance, y: 640)
                return edge.reached(p, in: [screen], buttons: buttons, now: 1 + Double(t) * tick)
            }
            // The worker will independently require a fresh outward HID report.
            precondition(hit(0, 0) == nil && hit(0, 1) == nil && hit(0, 2) == nil)
            precondition(hit(2, 3) == nil && hit(0, 4) == screen && hit(0, 5) == nil)
            precondition(hit(1, 6) == nil && hit(0, 7) == screen && hit(0, 8) == nil)
            precondition(hit(2, 9) == nil && hit(0, 10, buttons: 1) == nil && hit(0, 11) == nil)
        }
        for step: CGFloat in [2, 3, 10, 802, 2047] {
            // The crossing sample was already split on A. Only its remainder
            // belongs in B's first frame. An empty next report cannot replay it.
            let overflow = step - 2
            var s = DesktopStream(size: size, verticalFraction: 0.5, now: 0, side: side,
                                  entry: .edge(overflow: overflow, remainingY: 0, gain: 1))
            let depth = min(1439, overflow)
            precondition(s.begin([]) == [point(depth, 450)])
            precondition(s.handleM240(dx: 0, dy: 0, buttons: 0, wheel: 0, now: 0.001).isEmpty)
            precondition(s.flush(now: 0.002).isEmpty && !s.movePending)
            precondition(s.handleM240(dx: towardA * (Int(depth) + 1), dy: 0, buttons: 0, wheel: 0,
                                      now: 0.003) == [.leave])
            precondition(s.returnOverflow == 1 && s.returnPoint(on: screen).x == edgeA + CGFloat(towardA))
        }
        for dy in [-50, 50] {
            // A uses 2/10 of both axes before reaching the midpoint of its
            // 1081-point display. B gets 8 X and ±40 Y after height mapping.
            var s = DesktopStream(size: size, verticalFraction: 0.5, now: 0, side: side,
                                  entry: .edge(overflow: 8, remainingY: CGFloat(4 * dy / 5), gain: 1))
            precondition(s.begin([]) == [point(8, 450 + 4 * dy / 5)])
            precondition(s.handleM240(dx: towardA * 6, dy: -4 * dy / 5, buttons: 0, wheel: 0,
                                      now: 0.001) == [point(2, 450)])
            precondition(s.handleM240(dx: towardA * 10, dy: dy, buttons: 0, wheel: 0,
                                      now: 0.002) == [.leave])
            precondition(s.edgeFrame == point(0, 450 + dy / 5))
            let landing = s.returnPoint(on: screen)
            precondition(s.returnOverflow == 8 && landing.x == edgeA + CGFloat(towardA * 8))
            precondition(abs(landing.y - CGFloat(dy > 0 ? 312 : 208)) < 1e-6)
        }
        var clamped = DesktopStream(size: size, verticalFraction: 0.99, now: 0, side: side,
                                    entry: .edge(overflow: 0, remainingY: 30, gain: 2))
        precondition(clamped.begin([]) == [point(0, 900)])
        precondition(clamped.handleM240(dx: -towardA, dy: -1, buttons: 0, wheel: 0, now: 0.001)
                     == [point(2, 898)])
        // Exact touches from shallow positions wait for a real overrun.
        // Floating-point cancellation must not make this left/right dependent.
        for gain: CGFloat in [0.6, 0.9, 1.1, 1.7] {
            var s = DesktopStream(size: size, verticalFraction: 0.5, now: 0, side: side,
                                  entry: .edge(overflow: gain * 2, remainingY: 0, gain: gain))
            _ = s.begin([])
            precondition(s.handleM240(dx: towardA * 2, dy: 0, buttons: 0, wheel: 0, now: 0.001) == [point(0, 450)])
            precondition(!s.closed && s.returnOverflow == nil)
            precondition(s.handleM240(dx: towardA, dy: 0, buttons: 0, wheel: 0, now: 0.002) == [.leave])
            precondition(s.returnOverflow == gain)
            s = DesktopStream(size: size, verticalFraction: 0.5, now: 0, side: side,
                              entry: .edge(overflow: gain * 50, remainingY: 0, gain: gain))
            _ = s.begin([])
            precondition(s.handleM240(dx: towardA * 50, dy: 4, buttons: 0, wheel: 0, now: 0.001) == [.leave])
            precondition(s.returnOverflow == 0 && s.returnPoint(on: screen).x == edgeA)
        }
        print("PASS: M240 \(side) edge entries, rapid reentry, 0/1/large overflow and 2+8 in both directions")
    }

    static func m240RoundTrips() {
        // Reproducible trajectories. The worker hands us the already scaled
        // remainder. Subsequent reports and return motion are still raw.
        var seed: UInt64 = 11123
        func next(_ upper: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int(seed >> 32) % upper
        }
        var clippedAtTop = 0
        for i in 0..<4096 {
            let side: DesktopSide = i.isMultiple(of: 2) ? .left : .right
            let towardA = side == .left ? 1 : -1
            let aScale = 1 + next(2), bScale = 1 + next(2)
            let aSize = CGSize(width: 3840 / aScale, height: 2160 / aScale)
            let bSize = CGSize(width: 3024 / bScale, height: 1964 / bScale)
            let originX = side == .left ? -aSize.width : 1440
            let screen = CaptureScreen(id: 3, frame: CGRect(origin: CGPoint(x: originX, y: 100), size: aSize),
                                       bounds: CGRect(origin: CGPoint(x: originX, y: 800 - aSize.height), size: aSize))
            let gain = CGFloat(1 + next(12)) / 4
            var depth = next(65), vertical = next(81) - 40
            let fraction = CGFloat(1 + next(3)) / 4
            var s = DesktopStream(size: bSize, verticalFraction: fraction, now: 0, side: side,
                                  entry: .edge(overflow: CGFloat(depth) * gain, remainingY: CGFloat(vertical) * gain, gain: gain))
            func expected() -> Frame {
                let x = side == .left ? bSize.width - 1 - CGFloat(depth) * gain : CGFloat(depth) * gain
                let y = fraction * (bSize.height - 1) + CGFloat(vertical) * gain
                return .desktop(.move(UInt16(x.rounded()), UInt16(y.rounded())))
            }
            var sent = s.begin([])
            precondition(sent == [expected()])
            for j in 1...8 {
                let dx = next(24), dy = next(9) - 4
                depth += dx
                vertical += dy
                sent += s.handleM240(dx: -towardA * dx, dy: dy, buttons: 0, wheel: 0, now: Double(j) * 0.001)
            }
            sent += s.flush(now: 0.009)
            precondition(sent.last == expected(), "coalesced displacement mismatch in trace \(i)")
            precondition(!zip(sent, sent.dropFirst()).contains { $0 == $1 })
            let extra = 1 + next(200), dy = next(81) - 40
            let dx = depth + extra
            precondition(s.handleM240(dx: towardA * dx, dy: dy, buttons: 0, wheel: 0, now: 0.010) == [.leave])
            let bY = fraction * (bSize.height - 1) + CGFloat(vertical) * gain
            let atSeam = bY + CGFloat(dy * depth) * gain / CGFloat(dx)
            let yOnA = atSeam * (aSize.height - 1) / (bSize.height - 1)
                + CGFloat(dy * extra) * gain / CGFloat(dx)
            let expectedY = screen.bounds.minY + min(aSize.height - 1, max(0, yOnA))
            let edgeA = side == .left ? screen.bounds.minX : screen.bounds.maxX - 1
            let end = s.returnPoint(on: screen)
            if yOnA < 0 {
                precondition(end.y == screen.bounds.minY)
                clippedAtTop += 1
            }
            precondition(end.x == edgeA + CGFloat(towardA * extra) * gain)
            precondition(abs(end.y - expectedY) < 1e-6 && s.closed && !s.movePending)
        }
        precondition(clippedAtTop > 0)
        print("PASS: 4096 seeded M240 bidirectional trips with sub-point gain, mixed scales and coalesced reports")
    }

    static func m240ButtonsAndWheel() {
        var s = DesktopStream(size: size, verticalFraction: 0.5, now: 0, doubleClickInterval: 0.2)
        precondition(s.begin(.command) == [.desktop(.move(20, 450)), .desktop(.modifiers(8))])
        func send(_ mask: UInt8, _ time: Double, dx: Int = 0, wheel: Int = 0) -> [Frame] {
            s.handleM240(dx: dx, dy: 0, buttons: mask, wheel: wheel, now: time)
        }

        // HID reports have no keyboard snapshots. A pending move belongs
        // to the old modifier state, and a click follows its own movement.
        precondition(send(0, 1, dx: 1) == [.desktop(.move(21, 450))])
        precondition(send(0, 1.001, dx: 3).isEmpty)
        let flags = NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: [.control, .shift],
            timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
            isARepeat: false, keyCode: 59)!
        precondition(s.handle(flags, now: 1.002) == [.desktop(.move(24, 450)), .desktop(.modifiers(3))])
        precondition(send(1, 1.003, dx: 5, wheel: 1) == [
            .desktop(.move(29, 450)), .desktop(.button(0, true, 1)), .desktop(.scroll(12, 0))])
        precondition(send(1, 1.004).isEmpty)
        precondition(send(0, 1.005) == [.desktop(.button(0, false, 1))])
        precondition(send(1, 1.01, dx: 4) == [.desktop(.move(33, 450)), .desktop(.button(0, true, 2))])
        precondition(send(3, 1.02) == [.desktop(.button(1, true, 1))])
        precondition(send(4, 1.03, wheel: -2) == [
            .desktop(.button(0, false, 2)), .desktop(.button(1, false, 1)),
            .desktop(.button(2, true, 1)), .desktop(.scroll(-24, 0))])
        precondition(send(0, 1.04) == [.desktop(.button(2, false, 1))])
        precondition(send(0, 1.05).isEmpty)
        for (time, dx, count): (Double, Int, UInt8) in [(1.06, 5, 1), (1.3, 0, 1), (1.4, 0, 2),
                                                       (1.5, 0, 3), (1.6, 0, 3)] {
            precondition(send(4, time, dx: dx).last == .desktop(.button(2, true, count)))
            precondition(send(0, time) == [.desktop(.button(2, false, count))])
        }
        precondition(send(0, 2, dx: 1) == [.desktop(.move(39, 450))])
        precondition(send(0, 2.001, dx: 1).isEmpty)
        precondition(send(0, 2.002, wheel: -1) == [.desktop(.move(40, 450)), .desktop(.scroll(-12, 0))])
        precondition(s.handle(flags, now: 2.003).isEmpty)
        print("PASS: M240 modifiers, click counts, simultaneous button changes and wheel ordering")
    }

    static func dragAndClick() {
        // T114-03. The first five reports can arrive in a single drain.
        // Both the outward movement and the return must precede mouse-up.
        for side in [DesktopSide.left, .right] {
            let sign = side == .left ? -1 : 1
            func point(_ depth: Int) -> Frame {
                .desktop(.move(UInt16(side == .left ? 1439 - depth : depth), 450))
            }
            for adaptive in [false, true] {
                for delayed in [false, true] {
                    for id: UInt8 in 0...2 {
                        let mask: UInt8 = 1 << id
                        var s = DesktopStream(size: size, verticalFraction: 0.5, now: 32, side: side,
                                              entry: .edge(overflow: 40, remainingY: 0, gain: 1))
                        if adaptive { s.followSpeed(M240SpeedProfile()) }
                        _ = s.begin([])
                        func send(_ ms: Int, _ dx: Int, _ buttons: UInt8) -> [Frame] {
                            let t = 32 + Double(ms) / 1000
                            return s.handleM240(dx: dx * sign, dy: 0, buttons: buttons, wheel: 0,
                                                now: delayed ? max(t, 32.072) : t, sampledAt: t)
                        }
                        precondition(send(8, 1, 0) == [point(41)])
                        precondition(send(16, 0, mask) == [.desktop(.button(id, true, 1))])
                        let outward = send(24, 12, mask)
                        let back = send(32, -12, mask)
                        let release = send(40, 0, 0)
                        precondition(outward.isEmpty == delayed)
                        precondition(outward + back + release == [
                            point(53), point(adaptive ? 39 : 41), .desktop(.button(id, false, 1))])
                        precondition(!s.movePending && !s.closed)
                        precondition(send(160, 0, mask) == [.desktop(.button(id, true, 1))])
                        precondition(send(176, 0, 0) == [.desktop(.button(id, false, 1))])
                    }
                }
            }
        }

        // Coalesce a straight drag as usual. Its reversal can share the release report.
        var s = DesktopStream(size: size, verticalFraction: 0.5, now: 0)
        _ = s.begin([])
        func batch(_ dx: Int, _ mask: UInt8) -> [Frame] {
            s.handleM240(dx: dx, dy: 0, buttons: mask, wheel: 0, now: 1)
        }
        precondition(batch(1, 1) == [.desktop(.move(21, 450)), .desktop(.button(0, true, 1))])
        precondition(batch(9, 1).isEmpty && batch(1, 1).isEmpty)
        precondition(batch(-10, 0) == [
            .desktop(.move(31, 450)), .desktop(.move(21, 450)), .desktop(.button(0, false, 1))])
        precondition(batch(0, 1) == [.desktop(.button(0, true, 1))])
        // A right click must not erase the left drag's origin or its path.
        precondition(batch(0, 3) == [.desktop(.button(1, true, 1))])
        precondition(batch(0, 1) == [.desktop(.button(1, false, 1))])
        precondition(batch(12, 1).isEmpty)
        precondition(batch(-12, 0) == [
            .desktop(.move(33, 450)), .desktop(.move(21, 450)), .desktop(.button(0, false, 1))])

        // AppKit uses the same four-point box before rounding. Keep the
        // existing down/up count even when a second press becomes a drag.
        for dy: CGFloat in [4, 4.25] {
            var stream = DesktopStream(size: size, verticalFraction: 0.5, now: 0)
            _ = stream.begin([])
            _ = stream.handle(mouse(.leftMouseDown), now: 1)
            _ = stream.handle(mouse(.leftMouseUp), now: 1.01)
            precondition(stream.handle(mouse(.leftMouseDown), now: 1.02) == [.desktop(.button(0, true, 2))])
            _ = stream.move(dx: 4, dy: dy, now: 1.03)
            _ = stream.move(dx: -4, dy: -dy, now: 1.04)
            precondition(stream.handle(mouse(.leftMouseUp), now: 1.05) == [.desktop(.button(0, false, 2))])
            // Free movement between clicks cannot retroactively turn a tap into a drag.
            _ = stream.move(dx: 20, dy: 0, now: 1.06)
            _ = stream.move(dx: -20, dy: 0, now: 1.07)
            let count: UInt8 = dy > 4 ? 1 : 3
            precondition(stream.handle(mouse(.leftMouseDown), now: 1.08) == [.desktop(.button(0, true, count))])
        }
        print("PASS: drag reversals preserve motion and break click sequences beyond the four-point box")
    }

    static func m240InputBounds() {
        var s = DesktopStream(size: size, verticalFraction: 0.5, now: 5)
        _ = s.begin([])
        _ = s.handleM240(dx: 2, dy: 0, buttons: 7, wheel: 0, now: 6)
        _ = s.handleM240(dx: 2, dy: 0, buttons: 7, wheel: 0, now: 6.001)
        // Invalid snapshots cannot release a drag or change its pending position.
        for (dx, dy, mask, wheel, now): (Int, Int, UInt8, Int, Double) in [
            (.min, .max, 0, 1, 7), (2048, 0, 0, 0, 7), (0, -2049, 0, 0, 7),
            (1, 1, 8, 1, 7), (1, 1, 0, -129, 7), (1, 1, 0, 129, 7),
            (1, 1, 0, 1, .nan), (1, 1, 0, 1, .infinity), (1, 1, 0, 1, 5.999)
        ] {
            precondition(s.handleM240(dx: dx, dy: dy, buttons: mask, wheel: wheel, now: now).isEmpty)
            precondition(!s.closed && s.movePending)
        }
        precondition(s.handleM240(dx: 0, dy: 0, buttons: 0, wheel: 0, now: 6.002) == [
            .desktop(.move(24, 450)), .desktop(.button(0, false, 1)),
            .desktop(.button(1, false, 1)), .desktop(.button(2, false, 1))])
        precondition(s.handleM240(dx: 2047, dy: -2048, buttons: 0, wheel: 128, now: 7) == [
            .desktop(.move(1439, 0)), .desktop(.scroll(1536, 0))])
        precondition(s.handleM240(dx: -2048, dy: 2047, buttons: 1, wheel: -128, now: 8) == [
            .desktop(.move(0, 900)), .desktop(.button(0, true, 1)), .desktop(.scroll(-1536, 0))])
        print("PASS: M240 signed limits, invalid reports, stale timestamps and preserved pending drag")
    }

    static func m240GestureTiming() {
        for adaptive in [false, true] {
            for side in [DesktopSide.left, .right] {
                let towardA = side == .left ? 1 : -1
                func point(_ depth: Int) -> Frame {
                    .desktop(.move(UInt16(side == .left ? 1439 - depth : depth), 450))
                }
                func stream(_ start: TimeInterval = 1, interval: TimeInterval = 0.5) -> DesktopStream {
                    var s = DesktopStream(size: size, verticalFraction: 0.5, now: start, side: side,
                                          doubleClickInterval: interval, entry: .edge(overflow: 8, remainingY: 0, gain: 1))
                    if adaptive { s.followSpeed(M240SpeedProfile()) }
                    precondition(s.begin([]) == [point(8)])
                    return s
                }

                // The first callback can precede construction of the stream.
                // A real 80 ms pause compressed to 1 ms is still a pause.
                var paused = stream(1.070)
                precondition(paused.handleM240(dx: towardA * 6, dy: 0, buttons: 0, wheel: 0,
                                               now: 1.100, sampledAt: 1.010) == [point(2)])
                precondition(paused.handleM240(dx: towardA * 2, dy: 0, buttons: 0, wheel: 0,
                                               now: 1.101, sampledAt: 1.090).isEmpty)
                precondition(!paused.closed && paused.movePending)
                precondition(abs(paused.pendingDelay(now: 1.101)! - (adaptive ? 0.003 : 0.004)) < 1e-9)
                precondition(paused.flush(now: 1.105) == [point(0)])
                precondition(paused.handleM240(dx: towardA, dy: 0, buttons: 0, wheel: 0,
                                               now: 1.106, sampledAt: 1.106) == [.leave])

                // Delay only the second callback. A 20 ms approach still
                // reaches A even when the handler runs 91 ms later.
                var continuous = stream()
                precondition(continuous.handleM240(dx: towardA * 6, dy: 0, buttons: 0, wheel: 0,
                                                   now: 1.010, sampledAt: 1.010) == [point(2)])
                precondition(continuous.handleM240(dx: towardA * 2, dy: 0, buttons: 0, wheel: 0,
                                                   now: 1.101, sampledAt: 1.030) == [.leave])
                precondition(continuous.returnOverflow == 0 && continuous.edgeFrame == point(0))

                // Conversely, 1 ms between samples cannot defer a packet
                // that is already due by the actual transmission clock.
                var due = stream()
                precondition(due.handleM240(dx: -towardA, dy: 0, buttons: 0, wheel: 0,
                                            now: 1.010, sampledAt: 1.010) == [point(9)])
                precondition(due.handleM240(dx: -towardA, dy: 0, buttons: 0, wheel: 0,
                                            now: 1.020, sampledAt: 1.011) == [point(10)])

                func clicks(firstDelivery: TimeInterval, secondSample: TimeInterval, count: UInt8) {
                    var s = stream()
                    func send(_ mask: UInt8, _ delivery: Double, _ sample: Double) -> [Frame] {
                        s.handleM240(dx: 0, dy: 0, buttons: mask, wheel: 0, now: delivery, sampledAt: sample)
                    }
                    precondition(send(1, firstDelivery, 1.010) == [.desktop(.button(0, true, 1))])
                    precondition(send(0, 1.120, 1.050) == [.desktop(.button(0, false, 1))])
                    precondition(send(1, 1.560, secondSample) == [.desktop(.button(0, true, count))])
                    precondition(send(0, 1.570, 1.570) == [.desktop(.button(0, false, count))])
                }
                clicks(firstDelivery: 1.110, secondSample: 1.560, count: 1) // 550 ms delivered in 450 ms
                clicks(firstDelivery: 1.010, secondSample: 1.460, count: 2) // 450 ms delivered in 550 ms
                for invalid in [Double.nan, .infinity, 0, -1, 1.040, 1.800] {
                    clicks(firstDelivery: 1.010, secondSample: invalid, count: 1)
                }
                for invalid in [Double.nan, .infinity, 1000] {
                    var speed = stream()
                    for i in 1...8 {
                        let time = 1 + Double(i) * 0.008
                        _ = speed.handleM240(dx: -16 * towardA, dy: 0, buttons: 0, wheel: 0, now: 1.100,
                                             sampledAt: i == 1 ? invalid : time)
                    }
                    precondition(adaptive ? speed.gain > 1 : speed.gain == 1)
                }
                // Check either side of both inclusive deadlines at different
                // uptimes, with the same delivery time for every sample.
                for t in [1.0, 32, 60, 86400, 1e6, 1e7, 1e8] {
                    for extra in [-0.000001, 0, 0.000001] {
                        var edge = stream(t, interval: 0.2)
                        var click = edge
                        let delivery = t + 0.220
                        _ = edge.handleM240(dx: 6 * towardA, dy: 0, buttons: 0, wheel: 0,
                                            now: delivery, sampledAt: t)
                        _ = edge.handleM240(dx: 2 * towardA, dy: 0, buttons: 0, wheel: 0,
                                            now: delivery, sampledAt: t + 0.050 + extra)
                        precondition(edge.closed == (extra <= 0))
                        _ = click.handleM240(dx: 0, dy: 0, buttons: 1, wheel: 0, now: delivery, sampledAt: t)
                        _ = click.handleM240(dx: 0, dy: 0, buttons: 0, wheel: 0, now: delivery, sampledAt: t + 0.010)
                        let down = click.handleM240(dx: 0, dy: 0, buttons: 1, wheel: 0,
                                                    now: delivery, sampledAt: t + 0.200 + extra)
                        precondition(down == [.desktop(.button(0, true, extra <= 0 ? 2 : 1))])
                    }
                }
            }
        }
        print("PASS: M240 both layouts and speed modes, queued approach, clicks and independent send cadence")
    }

    static func m240Coalescing() {
        for rate in [125, 1000] {
            var hid = DesktopStream(size: size, verticalFraction: 0.5, now: 0)
            _ = hid.begin([])
            var baseline = hid
            for i in 1...rate {
                let time = Double(i) / Double(rate)
                let dy = i % 2 == 0 ? -1 : 1
                let frames = hid.handleM240(dx: 1, dy: dy, buttons: 0, wheel: 0, now: time)
                precondition(frames == baseline.move(dx: 1, dy: CGFloat(dy), now: time))
                precondition(hid.movePending == baseline.movePending)
            }
            precondition(hid.flush(now: 1.01) == baseline.flush(now: 1.01))
        }
        print("PASS: M240 and AppKit movement coalescing agree at 125 and 1000 Hz")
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

        // The shortcut itself may be the only indication that Command went down.
        precondition(key(.keyDown, 8, .command) == [.desktop(.modifiers(8)), .desktop(.key(8, true, false, 8))])
        precondition(key(.flagsChanged, 55, .command).isEmpty)
        precondition(key(.flagsChanged, 55) == [.desktop(.key(8, false, false, 8)), .desktop(.modifiers(0))])
        precondition(key(.keyUp, 8, .command).isEmpty)
        precondition(key(.keyDown, 8) == [.desktop(.key(8, true, false, 0))])
        precondition(key(.keyUp, 8) == [.desktop(.key(8, false, false, 0))])

        // No explicit modifier notifications or shortcut key-up. Reconcile
        // before sending the next ordinary keystroke, even for the same key.
        precondition(key(.keyDown, 9, [.shift, .command]) == [
            .desktop(.modifiers(9)), .desktop(.key(9, true, false, 9))])
        precondition(key(.keyDown, 9) == [
            .desktop(.key(9, false, false, 9)), .desktop(.modifiers(0)), .desktop(.key(9, true, false, 0))])
        precondition(key(.keyUp, 9) == [.desktop(.key(9, false, false, 0))])

        // Releasing Command must not cancel a different, previously held key.
        precondition(key(.keyDown, 0) == [.desktop(.key(0, true, false, 0))])
        precondition(key(.keyDown, 6, .command) == [.desktop(.modifiers(8)), .desktop(.key(6, true, false, 8))])
        precondition(key(.keyUp, 6) == [.desktop(.key(6, false, false, 8)), .desktop(.modifiers(0))])
        precondition(key(.keyDown, 0, repeatKey: true) == [.desktop(.key(0, true, true, 0))])
        precondition(key(.keyUp, 0) == [.desktop(.key(0, false, false, 0))])

        // Tab is tested only when the event has reached the application.
        precondition(key(.keyDown, 48, .control) == [.desktop(.modifiers(2)), .desktop(.key(48, true, false, 2))])
        precondition(key(.keyUp, 48, .control) == [.desktop(.key(48, false, false, 2))])
        precondition(key(.keyDown, 48, .command) == [.desktop(.modifiers(8)), .desktop(.key(48, true, false, 8))])
        precondition(key(.flagsChanged, 55) == [.desktop(.key(48, false, false, 8)), .desktop(.modifiers(0))])
        precondition(key(.keyDown, 53) == [.leave])
        precondition(key(.keyDown, 0).isEmpty)
    }

    static func pointerModifiers() {
        var s = DesktopStream(size: size, verticalFraction: 0.5, now: 0)
        _ = s.begin([])
        // No flagsChanged before Command-click. A subsequent drag near the
        // entry edge must follow the held button even on the first delta.
        precondition(s.handle(mouse(.leftMouseDown, .command), now: 0.01) == [
            .desktop(.modifiers(8)), .desktop(.button(0, true, 1))])
        precondition(s.move(dx: -150, dy: 90, now: 0.02) == [.desktop(.move(0, 540))])
        precondition(s.handle(mouse(.leftMouseUp), now: 0.03) == [
            .desktop(.modifiers(0)), .desktop(.button(0, false, 1))])

        // No Command key-up. A pending move belongs to the old chord. The
        // next click must be sent after both stale keys have been released.
        let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                 windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 8)!
        _ = s.handle(key, now: 1)
        _ = s.move(dx: 10, dy: 0, now: 1.02)
        precondition(s.move(dx: 2, dy: 0, now: 1.021).isEmpty)
        precondition(s.handle(mouse(.leftMouseDown), now: 1.022) == [
            .desktop(.move(12, 540)), .desktop(.key(8, false, false, 8)), .desktop(.modifiers(0)),
            .desktop(.button(0, true, 1))])
        _ = s.handle(mouse(.leftMouseUp), now: 1.03)

        let source = CGEventSource(stateID: .privateState)
        let scroll = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 1,
                             wheel1: 12, wheel2: 0, wheel3: 0)!
        scroll.flags = .maskControl
        precondition(s.handle(NSEvent(cgEvent: scroll)!, now: 2).first == .desktop(.modifiers(2)))
        let move = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: .zero,
                           mouseButton: .left)!
        move.flags = []
        move.setIntegerValueField(.mouseEventDeltaX, value: 4)
        precondition(s.handle(NSEvent(cgEvent: move)!, now: 2.01) == [
            .desktop(.modifiers(0)), .desktop(.move(16, 540))])
        print("PASS: first drag, Command-click, wheel and movement recover missed modifier changes")
    }
}
