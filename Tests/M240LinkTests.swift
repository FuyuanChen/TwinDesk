// Real Session transport over lo0 only. Reports and keys are synthetic,
// and DesktopOutput sends every Quartz event to an in-memory sink.
import AppKit
import Carbon.HIToolbox
import Darwin

@main
struct M240LinkTests {
    static let size = CGSize(width: 1440, height: 901)

    static func key(_ type: NSEvent.EventType, _ code: Int, _ flags: NSEvent.ModifierFlags) -> NSEvent {
        NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0,
            windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
            isARepeat: false, keyCode: UInt16(code))!
    }

    static func crossing(_ side: DesktopSide) -> [Frame] {
        let towardA = side == .left ? 1 : -1
        var stream = DesktopStream(size: size, verticalFraction: 0.5, now: 0, side: side)
        var frames = stream.begin([])
        func report(_ ms: Int, dx: Int = 0, dy: Int = 0, buttons: UInt8 = 0, wheel: Int = 0) {
            let output = stream.handleM240(dx: dx, dy: dy, buttons: buttons, wheel: wheel, now: Double(ms) / 1000)
            // Match DesktopCapture.leave() when a coalesced move reaches the seam.
            if output.last == .leave, let edge = stream.edgeFrame { frames.append(edge) }
            frames += output
        }
        report(1, dx: -towardA * 12, dy: 2)
        report(2, dx: -towardA * 4, dy: 3, buttons: 1)
        report(3, dx: -towardA * 6, dy: 2, buttons: 1)
        report(4, dx: -towardA * 8, dy: -7)
        report(5, wheel: 2)
        report(6, wheel: -1)
        report(7, buttons: 2)
        report(8)
        frames += stream.handle(key(.keyDown, kVK_ANSI_C, .command), now: 0.009)
        // Command release must synthesize the missing C key-up before moving.
        frames += stream.handle(key(.flagsChanged, kVK_Command, []), now: 0.010)
        report(11, dx: towardA * 48)
        report(12, dx: towardA * 10, dy: towardA * 50)

        let screen = CaptureScreen(id: 2, frame: CGRect(x: -1920, y: 100, width: 1920, height: 1081),
                                   bounds: CGRect(x: -1920, y: -280, width: 1920, height: 1081))
        let landing = stream.returnPoint(on: screen)
        precondition(stream.closed && !stream.movePending && frames.last == .leave && stream.returnOverflow == 8)
        precondition(landing.x == (side == .left ? -1912 : -9))
        precondition(abs(landing.y - CGFloat(260 + 52 * towardA)) < 1e-6)
        return frames
    }

    static func verifyCrossing(_ events: [CGEvent], _ side: DesktopSide) {
        let towardA = side == .left ? 1 : -1
        func point(_ distance: Int, _ y: Int) -> CGPoint {
            CGPoint(x: side == .left ? 1439 - distance : distance, y: y)
        }
        precondition(events.map(\.type) == [
            .mouseMoved, .mouseMoved, .mouseMoved, .leftMouseDown, .leftMouseDragged, .leftMouseUp,
            .scrollWheel, .scrollWheel, .rightMouseDown, .rightMouseUp,
            .flagsChanged, .keyDown, .keyUp, .flagsChanged, .mouseMoved, .mouseMoved
        ])
        precondition(events[0].location == point(20, 450) && events[0].flags == [])
        precondition(events[0].getIntegerValueField(.mouseEventDeltaX) == 0)
        precondition(events[1].location == point(32, 452))
        precondition(events[2...3].allSatisfy { $0.location == point(36, 455) })
        precondition(events[4...9].allSatisfy { $0.location == point(50, 450) })
        precondition(events[4].getIntegerValueField(.mouseEventDeltaX) == Int64(-14 * towardA))
        precondition(events[4].getIntegerValueField(.mouseEventDeltaY) == -5)
        precondition(events[6].getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == 24)
        precondition(events[7].getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == -12)
        precondition(events[8...9].allSatisfy { $0.getIntegerValueField(.mouseEventButtonNumber) == 1 })
        precondition(events[10...13].map(\.flags) == [.maskCommand, .maskCommand, .maskCommand, []])
        precondition(events[11...12].allSatisfy { $0.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_ANSI_C) })
        precondition(events[14].location == point(2, 450))
        precondition(events[15].location == point(0, 450 + 10 * towardA) && events[15].flags == [])
    }

    // Exercise natural starts alongside the original button-initiated
    // crossings. The 10-point approach used 2 X and 1 Y on A. A calibration
    // of 2 points/count applies only to later exclusive mouse reports.
    static func natural(_ side: DesktopSide) -> [Frame] {
        let towardA = side == .left ? 1 : -1
        var stream = DesktopStream(size: size, verticalFraction: 0.5, now: 0, side: side,
                                   entry: .edge(overflow: 8, remainingY: 4, gain: 2))
        var frames = stream.begin([])
        frames += stream.handleM240(dx: towardA * 3, dy: -2, buttons: 0, wheel: 0, now: 0.001)
        let end = stream.handleM240(dx: towardA * 5, dy: -25, buttons: 0, wheel: 0, now: 0.002)
        precondition(end == [.leave] && stream.returnOverflow == 8)
        guard let edge = stream.edgeFrame else { fail("missing edge update") }
        let screen = CaptureScreen(id: 2, frame: CGRect(x: -1920, y: 100, width: 1920, height: 1081),
                                   bounds: CGRect(x: -1920, y: -280, width: 1920, height: 1081))
        let landing = stream.returnPoint(on: screen)
        precondition(landing.x == (side == .left ? -1912 : -9) && abs(landing.y - 208) < 1e-6)
        return frames + [edge] + end
    }

    static func verifyNatural(_ events: [CGEvent], _ side: DesktopSide) {
        let direction = side == .left ? 1 : -1
        let edge = side == .left ? 1439 : 0
        precondition(events.map(\.type) == [.mouseMoved, .mouseMoved, .mouseMoved])
        precondition(events.map(\.location) == [
            CGPoint(x: edge - direction * 8, y: 454), CGPoint(x: edge - direction * 2, y: 450),
            CGPoint(x: edge, y: 440)
        ])
        precondition(events.map { $0.getIntegerValueField(.mouseEventDeltaX) } ==
                     [0, Int64(direction * 6), Int64(direction * 2)])
        precondition(events.map { $0.getIntegerValueField(.mouseEventDeltaY) } == [0, -4, -10])
    }

    // Enter fast, correct slowly. A real loopback receiver must see the
    // first two full-gain moves and finish at one point per report.
    static func adaptive() -> [Frame] {
        var s = DesktopStream(size: size, verticalFraction: 0.5, now: 0, side: .left,
                              entry: .edge(overflow: 40, remainingY: 0, gain: 2))
        s.followSpeed(M240SpeedProfile())
        var frames = s.begin([])
        for i in 1...14 {
            frames += s.handleM240(dx: -1, dy: 0, buttons: 0, wheel: 0, now: Double(i) * 0.008)
        }
        precondition(s.gain == 1 && frames.count == 15)
        return frames + [.leave]
    }

    // Keep both clicks in the same place. The processing-time interval is
    // only 450 ms, but the physical interval exceeds the 500 ms threshold.
    // Two movements sampled 80 ms apart arrive in one batch at the seam.
    static func backlog() -> [Frame] {
        var s = DesktopStream(size: size, verticalFraction: 0.5, now: 1, side: .left,
                              doubleClickInterval: 0.5, entry: .edge(overflow: 8, remainingY: 0, gain: 1))
        s.followSpeed(M240SpeedProfile())
        var frames = s.begin([])
        func report(_ sample: Double, _ delivery: Double, _ buttons: UInt8, _ dx: Int = 0) {
            frames += s.handleM240(dx: dx, dy: 0, buttons: buttons, wheel: 0,
                                   now: delivery, sampledAt: sample)
        }
        report(1.01, 1.11, 1)
        report(1.05, 1.111, 0)
        report(1.56, 1.56, 1)
        report(1.62, 1.62, 0)
        report(1.70, 1.779, 0, 6)
        report(1.78, 1.780, 0, 2)
        frames += s.flush(now: 1.785)
        precondition(!s.closed && frames.last == .desktop(.move(1439, 450)))
        report(1.79, 1.79, 0, 1)
        precondition(s.closed && frames.last == .leave && s.returnOverflow == 1)
        return frames
    }

    static func escape() -> [Frame] {
        var stream = DesktopStream(size: size, verticalFraction: 0.5, now: 0)
        var frames = stream.begin(.shift)
        frames += stream.handleM240(dx: 0, dy: 0, buttons: 1, wheel: 0, now: 0.001)
        frames += stream.handle(key(.keyDown, kVK_ANSI_A, .shift), now: 0.002)
        frames += stream.handle(key(.keyDown, kVK_Escape, .shift), now: 0.003)
        precondition(stream.closed && frames.last == .leave)
        precondition(stream.handle(key(.keyUp, kVK_Escape, []), now: 0.004).isEmpty)
        return frames
    }

    static func wheelStroke() -> [Frame] {
        var s = DesktopStream(size: size, verticalFraction: 0.5, now: 1)
        s.followWheelSpeed(factor: 1)
        var frames = s.begin([])
        for (i, n) in [1, 1, 1, 1, 1, -1].enumerated() {
            frames += s.handleM240(dx: 0, dy: 0, buttons: 0, wheel: n,
                                   now: 1.20, sampledAt: 1.01 + Double(i) * 0.010)
        }
        return frames + [.leave]
    }

    static func fail(_ reason: String) -> Never {
        print("FAIL: M240 loopback " + reason)
        exit(1)
    }

    static func main() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { fail("timeout") }
        DispatchQueue.main.async { connect() }
        dispatchMain()
    }

    static func connect() {
        let route = CableRoute.loopback(UInt16.random(in: 39000...40999))
        precondition(route.nic.type == .loopback && route.link.name == "lo0" && route.link.address == "127.0.0.1")
        let invite = Invitation()
        let a = Session(route: route, role: .sender, mode: .desktop)
        let b = Session(route: route, role: .receiver, mode: .desktop)
        let sides: [DesktopSide] = [.left, .right]
        var frames = escape() + sides.flatMap(natural) + sides.flatMap(crossing)
        frames += adaptive()
        var sawAdaptive = false
        frames += backlog()
        var sawBacklog = false
        let nextBatch = frames.count
        frames += wheelStroke()
        var sawWheel = false
        // Final entry ends without a leave, button-up, key-up or modifier release.
        var stream = DesktopStream(size: size, verticalFraction: 0.5, now: 0)
        frames += stream.begin(.shift)
        frames += stream.handleM240(dx: 0, dy: 0, buttons: 4, wheel: 0, now: 0.01)
        frames += stream.handle(key(.keyDown, kVK_ANSI_A, .shift), now: 0.02)
        var events = [CGEvent]()
        let output = DesktopOutput { events.append($0) }
        var received = 0, leaves = 0
        var escaped = false, naturalLeaves = 0
        var approved = false, senderClosed = false

        a.update = { event in
            switch event {
            case .pairing: break
            case .active:
                guard approved, a.desktopSize == size else { fail("sender approval") }
                for frame in frames[..<nextBatch] { a.send(frame) }
            case .closed(let reason):
                guard a.userStopped && received == frames.count else { fail(reason) }
                senderClosed = true
            default: fail("unexpected sender update")
            }
        }
        b.update = { event in
            switch event {
            case .listening: a.start(invite)
            case .prompt: b.approveDesktop(width: 1440, height: 901)
            case .active:
                guard b.desktopSize == size else { fail("receiver dimensions") }
                approved = true
            case .display(let frame):
                guard approved, received < frames.count, frame == frames[received] else { fail("frame order") }
                received += 1
                switch frame {
                case .desktop(let input):
                    guard output.apply(input) else { fail("rejected input") }
                case .leave:
                    output.releaseAll()
                    if !escaped {
                        precondition(events.map(\.type) == [.mouseMoved, .flagsChanged, .leftMouseDown, .keyDown,
                                                           .keyUp, .leftMouseUp, .flagsChanged])
                        precondition(events[4].getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_ANSI_A))
                        precondition(events[6].flags == [] && !a.userStopped && !b.userStopped)
                        escaped = true
                    } else if naturalLeaves < sides.count {
                        verifyNatural(events, sides[naturalLeaves])
                        naturalLeaves += 1
                    } else if leaves < sides.count {
                        verifyCrossing(events, sides[leaves])
                        leaves += 1
                    } else if !sawAdaptive {
                        precondition(events.count == 15 && !sawAdaptive)
                        precondition(events.allSatisfy { $0.type == .mouseMoved && $0.location.y == 450 })
                        precondition(events.prefix(3).map { $0.location.x } == [1399, 1397, 1395])
                        precondition(events.suffix(5).allSatisfy { $0.getIntegerValueField(.mouseEventDeltaX) == -1 })
                        sawAdaptive = true
                    } else if !sawBacklog {
                        precondition(!sawBacklog)
                        precondition(events.map(\.type) == [.mouseMoved, .leftMouseDown, .leftMouseUp,
                            .leftMouseDown, .leftMouseUp, .mouseMoved, .mouseMoved])
                        precondition(events[1...4].allSatisfy { $0.getIntegerValueField(.mouseEventClickState) == 1 })
                        precondition(events.suffix(2).map { $0.location.x } == [1437, 1439])
                        sawBacklog = true
                        // Keep the existing pending-frame limit intact.
                        precondition(received == nextBatch)
                        for f in frames[nextBatch...] { a.send(f) }
                    } else {
                        precondition(!sawWheel && events.count == 7 && events[0].type == .mouseMoved)
                        let scrolls = events.dropFirst()
                        precondition(scrolls.allSatisfy { $0.type == .scrollWheel && $0.location == events[0].location })
                        precondition(scrolls.map { $0.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) }
                                     == [32, 56, 80, 104, 120, -32])
                        sawWheel = true
                    }
                    events.removeAll()
                default: fail("unexpected frame")
                }
                if received == frames.count {
                    precondition(escaped && naturalLeaves == 2)
                    precondition(leaves == 2)
                    precondition(sawAdaptive)
                    precondition(sawBacklog)
                    precondition(sawWheel)
                    precondition(events.map(\.type) == [.mouseMoved, .flagsChanged, .otherMouseDown, .keyDown])
                    precondition(events[2...3].allSatisfy { $0.flags == .maskShift })
                    a.disconnect()
                }
            case .closed(let reason):
                guard senderClosed && !b.userStopped && received == frames.count else { fail(reason) }
                // Mirror the receiver's close callback. Repeating cleanup is safe.
                output.releaseAll()
                output.releaseAll()
                precondition(events.dropFirst(4).map(\.type) == [.keyUp, .otherMouseUp, .flagsChanged])
                precondition(events[4].getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_ANSI_A))
                precondition(events[5].getIntegerValueField(.mouseEventButtonNumber) == 2)
                precondition(events[6].flags == [])
                print("PASS: backlogged clicks stay single and a paused exact touch stays on B until the next push")
                print("PASS: M240 adaptive fast entry and fine corrections applied by the loopback receiver")
                print("PASS: accelerated and reversed wheel deltas reach the same location over loopback")
                print("PASS: M240 Esc cleanup, same-link reentry and bidirectional 2+8 natural first frames")
                print("PASS: M240 loopback, drag, wheel, right-click, Command-C, both 2+8 returns and disconnect release")
                exit(0)
            default: fail("unexpected receiver update")
            }
        }
        b.start(invite)
    }
}
