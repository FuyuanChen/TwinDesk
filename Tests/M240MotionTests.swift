// Synthetic counts only. No event injection, HID access or wall-clock waits.
import AppKit

@main struct M240MotionTests {
    static let cold = M240SpeedProfile()
    static func stream(_ gain: CGFloat, _ profile: M240SpeedProfile? = cold,
                       side: DesktopSide = .right, inset: CGFloat = 5000) -> DesktopStream {
        var s = DesktopStream(size: CGSize(width: 10001, height: 10001), verticalFraction: 0.5,
                              now: 1, side: side, entry: .edge(overflow: inset, remainingY: 0, gain: gain))
        if let profile { s.followSpeed(profile) }
        _ = s.begin([])
        return s
    }

    static func point(_ frame: Frame) -> CGPoint {
        guard case .desktop(.move(let x, let y)) = frame else { fatalError("expected position") }
        return CGPoint(x: Int(x), y: Int(y))
    }

    static func learning() -> M240SpeedProfile {
        var p = cold
        for bad in [Double.infinity, -.infinity, .nan, -1, 0, 39, 32001] { p.observe(speed: bad, gain: 1) }
        for bad in [CGFloat.infinity, -.infinity, .nan, -1, 0.49, 2.51] { p.observe(speed: 125, gain: bad) }
        p.observe(speed: 125, gain: 2.5)
        p.observe(speed: 125, gain: 0.75)
        p.observe(speed: 125, gain: 0.75)
        precondition(p.learned == 0 && p.gain(at: 125) == 1)
        p.observe(speed: 125, gain: 0.75)
        precondition(p.learned == 1 && p.gain(at: 125) == 0.75)
        for _ in 0..<3 {
            p.observe(speed: 1000, gain: 1.25)
            p.observe(speed: 2000, gain: 2)
        }
        precondition(p.learned == 3 && p.gain(at: 1000) == 1.25 && p.gain(at: 1500) == 1.625)
        precondition(p.gain(at: 8000) == 2)
        var slow = cold
        for _ in 0..<3 {
            slow.observe(speed: 125, gain: 0.75)
            slow.observe(speed: 375, gain: 0.9)
        }
        precondition(slow.learned == 2 && slow.gain(at: 2000) == 1.5)
        var adjacent = cold
        for _ in 0..<3 {
            adjacent.observe(speed: 1099, gain: 1)
            adjacent.observe(speed: 1100, gain: 2)
        }
        precondition(adjacent.learned == 1 && abs(adjacent.gain(at: 1100) - adjacent.gain(at: 1099)) < 0.002)
        func endGain(_ speed: Double, _ gain: CGFloat, at test: Double) -> CGFloat {
            var curve = cold
            for _ in 0..<3 { curve.observe(speed: speed, gain: gain) }
            return curve.gain(at: test)
        }
        precondition(abs(endGain(1099, 0.9, at: 2000) - endGain(1101, 0.9, at: 2000)) < 0.002)
        precondition(abs(endGain(224, 1.5, at: 125) - endGain(226, 1.5, at: 125)) < 0.004)
        let saved = p
        for _ in 0..<3 { p.observe(speed: 5000, gain: 0.55) }
        precondition(p.learned == 3 && p.gain(at: 5000) == 2)
        for _ in 0..<5 { p.observe(speed: 125, gain: 1) }
        precondition(p.gain(at: 125) == 1 && saved.gain(at: 125) == 0.75)
        for curve in [p, saved, cold] {
            var prior: CGFloat = 0
            for speed in 0...32_000 {
                let g = curve.gain(at: Double(speed))
                precondition(g >= prior && (0.5...2.5).contains(g))
                prior = g
            }
        }
        print("PASS: speed bands reject inconsistent or invalid samples, learn medians and age out, monotone curves")
        return saved
    }

