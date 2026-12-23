import AppKit
import Carbon.HIToolbox

// No taps, permission requests or event posting. All time and coordinates
// are virtual. Replay a failure with the same seed and the reported index.
private struct Generator {
    var state: UInt64
    mutating func next(_ limit: Int) -> Int {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Int((state >> 32) % UInt64(limit))
    }
}

@main
private final class DesktopStress {
    private var rng: Generator
    private var index = 0
    private var failures: [String: Int] = [:]
    private var moves = 0, seams = 0, releases = 0, shortcuts = 0
    private var slowEntries = 0
    private init(seed: UInt64) { rng = Generator(state: seed) }

    private func check(_ ok: Bool, _ name: String) {
        guard !ok else { return }
        if failures[name] == nil { print("FAIL: \(name) first trace \(index)") }
        failures[name, default: 0] += 1
    }

    static func main() {
        let args = CommandLine.arguments
        guard args.count == 3, let count = Int(args[1]), count > 0 else { exit(2) }
        let seed = UInt64(args[2]) ?? args[2].utf8.reduce(UInt64(0)) { ($0 &* 131) &+ UInt64($1) }
        let run = DesktopStress(seed: seed)
        print("Desktop stress: seed=\(seed), \(count) round trips, in-memory Quartz sink")
        for i in 0..<count {
            run.index = i
            autoreleasepool { run.trace(side: i.isMultiple(of: 2) ? .right : .left) }
        }
        print("METRIC desktop_round_trips \(count) traces")
        print("METRIC desktop_internal_seams \(run.seams) checks")
        print("METRIC desktop_motion_samples \(run.moves) samples")
        print("METRIC desktop_shortcuts \(run.shortcuts) chords")
        print("METRIC desktop_held_releases \(run.releases) checks")
        print("METRIC desktop_delayed_fast_entries \(run.slowEntries) traces")
        for key in run.failures.keys.sorted() {
            print("METRIC desktop_\(key) \(run.failures[key]!) failures")
        }
        guard run.failures.isEmpty && run.slowEntries == 0 else { exit(1) }
        print("PASS: seeded left/right crossings, multi-display seams, shortcuts, interrupted drags and held keys")
    }

