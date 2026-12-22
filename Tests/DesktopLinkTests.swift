// Loopback only. The test stops at decoded frames, without any system input.
import Foundation
import CoreGraphics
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
        frames += stream.move(dx: -132 * direction, dy: 0, now: 1.3)
        let expected: [Frame] = side == .right
            ? [.desktop(.move(20, 0)), .desktop(.move(120, 75)), .leave]
            : [.desktop(.move(1419, 0)), .desktop(.move(1319, 75)), .leave]
        precondition(frames == expected)
        return frames
    }

    static let samples: [Frame] = crossing(.right) + crossing(.left) + [
        .desktop(.move(0, 480)), .desktop(.button(0, true, 1)),
        .desktop(.move(1439, 899)), .desktop(.button(0, false, 1)),
        .desktop(.scroll(-36, 11)), .desktop(.modifiers(8)),
        .desktop(.key(0, true, false, 8)), .desktop(.key(0, false, false, 8)),
        .desktop(.modifiers(0)), .leave, .desktop(.move(0, 0)), .leave
    ]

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
                for frame in samples { a.send(frame) }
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
                index += 1
                if index == samples.count { a.stop() }
            case .closed(let reason): didClose(reason)
            default: fail("unexpected receiver update")
            }
        }
        b.start(invite)
    }
}