    static func firstApproach(_ learned: M240SpeedProfile) {
        for (count, ratio) in [(1, 0.75), (8, 1.25), (16, 2.0)] {
            let sample = (speed: Double(count * 125), gain: CGFloat(ratio))
            var history = cold
            for n in 1...3 {
                history.observe(speed: sample.speed, gain: sample.gain)
                let stroke = history.forStroke(sample)
                precondition(stroke.learned == (n == 3 ? 1 : 0))
                precondition(stroke.gain(at: sample.speed) == sample.gain)
                if n < 3 {
                    precondition(history.forStroke(nil).gain(at: sample.speed) == cold.gain(at: sample.speed))
                }
                var s = stream(count == 1 ? 1 : sample.gain, stroke)
                for i in 1...32 {
                    _ = s.handleM240(dx: count, dy: 0, buttons: 0, wheel: 0, now: 1 + Double(i) * 0.008)
                    if i > 4 { precondition(s.gain == sample.gain) }
                }
            }
        }
        var conflict = cold
        conflict.observe(speed: 125, gain: 0.75)
        conflict.observe(speed: 125, gain: 1.5)
        precondition(conflict.forStroke((125, 1.5)).gain(at: 125) == cold.gain(at: 125))
        precondition(conflict.forStroke((.nan, 1.5)).gain(at: 125) == cold.gain(at: 125))
        var border = cold
        border.observe(speed: 1099, gain: 1)
        border.observe(speed: 1100, gain: 1.6)
        precondition(border.forStroke((1100, 1.6)).gain(at: 1100) == cold.gain(at: 1100))
        var extreme = cold
        extreme.observe(speed: 125, gain: 2.5)
        precondition(extreme.forStroke((125, 2.5)).gain(at: 125) == cold.gain(at: 125))
        for gain: CGFloat in [2, 2.000001, 2.249999, 2.25] {
            var edge = cold
            edge.observe(speed: 2000, gain: gain)
            let expected: CGFloat = gain < 2.1 ? 2 : 1.5
            precondition(abs(edge.forStroke((2000, gain)).gain(at: 2000) - expected) < 0.00001)
        }
        var warm = learned
        warm.observe(speed: 2000, gain: 0.75)
        precondition(warm.forStroke((2000, 0.75)).gain(at: 2000) == 2)
        print("PASS: first approach affects only its own stroke, three-sample learning and conflicting samples")
    }

    static func precision(_ profile: M240SpeedProfile) {
        for entry: CGFloat in [0.5, 1, 1.5, 2, 2.5] {
            for mode in [nil, cold, profile] {
                var s = stream(entry, mode)
                var trace = [CGFloat]()
                var x: CGFloat = 5000
                for i in 1...120 {
                    let t = 1 + Double(i) * 0.008
                    let frames = s.handleM240(dx: 1, dy: 0, buttons: 0, wheel: 0, now: t)
                    if i <= 2 { precondition(s.gain == entry) }
                    precondition(frames.count <= 1 && !s.movePending)
                    if let frame = frames.first { x = point(frame).x }
                    trace.append(x)
                }
                let expected = mode?.gain(at: 125) ?? entry
                precondition(s.gain == expected && trace[119] - trace[19] == 100 * expected)
                for i in 20..<120 {
                    precondition(trace[i] >= trace[i-1])
                    if expected == 1 { precondition(trace[i] - trace[i-1] == 1) }
                }
                precondition(s.flush(now: 3).isEmpty)
                precondition(s.handleM240(dx: 0, dy: 0, buttons: 0, wheel: 0, now: 4).isEmpty && s.gain == expected)
            }
        }
        print("PASS: 5 entry gains, final 100 slow counts after 20 warmup reports, fixed 50/100/150/200/250 pt, adaptive cold 100 each, learned 75 each")
    }

