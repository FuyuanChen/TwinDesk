// Loopback only. The test stops at decoded frames, without any system input.
import AppKit
import Carbon.HIToolbox
import Darwin

@main
struct DesktopLinkTests {
    // Replay A's real motion logic through the loopback connection, including
    // the first reverse delta, return to A and a second entry on another row.
    static func crossing(_ side: DesktopSide) -> [Frame] {
        var stream = DesktopStream(size: CGSize(width: 1440, height: 900), verticalFraction: 0, now: 0, side: side)
        let direction: CGFloat = side == .right ? 1 : -1
        var frames = stream.begin([])
        frames += stream.move(dx: -720 * direction, dy: 280, now: 1)
        frames += stream.move(dx: 100 * direction, dy: 75, now: 1.2)
        let exit = stream.move(dx: -132 * direction, dy: 0, now: 1.3)
        if let edge = stream.edgeFrame { frames.append(edge) }
        frames += exit
        let expected: [Frame] = side == .right
            ? [.desktop(.move(20, 0)), .desktop(.move(120, 75)), .desktop(.move(0, 75)), .leave]
            : [.desktop(.move(1419, 0)), .desktop(.move(1319, 75)), .desktop(.move(1439, 75)), .leave]
        precondition(frames == expected)
        return frames
    }

    static let initial: [Frame] = crossing(.right) + crossing(.left) + [
        .desktop(.move(0, 480)), .desktop(.button(0, true, 1)),
        .desktop(.move(1439, 899)), .desktop(.button(0, false, 1)),
        .desktop(.scroll(-36, 11)), .desktop(.modifiers(8)),
        .desktop(.key(0, true, false, 8)), .desktop(.key(0, false, false, 8)),
        .desktop(.modifiers(0)), .leave, .desktop(.move(0, 0)), .leave
    ]

