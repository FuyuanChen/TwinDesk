import AppKit

@main
struct RuntimeTests {
    static func cursorBalance() {
        var calls: [Bool] = []
        var temp: [Bool] = []
        let request = CursorRequest(quartz: { calls.append($0); return true }, until: { temp.append($0) })
        precondition(request.start(.none) == "none" && request.restore() && calls.isEmpty && temp.isEmpty)
        precondition(request.start(.until) == "untilRequested")
        precondition(request.start(.quartz) == "alreadyRequested" && calls.isEmpty)
        precondition(request.restore() && request.restore() && temp == [true, false])
        precondition(request.start(.quartz) == "quartzAccepted")
        precondition(request.start(.quartz) == "alreadyRequested")
        precondition(request.restore() && request.restore() && calls == [true, false])
        var deniedCalls: [Bool] = []
        let denied = CursorRequest(quartz: { deniedCalls.append($0); return false }, until: { _ in fatalError() })
        precondition(denied.start(.quartz) == "quartzDenied" && denied.restore() && deniedCalls == [true])
        var attempts = 0
        let retry = CursorRequest(quartz: { hide in
            if hide { return true }
            attempts += 1
            return attempts == 2
        }, until: { _ in fatalError() })
        precondition(retry.start(.quartz) == "quartzAccepted")
        precondition(!retry.restore() && retry.restore() && retry.restore() && attempts == 2)
        print("PASS: simulated hide/show pairs, ignored duplicate, denial and restore retry; no real cursor API called")
    }

    static func displays() {
        let displays = [CGRect(x: -1680, y: -140, width: 1680, height: 1050),
                        CGRect(x: 0, y: 0, width: 1440, height: 900),
                        CGRect(x: 1440, y: 75, width: 1920, height: 1080)]
        for edge: StartEdge in [.left, .right] {
            var gate = EntryGate(edge: edge, screens: displays)
            let interior = CGPoint(x: 720, y: 450)
            let outer = CGPoint(x: edge == .left ? -1680 : 3359.5, y: 450)
            let inner = CGPoint(x: edge == .left ? 0 : 1439, y: 450)
            precondition(!gate.hit(point: outer, buttons: 0, elapsed: 0))
            precondition(!gate.hit(point: interior, buttons: 0, elapsed: 1))
            precondition(!gate.hit(point: inner, buttons: 0, elapsed: 2))
            precondition(!gate.hit(point: outer, buttons: 1, elapsed: 3))
            precondition(!gate.hit(point: outer, buttons: 0, elapsed: 4))
            precondition(!gate.hit(point: interior, buttons: 0, elapsed: 5))
            precondition(gate.hit(point: outer, buttons: 0, elapsed: 6))
            precondition(!gate.hit(point: outer, buttons: 0, elapsed: 15))
        }
        var partial = EntryGate(edge: .right, screens: displays)
        precondition(!partial.hit(point: CGPoint(x: 700, y: 30), buttons: 0, elapsed: 0))
        precondition(partial.hit(point: CGPoint(x: 1439, y: 30), buttons: 0, elapsed: 0.05))
        var now = EntryGate(edge: .now, screens: displays)
        precondition(!now.hit(point: .zero, buttons: 0, elapsed: 0.9))
        precondition(!now.hit(point: .zero, buttons: 2, elapsed: 1))
        precondition(now.hit(point: .zero, buttons: 0, elapsed: 1))
        print("PASS: three simulated displays, negative origin, internal seams, partial rows, drag and fresh-edge guard")
    }

    static func stress() {
        let sample = Sample(point: CGPoint(x: -1200, y: 450), front: 9, activated: false, interrupted: false)
        var sessions = 0, values = 0, closed = 0
        for rate in [125, 500, 1000, 8000] {
            for index in 0..<100 {
                let t = Trial(edge: index.isMultiple(of: 2) ? .left : .right, initial: sample, now: 0, seconds: 1)!
                t.acquire(open: { true }, release: { closed += 1; return true })
                for i in 0..<rate {
                    let time = Double(i) / Double(rate)
                    t.receive(.y, by: (i / 40).isMultiple(of: 2) ? 1 : -1, now: time)
                    if i.isMultiple(of: max(1, rate / 250)) { t.observe(sample, now: time) }
                }
                t.observe(sample, now: 1)
                t.finish()
                precondition(t.receiver.samples == rate && t.isolationObserved)
                sessions += 1
                values += t.receiver.samples
            }
        }
        precondition(sessions == closed && values == 962500)
        print("PASS: \(sessions) simulated sessions, \(values) vertical axis updates, \(closed) cleanups, modeled 125/500/1000/8000 Hz; not a hardware benchmark")
    }

    static func main() {
        displays()
        cursorBalance()
        stress()
    }
}