    static func tempo(_ profile: M240SpeedProfile) {
        for hz in [62.5, 125, 250, 500, 1000] {
            var s = stream(1, profile)
            let dx = Int(2000 / hz)
            for i in 1...Int(hz * 0.25) {
                _ = s.handleM240(dx: dx, dy: 0, buttons: 0, wheel: 0, now: 1 + Double(i) / hz)
            }
            precondition(s.gain == 2 && !s.closed, "hz=\(hz), gain=\(s.gain), closed=\(s.closed)")
            _ = s.flush(now: 2)
            precondition(s.flush(now: 9).isEmpty)
            _ = s.handleM240(dx: -1, dy: 0, buttons: 0, wheel: 0, now: 10)
            precondition(s.gain == 0.75)
        }
        var s = stream(1, profile)
        for i in 1...40 {
            let dx = i <= 20 ? 16 : 1
            let previous = s.gain
            let t = 1 + Double(i) * 0.008
            let frames = s.handleM240(dx: dx, dy: 0, buttons: 0, wheel: 0, now: t)
            if i == 21 { precondition(s.gain == 1.25) }
            else if i == 22 { precondition(s.gain == 0.75) }
            else { precondition(abs(s.gain - previous) <= 0.144001) }
            if i <= 20 { precondition(s.gain >= previous && frames.count == 1) }
            if i == 20 { precondition(s.gain == 2) }
            if i > 20 { precondition(s.gain <= previous) }
        }
        precondition(abs(s.gain - 0.75) < 0.001)
        for (dx, dy) in [(2, 0), (2, 1), (0, 3), (-3, 0)] {
            var restart = stream(2, profile)
            for i in 1...4 {
                _ = restart.handleM240(dx: 16, dy: 0, buttons: 0, wheel: 0, now: 1 + Double(i) * 0.008)
            }
            precondition(restart.gain == 2)
            for i in 1...6 {
                _ = restart.handleM240(dx: dx, dy: dy, buttons: 0, wheel: 0, now: 2 + Double(i) * 0.1)
                precondition((0.75...0.77).contains(restart.gain))
            }
        }
        var diagonal = stream(1, profile)
        var straight = diagonal
        for i in 1...30 {
            let t = 1 + Double(i) * 0.005
            _ = diagonal.handleM240(dx: -3, dy: 4, buttons: 0, wheel: 0, now: t)
            _ = straight.handleM240(dx: 5, dy: 0, buttons: 0, wheel: 0, now: t)
            precondition(diagonal.gain == straight.gain)
        }
        precondition(abs(straight.gain - 1.25) < 1e-10)
        print("PASS: 62.5 to 1000 Hz, rapid acceleration and braking, no movement at rest, first fine correction, diagonal symmetry")
    }

    static func fineReversal(_ profile: M240SpeedProfile) {
        var ramp = stream(profile.gain(at: 250), profile)
        for (i, dx) in (Array(repeating: 2, count: 12) + [4, 8, 12, 16, 16, 16, 16]).enumerated() {
            let prior = ramp.gain
            _ = ramp.handleM240(dx: dx, dy: 0, buttons: 0, wheel: 0, now: 1 + Double(i + 1) * 0.008)
            precondition(ramp.gain >= prior && ramp.gain - prior <= 0.288001)
            if dx == 16 && i > 15 { precondition(ramp.gain - prior <= 0.144001) }
        }
        precondition((1.9...2).contains(ramp.gain))
        for sign in [-1, 1] {
            for size in [1, 2] {
                for axis in [(sign * size, 0), (0, sign * size), (sign * size, -sign * size)] {
                    var s = stream(2, profile)
                    for i in 1...24 {
                        _ = s.handleM240(dx: 16, dy: 0, buttons: 0, wheel: 0, now: 1 + Double(i) * 0.008)
                    }
                    let length = hypot(Double(axis.0), Double(axis.1))
                    let target = profile.gain(at: (length * 12500).rounded() / 100)
                    var extra: CGFloat = 0
                    for i in 25...28 {
                        _ = s.handleM240(dx: axis.0, dy: axis.1, buttons: 0, wheel: 0, now: 1 + Double(i) * 0.008)
                        extra += abs(s.gain - target) * length
                    }
                    precondition(extra < 1.25 && abs(s.gain - target) < 1e-8)
                    _ = s.handleM240(dx: 16 * sign, dy: 0, buttons: 0, wheel: 0, now: 1.232)
                    precondition(s.gain >= target + 0.74 && s.gain <= 2)
                }
            }
        }
        print("PASS: horizontal, vertical and diagonal fine corrections after a sweep, then immediate reacceleration")
    }