    // Simulate one movement per tick, interleaving complete shortcuts. These
    // NSEvents are consumed in memory by DesktopStream, never posted to macOS.
    static func motion() -> [[Frame]] {
        let shortcuts: [(Int, NSEvent.ModifierFlags)] = [
            (kVK_Tab, .command), (kVK_ANSI_C, .command), (kVK_Space, .command),
            (kVK_LeftArrow, .control), (kVK_RightArrow, .control)
        ]
        var stream = DesktopStream(size: CGSize(width: 1440, height: 900), verticalFraction: 0, now: 0)
        var ticks = [stream.begin([])]
        for i in 1...60 {
            let now = Double(i) / 120
            var frames = stream.move(dx: 8, dy: 3, now: now)
            precondition(frames == [.desktop(.move(UInt16(20 + 8 * i), UInt16(3 * i)))])
            if i % 10 == 0 && i / 10 <= shortcuts.count {
                let (code, flags) = shortcuts[i / 10 - 1]
                let key = UInt16(code)
                let bits: UInt8 = flags == .command ? 8 : 2
                func event(_ type: NSEvent.EventType, _ key: UInt16, _ flags: NSEvent.ModifierFlags) -> [Frame] {
                    let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: now,
                        windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                        isARepeat: false, keyCode: key)!
                    return stream.handle(e, now: now)
                }
                var chord = event(.keyDown, key, flags)
                if code != kVK_Tab { chord += event(.keyUp, key, flags) } // AppKit may omit Cmd-Tab's key-up.
                chord += event(.flagsChanged, UInt16(flags == .command ? kVK_Command : kVK_Control), [])
                precondition(chord == [.desktop(.modifiers(bits)), .desktop(.key(key, true, false, bits)),
                                       .desktop(.key(key, false, false, bits)), .desktop(.modifiers(0))])
                frames += chord
            }
            ticks.append(frames)
        }
        let end = stream.move(dx: -520, dy: 0, now: 0.51)
        precondition(end == [.leave])
        ticks.append(end + crossing(.left))
        return ticks
    }

    static func fail(_ message: String) -> Never {
        print("FAIL: desktop link: " + message)
        exit(1)
    }

    static func main() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { fail("timeout") }
        DispatchQueue.main.async {
            connect(.desktop, .desktop) {
                print("PASS: desktop approval, dimensions, ordered input, return, re-entry and disconnect")
                connect(.window, .desktop) {
                    connect(.desktop, .window) {
                        print("PASS: incompatible modes rejected before approval in both directions")
                        exit(0)
                    }
                }
            }
        }
        dispatchMain()
    }

    static func connect(_ sender: Mode, _ receiver: Mode, then next: @escaping () -> Void) {
        let route = CableRoute.loopback(UInt16.random(in: 33100...38999))
        let invite = Invitation()
        let a = Session(route: route, role: .sender, mode: sender)
        let b = Session(route: route, role: .receiver, mode: receiver)
        let size = CGSize(width: 1440, height: 900)
        let ticks = sender == receiver ? motion() : []
        let activeSamples = initial + ticks.flatMap { $0 }
        let beforePause: [Frame] = [.desktop(.move(20, 0)), .desktop(.move(80, 50))]
        let afterPause: [Frame] = [.desktop(.move(120, 80)), .leave] + crossing(.right)
        let samples = activeSamples + beforePause + afterPause
        var idleStream = DesktopStream(size: size, verticalFraction: 0, now: 0)
        var sent = [TimeInterval](), delays = [TimeInterval]()
        var paired = false, approved = false
        var index = 0, closed = 0

        func didClose(_ reason: String) {
            guard paired, sender != receiver || index == samples.count else { fail(reason) }
            closed += 1
            if closed == 2 { DispatchQueue.main.async(execute: next) }
        }

        a.update = { event in
            switch event {
            case .pairing: paired = true
            case .active:
                guard approved, a.desktopSize == size else { fail("unexpected activation or size") }
                for frame in initial { a.send(frame) }
                let start = DispatchTime.now()
                for (i, frames) in ticks.enumerated() {
                    DispatchQueue.main.asyncAfter(deadline: start + Double(i) / 120) {
                        for frame in frames {
                            sent.append(ProcessInfo.processInfo.systemUptime)
                            a.send(frame)
                        }
                    }
                }
            case .closed(let reason): didClose(reason)
            default: fail("unexpected sender update")
            }
        }

        b.update = { event in
            switch event {
            case .listening: a.start(invite)
            case .prompt:
                guard sender == receiver else { fail("prompt for incompatible modes") }
                b.approve() // Approval for window tests must never authorize desktop control.
                a.send(.desktop(.move(4, 5)))
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    guard index == 0, a.desktopSize == .zero else { fail("premature desktop input") }
                    approved = true
                    b.approveDesktop(width: 1440, height: 900)
                }
            case .active:
                guard approved, b.desktopSize == size else { fail("receiver activated early") }
            case .display(let frame):
                guard approved, index < samples.count, frame == samples[index] else { fail("unexpected input") }
                // Exclude the entry sample, shortcuts and subsequent re-entry.
                let offset = index - initial.count
                if offset > 0, delays.count < 60, case .desktop(.move) = frame {
                    delays.append((ProcessInfo.processInfo.systemUptime - sent[offset]) * 1000)
                }
                index += 1
                if index == activeSamples.count {
                    precondition(delays.count == 60)
                    delays.sort()
                    print("PASS: 60 moves at 120 Hz, Cmd-Tab/C/Space, Ctrl-arrows and re-entry")
                    // Nearest ranks for 60 samples are 30 and 57. No timing thresholds.
                    print(String(format: "Loopback send to decode p50 %.3f ms, p95 %.3f ms", delays[29], delays[56]))
                    for f in idleStream.begin([]) { a.send(f) }
                    for f in idleStream.move(dx: 60, dy: 50, now: 0.01) { a.send(f) }
                } else if index == activeSamples.count + beforePause.count {
                    // Keep control on B. Only heartbeats cross the link for
                    // longer than the four-second live session deadline.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 4.5) {
                        for f in idleStream.move(dx: 40, dy: 30, now: 4.51) { a.send(f) }
                        for f in idleStream.move(dx: -140, dy: 0, now: 4.52) { a.send(f) }
                        for f in crossing(.right) { a.send(f) }
                    }
                } else if index == samples.count {
                    print("PASS: same desktop session survives 4.5 s idle on B, resumes motion, returns, re-enters and leaves")
                    a.stop()
                }
            case .closed(let reason): didClose(reason)
            default: fail("unexpected receiver update")
            }
        }
        b.start(invite)
    }
}
