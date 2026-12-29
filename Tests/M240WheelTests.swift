// Synthetic reports only. Check the stream and wire format without posting events.
import AppKit

@main struct M240WheelTests {
    static func stream(_ factor: CGFloat? = 1, motion: Bool = true, side: DesktopSide = .left,
                       flags: NSEvent.ModifierFlags = []) -> DesktopStream {
        var s = DesktopStream(size: CGSize(width: 1440, height: 901), verticalFraction: 0.5,
                              now: 1, side: side, entry: .edge(overflow: 20, remainingY: 0, gain: 2))
        if let factor { s.followWheelSpeed(factor: factor) }
        if motion { s.followSpeed(M240SpeedProfile()) }
        _ = s.begin(flags)
        return s
    }

    static func tick(_ s: inout DesktopStream, _ counts: Int, _ sample: Double, delivered: Double? = nil) -> Int {
        let frames = s.handleM240(dx: 0, dy: 0, buttons: 0, wheel: counts, now: delivered ?? sample, sampledAt: sample)
        guard frames.count == 1, case .desktop(.scroll(let v, 0)) = frames[0],
              Frame(frames[0].data) == frames[0] else { fatalError("unexpected wheel frames") }
        return Int(v)
    }

    static func cadence() {
        for factor: CGFloat in [0.75, 1, 1.25] {
            let base = Int(32 * factor)
            var last = 0
            for ms in [250, 160, 120, 100, 80, 60, 40, 25, 15, 10] {
                var s = stream(factor)
                let pixels = (0..<10).map { tick(&s, 1, 1.1 + Double($0 * ms) / 1000) }
                let total = pixels.reduce(0, +)
                precondition(pixels.first == base && total >= last)
                precondition(pixels.allSatisfy { (base...Int(120 * factor)).contains($0) })
                if ms >= 160 { precondition(total == 10 * base) }
                if ms <= 15 {
                    precondition(pixels == [32,56,80,104,120,120,120,120,120,120].map { Int(CGFloat($0) * factor) })
                }
                if factor == 1 { print("METRIC wheel_10_\(ms)ms \(total) px") }
                last = total
                precondition(s.gain == 2 && !s.movePending && !s.closed && s.flush(now: 10).isEmpty)
            }
        }
        var legacy = stream(nil)
        for n in -128...128 where n != 0 {
            precondition(tick(&legacy, n, 2) == n * 12)
        }
        print("PASS: three wheel speeds, monotonic cadence, no momentum, legacy signed range unchanged")
    }

    static func clocks() {
        for epoch in [1.0, 100_000, 1_000_000, 10_000_000] {
            var s = stream()
            let burst = [0.0, 0.010, 0.020, 0.030, 0.040].map { tick(&s, 1, epoch + $0) }
            precondition(burst == [32, 56, 80, 104, 120])
            precondition(tick(&s, -1, epoch + 0.050) == -32)
            precondition(tick(&s, -1, epoch + 0.060) == -56)
            precondition(tick(&s, -1, epoch + 0.220) == -32)
            precondition(tick(&s, -1, epoch + 0.220) == -32)
            precondition(tick(&s, -1, epoch + 0.221) == -32)
        }
        var s = stream()
        for t in [0, .nan, .infinity, 3, 1.12, 1.11, 1.13] as [Double] {
            precondition(tick(&s, 1, t, delivered: 2) == 32)
        }
        precondition(tick(&s, 2, 1.15, delivered: 2) == 56 + 80)
        precondition(tick(&s, 2, 1.17, delivered: 2) == 104 + 120)
        precondition(tick(&s, -2, 1.18, delivered: 2) == -64)
        for n in [-128, 128] {
            var fast = stream(1.25)
            for i in 0...5 { _ = tick(&fast, n.signum(), 1 + Double(i) * 0.010) }
            precondition(tick(&fast, n, 1.06) == n.signum() * 5560)
        }
        print("PASS: pauses, immediate reversals, bunched and invalid clocks, multi-count packets and bounds")
    }