    static func idleBoundary(_ profile: M240SpeedProfile) {
        // All callbacks can be queued before the first IPC drain. The
        // inactivity clock starts at entry or the last *motion* callback.
        var failures = [Int: Int]()
        for start in [0.25, 1.0, 1234.567, 86_400, 1_000_000, 10_000_000, 100_000_000] {
            for side in [DesktopSide.left, .right] {
                let sign = side == .left ? -1 : 1
                for p in [cold, profile] {
                    for prior in [0, 1, 3] {
                        for gap in [0.07999, 0.080, 0.08001] {
                            var s = DesktopStream(size: CGSize(width: 10001, height: 10001),
                                                  verticalFraction: 0.5, now: start, side: side,
                                                  entry: .edge(overflow: 2, remainingY: 0, gain: 2))
                            s.followSpeed(p)
                            _ = s.begin([])
                            let delivery = start + 0.160
                            for i in 0..<prior {
                                _ = s.handleM240(dx: sign * 16, dy: 0, buttons: 0, wheel: 0, now: delivery,
                                                 sampledAt: start + Double(i + 1) * 0.008)
                            }
                            let previous = start + Double(prior) * 0.008
                            let before = s.gain
                            _ = s.handleM240(dx: 0, dy: 0, buttons: 0, wheel: 1, now: delivery,
                                             sampledAt: previous + 0.060)
                            _ = s.handleM240(dx: -sign, dy: 1, buttons: 0, wheel: 0, now: delivery,
                                             sampledAt: start + (Double(prior) * 0.008 + gap))
                            let expected = gap >= 0.080 ? s.gain == p.gain(at: 0) :
                                (prior < 2 ? s.gain == before : s.gain >= before - 0.2)
                            if !expected || s.closed { failures[prior, default: 0] += 1 }
                        }
                    }
                }
            }
        }
        guard failures.isEmpty else {
            print("FAIL: idle boundary mismatch by preceding motion count: \(failures)")
            exit(1)
        }
        print("PASS: 252 queued fine reversals before, on and after 80 ms, including first and second reports at 7 uptimes")
    }

    static func restartCurve(_ profile: M240SpeedProfile) {
        for p in [cold, profile] {
            let low = p.gain(at: 0)
            for firstPacket in [true, false] {
                var previous = low
                for counts in 1...16 {
                    var s = stream(2, p)
                    if !firstPacket {
                        _ = s.handleM240(dx: 16, dy: 0, buttons: 0, wheel: 0, now: 1.008)
                    }
                    _ = s.handleM240(dx: -counts, dy: 0, buttons: 0, wheel: 0, now: 1.120)
                    precondition(s.gain >= previous && s.gain <= 2)
                    if counts <= 2 { precondition(s.gain == low) }
                    if counts == 9 { precondition(s.gain == (low + 2) / 2) }
                    if counts == 16 { precondition(s.gain == 2) }
                    previous = s.gain
                }
            }
            for side in [DesktopSide.left, .right] {
                let sign = side == .left ? -1 : 1
                var reversal = stream(2, p, side: side, inset: 2)
                // A callback queued before stream creation must still
                // cross by 8 points even if the main queue drains late.
                let frames = reversal.handleM240(dx: -5 * sign, dy: 0, buttons: 0, wheel: 0,
                                                 now: 1.150, sampledAt: 0.999)
                precondition(frames == [.leave] && reversal.returnOverflow == 8 && reversal.gain == 2)
                var queued = stream(2, p, side: side)
                for stamp in [0.999, 1.007, 1.01499] {
                    _ = queued.handleM240(dx: sign, dy: 0, buttons: 0, wheel: 0, now: 1.150, sampledAt: stamp)
                    precondition(queued.gain == 2)
                }
                _ = queued.handleM240(dx: -sign, dy: 0, buttons: 0, wheel: 0, now: 1.150, sampledAt: 1.09499)
                precondition(queued.gain == low)
            }
            for invalid in [Double.nan, .infinity, -.infinity, -1] {
                var motion = M240Motion(p, entryTime: invalid)
                precondition(motion.scale(dx: 1, dy: 0, at: 1, current: 2) == 2)
                precondition(motion.scale(dx: 1, dy: 0, at: invalid, current: 2) == 2)
                precondition(motion.scale(dx: 1, dy: 0, at: 1.080, current: 2) == low)
            }
        }
        print("PASS: idle restart curves, queued pre-entry callbacks, both immediate reversals and invalid clocks")
    }