    // Two to five adjacent displays. Each has a different vertical extent
    // and covers y=301. Rotate the array to simulate focus enumeration order.
    private func trace(side: DesktopSide) {
        var screens: [CaptureScreen] = []
        let count = 2 + rng.next(4), primary = rng.next(count)
        let widths = (0..<count).map { _ in 720 + rng.next(3121) }
        var x = -widths.prefix(primary).reduce(0, +)
        for n in 0..<count {
            let h = n == primary ? 1080 : 600 + rng.next(1561)
            let y = n == primary ? 0 : 300 - rng.next(h)
            let frame = CGRect(x: x, y: y, width: widths[n], height: h)
            let bounds = CGRect(x: x, y: 1080 - y - h, width: widths[n], height: h)
            screens.append(CaptureScreen(id: UInt32(n + 1), frame: frame, bounds: bounds))
            x += widths[n]
        }
        let target = screens[side == .right ? count - 1 : 0]
        let rotation = rng.next(count)
        screens = Array(screens[rotation...] + screens[..<rotation])
        let dir: CGFloat = side == .right ? 1 : -1
        func edgeX(_ screen: CaptureScreen) -> CGFloat {
            side == .right ? screen.frame.maxX - 1 : screen.frame.minX
        }
        let tick = 1.0 / 120
        var edge = DesktopEdge(side: side)
        for screen in screens where screen.id != target.id {
            let seam = CGPoint(x: edgeX(screen), y: 301)
            let inside = CGPoint(x: seam.x - dir * 40, y: seam.y)
            check(edge.reached(inside, in: screens, buttons: 0, now: 0) == nil, "inner_entry")
            for t in [tick, 0.1] {
                check(edge.reached(seam, in: screens, buttons: 0, now: t) == nil, "seam_entry")
                seams += 1
            }
            edge = DesktopEdge(side: side)
        }
        let row = rng.next(Int(target.frame.height))
        let y = target.frame.maxY - CGFloat(row)
        func hit(_ distance: CGFloat, _ time: Double, _ buttons: Int = 0) -> CaptureScreen? {
            let p = CGPoint(x: edgeX(target) - dir * distance, y: y)
            return edge.reached(p, in: screens, buttons: buttons, now: time)
        }
        check(hit(90, 1) == nil && hit(0, 1 + tick, 1) == nil && hit(0, 2) == nil, "drag_entry")
        check(hit(40, 3) == nil && hit(0, 3 + tick) == target, "fast_entry")
        check(hit(0, 3.4) == nil && hit(0, 4) == nil, "repeated_entry")
        // A fast approach often spans two polls, with only a few points left
        // on the final sample. It should not incur a full dwell.
        let lastStep = CGFloat(1 + rng.next(7))
        check(hit(24, 5) == nil && hit(lastStep, 5 + tick) == nil, "early_entry")
        if hit(0, 5 + 2*tick) != target {
            slowEntries += 1
            check(hit(0, 5 + 4*tick) == target, "missed_entry")
        }
        let fraction = target.fraction(at: CGPoint(x: edgeX(target), y: y))
        let restored = target.returnPoint(fraction: fraction, side: side)
        check(abs(restored.y - (target.bounds.minY + CGFloat(row))) < 1e-6, "return_row")
        let inset = abs(edgeX(target) - restored.x)
        edge = DesktopEdge(side: side, returnedAt: 6)
        check(hit(inset, 6.001) == nil && hit(0, 6.01) == nil && hit(0, 6.3) == nil, "bounce")
        // If the user deliberately moves farther inward and then back to
        // the edge during the rebound guard, the fresh approach must work.
        edge = DesktopEdge(side: side, returnedAt: 7)
        let inward = inset + CGFloat(7 + rng.next(9))
        check(hit(inset, 7.001) == nil && hit(inward, 7.04) == nil, "inward_entry")
        check(hit(0, 7.05) == target || hit(0, 7.08) == target, "missed_retry")
        edge = DesktopEdge(side: side, returnedAt: 8)
        let delay = Double(150 + rng.next(3000)) / 1000
        check(hit(inset, 8.005) == nil && hit(0, 8 + delay) == nil && hit(0, 8 + delay + 0.02) == target,
              "after_background_pause")

        let width = 800 + rng.next(3041), height = 600 + rng.next(1561)
        var gate = Gate(role: .receiver, mode: .desktop)
        check(gate.accept(.requestDesktop, from: .sender), "request")
        check(gate.accept(.allowDesktop(UInt16(width), UInt16(height)), from: .receiver), "allow")
        var stream = DesktopStream(size: CGSize(width: width, height: height),
                                   verticalFraction: fraction, now: 0, side: side)
        var events = [CGEvent]()
        let sink = DesktopOutput { events.append($0) }
        func send(_ frames: [Frame]) {
            for frame in frames {
                guard let parsed = Frame(frame.data), parsed == frame, gate.accept(parsed, from: .sender) else {
                    check(false, "wire_order")
                    continue
                }
                if case .desktop(let input) = parsed { check(sink.apply(input), "event_order") }
                if parsed == .leave { sink.releaseAll() }
            }
        }
        send(stream.begin([]))
        let dt = 1 / Double([120, 240, 500, 1000][rng.next(4)])
        for i in 1...32 {
            let dx = CGFloat(rng.next(50)) / 4, dy = CGFloat(rng.next(81) - 40) / 4
            send(stream.move(dx: dir * dx, dy: dy, now: Double(i) * dt))
            moves += 1
        }
        send(stream.flush(now: 0.3))
        check(!stream.closed && gate.overB, "premature_exit")
        send(stream.move(dx: -dir * CGFloat(width + 20), dy: 0, now: 0.4))
        check(stream.closed && !gate.overB && stream.flush(now: 0.5).isEmpty, "missed_return")

        // A fresh entry after any previous return. Simulate lost flagsChanged
        // and shortcut key-up events, including Command-click and a held drag.
        stream = DesktopStream(size: CGSize(width: width, height: height), verticalFraction: fraction, now: 1, side: side)
        send(stream.begin([]))
        events.removeAll()
        let code = UInt16([kVK_ANSI_C, kVK_ANSI_V, kVK_Tab, kVK_Space, kVK_ANSI_Z][rng.next(5)])
        let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                                   windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                                   isARepeat: false, keyCode: code)!
        send(stream.handle(key, now: 1.01))
        check(events.map(\.type) == [.flagsChanged, .keyDown] && events.last?.flags.contains(.maskCommand) == true,
              "shortcut")
        shortcuts += 1
        let holdCommand = rng.next(2) == 0
        let mouse = NSEvent.mouseEvent(with: .leftMouseDown, location: .zero,
                                      modifierFlags: holdCommand ? .command : [], timestamp: 0, windowNumber: 0,
                                      context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        send(stream.handle(mouse, now: 1.02))
        check(events.last?.type == .leftMouseDown && events.last?.flags.contains(.maskCommand) == holdCommand,
              "stale_command_click")
        send(stream.move(dx: -dir * CGFloat(width + 30), dy: 0, now: 1.4))
        check(!stream.closed && events.last?.type == .leftMouseDragged, "drag_return")
        let stopped: DesktopHandoff.Route
        switch rng.next(4) {
        case 0: stopped = DesktopHandoff.route(.tapDisabledByTimeout, code: 0, flags: [], secure: false)
        case 1: stopped = DesktopHandoff.route(.tapDisabledByUserInput, code: 0, flags: [], secure: false)
        case 2: stopped = DesktopHandoff.route(.keyDown, code: 0, flags: [], secure: true)
        default: stopped = DesktopHandoff.route(.keyDown, code: Int64(kVK_ANSI_Period),
                                                flags: [.maskControl,.maskAlternate,.maskCommand], secure: false)
        }
        check(stopped != .forward, "fault_forwarded")
        sink.releaseAll()
        let countAfterStop = events.count
        sink.releaseAll()
        check(countAfterStop == events.count && events.last?.flags == [] &&
              events.filter { $0.type == .keyUp }.count == 1 &&
              events.filter { $0.type == .leftMouseUp }.count == 1 &&
              events.filter { $0.type == .flagsChanged }.count == 2, "stuck_input")
        releases += 1
    }
}