    static func combined() {
        for factor: CGFloat in [0.75, 1, 1.25] {
            for count in [2, 3, 4] {
                for sign in [-1, 1] {
                    for ms in [10, 15, 21, 30, 36] {
                        var single = stream(factor), combined = stream(factor)
                        precondition(tick(&single, sign, 1) == tick(&combined, sign, 1))
                        for group in 0..<6 {
                            let base = group * count
                            let sum = (1...count).reduce(0) { sum, j in
                                sum + tick(&single, sign, 1 + Double(ms * (base + j)) / 1000)
                            }
                            let burst = tick(&combined, sign * count, 1 + Double(ms * (base + count)) / 1000)
                            precondition(sum == burst)
                        }
                    }
                }
            }
        }
        print("PASS: 540 combined reports with 2–4 equally spaced counts match individual steps")
    }

    static func ordering() {
        for flag: NSEvent.ModifierFlags in [.control, .command, .option] {
            var s = stream(flags: flag)
            for i in 1...8 { precondition(tick(&s, 1, 1 + Double(i) / 100) == 12) }
            func change(_ flags: NSEvent.ModifierFlags, _ time: Double) {
                let e = NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: flags, timestamp: time,
                    windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                    isARepeat: false, keyCode: 55)!
                precondition(s.handle(e, now: time) == [.desktop(.modifiers(flags.desktopBits))])
            }
            change([], 1.09)
            for (i, expected) in [32, 56, 80, 104, 120].enumerated() {
                precondition(tick(&s, 1, 1.1 + Double(i) / 100) == expected)
            }
            change(flag, 1.15)
            precondition(tick(&s, 1, 1.16) == 12)
            change([], 1.17)
            precondition(tick(&s, 1, 1.18) == 32)
        }
        var shifted = stream(flags: .shift)
        precondition(tick(&shifted, 1, 1.01) == 32 && tick(&shifted, 1, 1.02) == 56)
        for side in [DesktopSide.left, .right] {
            let sign = side == .left ? -1 : 1
            var s = stream(side: side)
            let output = s.handleM240(dx: sign, dy: 0, buttons: 1, wheel: 1, now: 1.001)
            precondition(output == [.desktop(.move(sign < 0 ? 1417 : 22, 450)),
                                    .desktop(.button(0, true, 1)), .desktop(.scroll(32, 0))])
            precondition(s.handleM240(dx: 0, dy: 0, buttons: 0, wheel: -1, now: 1.002) ==
                         [.desktop(.button(0, false, 1)), .desktop(.scroll(-32, 0))])
            let returning = s.handleM240(dx: -sign * 15, dy: 0, buttons: 0, wheel: -1, now: 1.012)
            precondition(returning == [.desktop(.move(sign < 0 ? 1439 : 0, 450)), .desktop(.scroll(-56, 0)), .leave])
            precondition(s.returnOverflow == 8 && s.edgeFrame == nil && s.closed)
            precondition(s.handleM240(dx: 0, dy: 0, buttons: 0, wheel: 1, now: 1.013).isEmpty)
        }
        // A precision scroll and an ordinary wheel keep their AppKit units.
        for units in [CGScrollEventUnit.pixel, .line] {
            let e = CGEvent(scrollWheelEvent2Source: nil, units: units, wheelCount: 2, wheel1: -3, wheel2: 2, wheel3: 0)!
            let event = NSEvent(cgEvent: e)!
            var normal = stream(nil), adaptive = stream()
            let expected = normal.handle(event, now: 1.1)
            precondition(!expected.isEmpty && adaptive.handle(event, now: 1.1) == expected)
        }
        print("PASS: shortcuts, drag release, wheel before leave, 8-point return, unchanged ordinary and precise scrolling")
    }

    static func replay() {
        var seed: UInt64 = 11628
        func next(_ limit: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int(seed >> 32) % limit
        }
        for i in 0..<4096 {
            let factor: CGFloat = [0.75, 1, 1.25][i % 3]
            var direct = stream(factor), batched = stream(factor, motion: false)
            var reverse = stream(factor, side: .right)
            var time = 1.0, delivered = 1.0
            for j in 0..<64 {
                time += Double(next(30)) / 1000
                if j % 8 == 0 { delivered = time + 0.210 }
                let count = (next(5) == 0 ? -1 : 1) * (1 + next(3))
                let value = tick(&direct, count, time)
                precondition(value.signum() == count.signum() && abs(value) <= 150 * abs(count))
                precondition(tick(&batched, count, time, delivered: delivered) == value)
                precondition(tick(&reverse, -count, time) == -value)
            }
        }
        print("PASS: 4096 wheel strokes, 262144 reports, eight-report batching, pointer speed independence and sign symmetry")
    }

    static func main() {
        cadence()
        clocks()
        combined()
        ordering()
        replay()
    }
}