    static func bluetooth(_ profile: M240SpeedProfile) {
        for p in [cold, profile] {
            var spaced = stream(1, p)
            for i in 1...100 {
                let t = 1 + Double(i * 49 + (i.isMultiple(of: 2) ? 0 : 17)) / 2000
                _ = spaced.handleM240(dx: 24, dy: 0, buttons: 0, wheel: 0, now: t)
                if i > 40 { precondition(abs(spaced.gain - p.gain(at: 979.59)) < 1e-8) }
            }
            var resumed = stream(p.gain(at: 0), p)
            for i in 1...2 {
                _ = resumed.handleM240(dx: 16, dy: 0, buttons: 0, wheel: 0, now: 2 + Double(i) * 0.008)
                let expected = p.gain(at: 0) + (i == 1 ? 0 : min(0.75, p.gain(at: 2000) - p.gain(at: 0)))
                precondition(abs(resumed.gain - expected) < 1e-8)
            }
            for ms in [15, 16] {
                for late in [0, 1, 2, 4, 8] {
                    var s = stream(1, p)
                    for i in 1...120 {
                        let t = 1 + Double(i * ms + (i.isMultiple(of: 2) ? 0 : late)) / 1000
                        _ = s.handleM240(dx: ms, dy: 0, buttons: 0, wheel: 0, now: t)
                        if i > 40 { precondition(abs(s.gain - p.gain(at: 1000)) < 0.00001) }
                    }
                    precondition(!s.closed)
                }
            }
            for count in 2...4 {
                var paired = stream(1, p)
                for i in 1...120 {
                    let t = 1 + Double(i * count) * 0.008
                    for _ in 0..<count {
                        _ = paired.handleM240(dx: 8, dy: 0, buttons: 0, wheel: 0, now: t, sampledAt: t)
                    }
                    if i > 40 { precondition(abs(paired.gain - p.gain(at: 1000)) < 0.00001) }
                }
                precondition(!paired.closed)
            }
        }
        print("PASS: 20 alternating 15 and 16 ms cadence strokes plus six equal-clock traces, cold and learned gains")
    }

    static func jitter() {
        for dx in [1, 4, 8, 12, 16] {
            let ideal = cold.gain(at: Double(dx * 125))
            for late in [0, 1, 2, 3, 5, 7] {
                var s = stream(1)
                for i in 1...160 {
                    // Alternate early and late callbacks, preserving counts
                    // and the average cadence of the simulated sensor.
                    let t = 1 + Double(i * 8 + (i.isMultiple(of: 2) ? 0 : late)) / 1000
                    _ = s.handleM240(dx: dx, dy: 0, buttons: 0, wheel: 0, now: t)
                    if i > 40 { precondition(abs(s.gain - ideal) < 0.00001) }
                }
                precondition(!s.closed)
            }
        }
        print("PASS: 30 uniform strokes, alternating callback intervals from 1/15 to 8/8 ms, gain error below 0.00001 after warmup")
    }

    static func timing() {
        var s = stream(1)
        _ = s.handleM240(dx: 1, dy: 0, buttons: 0, wheel: 0, now: 1.001)
        precondition(s.pendingDelay(now: 1.001) == nil)
        _ = s.handleM240(dx: 1, dy: 0, buttons: 0, wheel: 0, now: 1.004)
        precondition(abs(s.pendingDelay(now: 1.004)! - 0.001) < 1e-9)
        precondition(s.pendingDelay(now: 1.006) == 0)
        precondition(s.flush(now: 1.006) == [.desktop(.move(5002, 5000))])
        precondition(s.pendingDelay(now: 1.006) == nil)
        for (i, stamp) in [1.004, 1.003, 0, .nan, .infinity].enumerated() {
            let t = 1.012 + Double(i) / 100
            let f = s.handleM240(dx: 1, dy: -1, buttons: 0, wheel: 0, now: t, sampledAt: stamp)
            precondition(f == [.desktop(.move(UInt16(5003 + i), UInt16(4999 - i)))] && s.gain == 1)
        }
        precondition(s.handleM240(dx: 2048, dy: 0, buttons: 0, wheel: 0, now: 2).isEmpty && s.gain == 1)
        var drag = stream(1)
        var events = [Frame]()
        for i in 1...30 {
            let mask: UInt8 = i == 30 ? 0 : 1
            events += drag.handleM240(dx: 16, dy: 0, buttons: mask, wheel: i == 30 ? 1 : 0,
                                      now: 2, sampledAt: 1 + Double(i) * 0.008)
        }
        precondition(events.count == 5 && events[0] == .desktop(.move(5016, 5000)) && events[1] == .desktop(.button(0, true, 1)))
        precondition(point(events[2]).x > 5480 && events[3] == .desktop(.button(0, false, 1)))
        guard case .desktop(.scroll) = events[4] else { fatalError("lost scroll") }
        precondition(!drag.movePending && drag.gain == 1.5)
        print("PASS: burst tail due 1 ms after arrival at 3 ms, invalid clocks, button order, drag and scroll flush")
    }

    static func trajectories(_ profile: M240SpeedProfile) {
        var seed: UInt64 = 11325003
        func next(_ n: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int(seed >> 32) % n
        }
        for run in 0..<4096 {
            let side: DesktopSide = run.isMultiple(of: 2) ? .left : .right
            let gain = CGFloat(8 + next(33)) / 16
            var s = stream(gain, run.isMultiple(of: 3) ? cold : profile, side: side)
            var batched = s
            var x: CGFloat = 5000, y: CGFloat = 5000
            var t = 1.0
            var final: Frame?
            for i in 1...80 {
                let dx = next(35) - 17, dy = next(31) - 15
                t += Double(6 + next(5)) / 1000
                let f = s.handleM240(dx: dx, dy: dy, buttons: 0, wheel: 0, now: t, sampledAt: t)
                let batchTime = 1 + Double((i + 9) / 10) * 0.1
                if let out = batched.handleM240(dx: dx, dy: dy, buttons: 0, wheel: 0, now: batchTime, sampledAt: t).last {
                    final = out
                }
                precondition(s.gain == batched.gain)
                let old = CGPoint(x: x.rounded(), y: y.rounded())
                x += CGFloat(dx) * s.gain
                y += CGFloat(dy) * s.gain
                let target = CGPoint(x: x.rounded(), y: y.rounded())
                precondition(f.count == (target == old ? 0 : 1))
                if let frame = f.first { precondition(point(frame) == target) }
                if i.isMultiple(of: 10) {
                    if let flushed = batched.flush(now: batchTime).last { final = flushed }
                    if let final { precondition(point(final) == target) }
                    else { precondition(target == CGPoint(x: 5000, y: 5000)) }
                }
            }
            precondition(!batched.closed && !batched.movePending && !s.closed)
        }
        print("PASS: 4096 seeded paths, 327680 reports, identical gains and positions at every 10-report delivery boundary")
    }

    static func returns() {
        for side in [DesktopSide.left, .right] {
            let sign = side == .left ? -1 : 1
            var s = stream(1, cold, side: side, inset: 2)
            // Change gain with a purely vertical stroke. B consumes 2 of
            // the next 12 horizontal points, including only its part of Y.
            for i in 1...12 {
                _ = s.handleM240(dx: 0, dy: 16, buttons: 0, wheel: 0, now: 1 + Double(i) * 0.008)
            }
            precondition(s.gain == 1.5)
            let prior = s.verticalFraction * 10000
            let f = s.handleM240(dx: -8 * sign, dy: 16, buttons: 0, wheel: 0, now: 1.104)
            let rect = CGRect(x: -1920, y: -99, width: 1920, height: 8001)
            let p = s.returnPoint(on: CaptureScreen(id: 2, frame: rect, bounds: rect))
            precondition(f == [.leave] && s.closed && s.returnOverflow == 10 && s.gain == 1.5)
            precondition(p.x == (sign < 0 ? -1910 : -11) && abs(p.y - (-99 + (prior + 4) * 0.8 + 20)) < 1e-8)
        }
        print("PASS: both return directions, changed gain, exact X and scaled diagonal Y remainder")
    }

    static func main() {
        let p = learning()
        firstApproach(p)
        precision(p)
        tempo(p)
        fineReversal(p)
        timing()
        jitter()
        bluetooth(p)
        trajectories(p)
        returns()
        idleBoundary(p)
        restartCurve(p)
    }
}
