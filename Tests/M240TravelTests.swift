// Pure, deterministic cursor / HID timelines. Never touches a device, installs
// an event tap, starts a worker or posts input to the system.
import AppKit

@main
struct M240TravelTests {
    struct Rig {
        let side: DesktopSide
        let screen: CaptureScreen
        let size: CGSize
        var sign: Int { side == .left ? -1 : 1 }

        init(_ side: DesktopSide, source: CGSize = CGSize(width: 1920, height: 1081),
             target: CGSize = CGSize(width: 1440, height: 901)) {
            self.side = side
            size = target
            let x = side == .left ? -source.width : 1512
            screen = CaptureScreen(id: 7, frame: CGRect(origin: CGPoint(x: x, y: 75), size: source),
                                   bounds: CGRect(origin: CGPoint(x: x, y: 907 - source.height), size: source))
        }

        func point(_ distance: CGFloat, _ y: CGFloat) -> CGPoint {
            let edge = side == .left ? screen.frame.minX : screen.frame.maxX - 1
            // The observed system point is clipped on both axes even
            // when the shared HID report still carries the uncut delta.
            let clippedY = min(screen.frame.height - 1, max(0, y))
            return CGPoint(x: edge - CGFloat(sign) * distance, y: screen.frame.maxY - clippedY)
        }

        func history(_ ticks: [(Double, CGFloat, CGFloat)]) -> M240Travel {
            var history = M240Travel()
            for (stamp, distance, y) in ticks {
                history.observe(point(distance, y), side: side, screens: [screen], buttons: 0, time: stamp)
            }
            return history
        }

        func sample(_ stamp: Double, _ outward: Int, _ down: Int = 0, buttons: UInt8 = 0,
                    wheel: Int = 0, op: M240Packet.Op = .sample) -> M240Packet {
            let report = M240Report(dx: sign * outward, dy: down, buttons: buttons, wheel: wheel)
            let packet = M240Packet(op, 17, report, stamp: stamp)
            let decoded = M240Packet(packet.bytes)!
            precondition(decoded.stamp == stamp && decoded.report == report && decoded.serial == 17)
            return decoded
        }

        func frame(_ depth: CGFloat, _ y: CGFloat) -> Frame {
            let x = side == .left ? size.width - 1 - depth : depth
            let wireX = UInt16(min(size.width - 1, max(0, x)).rounded())
            let wireY = UInt16(min(size.height - 1, max(0, y)).rounded())
            return .desktop(.move(wireX, wireY))
        }

        @discardableResult
        func first(_ landing: M240Travel.Landing, _ depth: CGFloat, _ y: CGFloat,
                   trace: Int = -1, line: UInt = #line) -> DesktopStream {
            var stream = DesktopStream(size: size, verticalFraction: landing.fraction, now: 1,
                                       side: side, entry: landing.entry)
            let sent = stream.begin([])
            precondition(sent == [frame(depth, y)] && Frame(sent[0].data) == sent[0],
                         "wrong first frame at line \(line), trace \(trace)")
            precondition(stream.flush(now: 1.001).isEmpty && !stream.movePending)
            return stream
        }
    }

    static func split(_ rig: Rig) {
        // The first 10 counts end at the last inside sample (the anchor).
        // Only the next report can contribute to the first B frame.
        let history = rig.history([(0.100, 12, 540), (0.108, 2, 540), (0.116, 0, 540)])
        for step in [2, 3, 10, 1024, 2047] {
            let samples = [rig.sample(0.100, 24), rig.sample(0.108, 10), rig.sample(0.112, step)]
            let landing = history.resolve(side: rig.side, on: rig.screen, at: rig.point(0, 540),
                                          samples: samples, now: 0.120)
            let depth = CGFloat(step - 2)
            precondition(landing.measured && landing.gain == 1 && landing.overflow == depth)
            precondition(landing.fraction == 0.5 && landing.remainingY == 0)
            var stream = rig.first(landing, depth, 450)
            if step == 10 {
                precondition(stream.handleM240(dx: -rig.sign * 6, dy: 0, buttons: 0, wheel: 0,
                                               now: 1.002) == [rig.frame(2, 450)])
                precondition(stream.handleM240(dx: -rig.sign * 10, dy: 0, buttons: 0, wheel: 0,
                                               now: 1.003) == [.leave])
                precondition(stream.returnOverflow == 8)
                precondition(stream.returnPoint(on: rig.screen).x == rig.point(8, 540).x)
            }
        }
        for direction in [-1, 1] {
            // The last inside point is 5 pt from the seam. The next 3 pt
            // stay on A, then 2/10 of a diagonal lands exactly at mid-height.
            let d = CGFloat(direction)
            let history = rig.history([(0.108, 5, 540 - 13 * d), (0.116, 0, 540 + 40 * d)])
            let samples = [rig.sample(0.109, 3, 3 * direction), rig.sample(0.112, 10, 50 * direction),
                           rig.sample(0.117, 0, -5 * direction), rig.sample(0.118, 7, 2 * direction)]
            let landing = history.resolve(side: rig.side, on: rig.screen, at: rig.point(0, 540 + 37 * d),
                                          samples: samples, now: 0.120)
            precondition(landing.measured && landing.fraction == 0.5 && landing.overflow == 15)
            precondition(landing.remainingY == 37 * d && landing.gain == 1)
            var stream = rig.first(landing, 15, 450 + 37 * d)
            precondition(stream.handleM240(dx: rig.sign, dy: -direction, buttons: 0, wheel: 0,
                                           now: 1.002) == [rig.frame(16, 450 + 36 * d)])
        }
        print("PASS: M240 \(rig.side) anchored 2+8 both ways, exact/one/fast, diagonal and queued shared motion")
    }

    static func rejectsAmbiguity(_ rig: Rig) {
        let history = rig.history([(0.100, 2, 270), (0.108, 0, 270)])
        let crossing = rig.sample(0.104, 10)
        func reject(_ packets: [M240Packet], _ h: M240Travel = history, now: Double = 0.110,
                    line: UInt = #line) {
            let landing = h.resolve(side: rig.side, on: rig.screen, at: rig.point(0, 270),
                                    samples: packets, now: now)
            precondition(!landing.measured && landing.overflow == 0 && landing.remainingY == 0 &&
                         landing.gain == 1 && landing.fraction == 0.25, "unsafe replay at line \(line)")
            precondition(landing.calibration == nil)
            rig.first(landing, 0, 225)
        }
        reject([])
        reject([rig.sample(0.100, 10)]) // Already accounted for by the anchor.
        reject([rig.sample(0.104, 1)])  // Too short to explain reaching the edge.
        reject([rig.sample(0.101, -2), crossing])
        reject([crossing, rig.sample(0.106, -3)]) // Direction changed before the exclusive grant.
        reject([crossing, crossing])
        reject([crossing, M240Packet(.sample, 18, crossing.report, stamp: 0.106)])
        let push = M240Travel(returnedAt: 0.103)
        reject([crossing, crossing], push)
        reject([rig.sample(0.102, 10)], push)
        let fromSeam = push.resolve(side: rig.side, on: rig.screen, at: rig.point(0, 274),
                                    samples: [rig.sample(0.104, 10, 4)], now: 0.110)
        precondition(fromSeam.measured && fromSeam.overflow == 10 && fromSeam.remainingY == 4)
        rig.first(fromSeam, 10, 229)
        reject([crossing, rig.sample(0.104, 2)])
        reject([crossing, rig.sample(0.102, 2)])
        reject([crossing, rig.sample(0.111, 2)])
        reject([rig.sample(0.104, 10, buttons: 1)])
        reject([rig.sample(0.104, 10, wheel: -1)])
        reject([rig.sample(0.104, 10, op: .motion)])
        reject([crossing], now: 0.105) // Resolution predates the last cursor poll.
        reject([crossing], now: 0.210)
        reject([crossing], rig.history([(0.100, 2, 270), (0.126, 0, 270)]))
        reject([crossing], rig.history([(0.100, 2, 270), (0.100, 0, 270)]))
        reject([crossing], rig.history([(0.100, 2, 270), (0.108, 1, 270)]))
        reject([crossing], rig.history([(0.108, 0, 270)]))
        let burst = (1...33).map { rig.sample(0.100 + Double($0) / 4_000, 2) }
        reject(burst)
        var drag = history
        drag.observe(rig.point(0, 270), side: rig.side, screens: [rig.screen], buttons: 1, time: 0.109)
        reject([crossing], drag)
        let other = CaptureScreen(id: 8, frame: rig.screen.frame, bounds: rig.screen.bounds)
        var switched = rig.history([(0.100, 2, 270)])
        switched.observe(rig.point(0, 270), side: rig.side, screens: [other], buttons: 0, time: 0.108)
        reject([crossing], switched)
        var idle = history
        for i in 1...16 {
            idle.observe(rig.point(0, 270), side: rig.side, screens: [rig.screen], buttons: 0,
                         time: 0.108 + Double(i) / 1_000)
        }
        reject([crossing], idle, now: 0.130)
        print("PASS: M240 \(rig.side) no replay from duplicates, stale, reversed, malformed or mismatched timelines")
    }

    static func badCalibration(_ rig: Rig) {
        func oneToOne(_ history: M240Travel, _ pre: [M240Packet], line: UInt = #line) {
            let landing = history.resolve(side: rig.side, on: rig.screen, at: rig.point(0, 540),
                                          samples: pre + [rig.sample(0.112, 10)], now: 0.120)
            precondition(landing.measured && landing.gain == 1 && landing.overflow == 8,
                         "invalid gain at line \(line)")
            precondition(landing.calibration == nil)
            rig.first(landing, 8, 450)
        }
        let history = rig.history([(0.100, 22, 540), (0.108, 2, 540), (0.116, 0, 540)])
        oneToOne(history, [rig.sample(0.104, 4)]) // Excessive gain
        oneToOne(history, [rig.sample(0.104, 50)])
        oneToOne(history, [rig.sample(0.104, 10, 10)]) // Direction does not fit
        oneToOne(history, [rig.sample(0.103, -1), rig.sample(0.105, 11)])
        // The endpoints suggest gain 2, but all movement in the middle
        // of the gesture arrived before the first observed report.
        oneToOne(rig.history([(0.100, 22, 540), (0.104, 4, 540), (0.108, 2, 540), (0.116, 0, 540)]),
                 [rig.sample(0.106, 10)])
        print("PASS: M240 \(rig.side) rejects implausible and inconsistent acceleration estimates")
    }

    static func randomFirstFrames() {
        var seed: UInt64 = 0x1_1_1_23
        func random(_ top: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int(seed >> 32) % top
        }
        let gains: [CGFloat] = [0.5, 0.75, 1, 1.25, 1.5, 2, 2.5]
        var corrections = 0, wireChanges = 0
        for i in 0..<4096 {
            let a = 1 + random(2), b = 1 + random(2)
            let rig = Rig(i.isMultiple(of: 2) ? .left : .right,
                          source: CGSize(width: 3840 / a, height: 2160 / a),
                          target: CGSize(width: 3024 / b, height: 1964 / b))
            let gain = gains[random(gains.count)]
            let fraction = CGFloat(1 + random(3)) / 4
            let seam = fraction * (rig.screen.frame.height - 1)
            // Generate a known crossing point, then construct the prior
            // cursor polls backwards. Expected B position comes from the
            // unconsumed suffix and does not depend on the solver.
            let approach = 1 + random(6), before = 1 + random(15), after = random(96)
            let slope = random(5) - 2, initialY = random(17) - 8
            let distance = CGFloat(approach + before) * gain
            let y = seam - CGFloat(before * slope + initialY) * gain
            let ticks: [(Double, CGFloat, CGFloat)] = [
                (0.100, distance + 16 * gain, y - 4 * gain),
                (0.108, distance, y),
                (0.116, 0, seam + CGFloat(after * slope) * gain)
            ]
            var packets = [rig.sample(0.104, 16, 4), rig.sample(0.109, approach, initialY),
                           rig.sample(0.112, before + after, (before + after) * slope)]
            var depth = after, tailY = after * slope
            let bottom = rig.size.height - 1
            var orderedY = min(bottom, max(0, fraction * bottom + CGFloat(tailY) * gain))
            for j in 0..<random(5) {
                let x = random(16), dy = random(21) - 10
                packets.append(rig.sample(0.117 + Double(j) / 1_000, x, dy))
                depth += x
                tailY += dy
                orderedY = min(bottom, max(0, orderedY + CGFloat(dy) * gain))
            }
            let current = rig.point(0, seam + CGFloat(tailY) * gain)
            let landing = rig.history(ticks).resolve(side: rig.side, on: rig.screen,
                                                     at: current, samples: packets, now: 0.125)
            precondition(landing.measured && landing.gain == gain && landing.fraction == fraction,
                         "bad calibration or seam in trace \(i)")
            let expectedX = CGFloat(depth) * gain
            let rawY = fraction * (rig.size.height - 1) + CGFloat(tailY) * gain
            let expectedY = min(rig.size.height - 1, max(0, rawY))
            precondition(landing.overflow == expectedX && landing.remainingY == CGFloat(tailY) * gain)
            var stream = rig.first(landing, expectedX, expectedY, trace: i)
            let next = stream.handleM240(dx: 4 * rig.sign, dy: -2, buttons: 0, wheel: 0, now: 1.002)
            precondition(next == [rig.frame(expectedX + 4 * gain, expectedY - 2 * gain)],
                         "duplicate or dropped first exclusive move in trace \(i)")
            var ordered = DesktopStream(size: rig.size, verticalFraction: landing.fraction, now: 1,
                                        side: rig.side, entry: landing.entry(forHeight: rig.size.height))
            precondition(ordered.begin([]) == [rig.frame(expectedX, orderedY)], "wrong clipped Y in trace \(i)")
            let afterMove = ordered.handleM240(dx: 4 * rig.sign, dy: -2, buttons: 0, wheel: 0, now: 1.002)
            precondition(afterMove == [rig.frame(expectedX + 4 * gain, orderedY - 2 * gain)])
            if orderedY != expectedY { corrections += 1 }
            if rig.frame(expectedX, orderedY) != rig.frame(expectedX, expectedY) { wireChanges += 1 }
        }
        precondition(corrections >= wireChanges && wireChanges > 0)
        print("PASS: 4096 ordered approaches, \(corrections) corner reversals, \(wireChanges) corrected wire frames")
        print("PASS: 4096 seeded M240 shared histories to first wire frame and first exclusive report")
    }

    static func timing(_ rig: Rig) {
        let hist = rig.history([(0.100, 12, 540), (0.108, 2, 540), (0.116, 0, 540)])
        func solve(_ packets: [M240Packet]) -> M240Travel.Landing {
            hist.resolve(side: rig.side, on: rig.screen, at: rig.point(0, 540), samples: packets, now: 0.120)
        }
        for microseconds in -250...250 {
            let offset = Double(microseconds) / 1_000_000
            let time = 0.108 + offset
            for packets in [
                [rig.sample(0.10001, 10), rig.sample(time, 10), rig.sample(0.11599, 10)],
                [rig.sample(0.100 + offset, 10), rig.sample(0.104, 10), rig.sample(0.112, 10)],
                [rig.sample(0.104, 10), rig.sample(time, 85, 17), rig.sample(0.112, 10)]
            ] {
                let result = solve(packets)
                precondition(result.estimate == .uncertain && result.overflow == 8 && result.gain == 1)
                var stream = rig.first(result, 8, 450)
                precondition(stream.handleM240(dx: 10 * rig.sign, dy: 0, buttons: 0, wheel: 0,
                                                now: 1.002) == [rig.frame(18, 450)])
            }
            let intermediate = rig.history([(0.092, 82, 540), (0.100, 42, 540), (0.108, 2, 540), (0.116, 0, 540)])
            let multi = intermediate.resolve(side: rig.side, on: rig.screen, at: rig.point(0, 540),
                samples: [rig.sample(0.096, 10), rig.sample(0.100 + offset, 10), rig.sample(0.104, 20),
                          rig.sample(0.112, 10)], now: 0.120)
            precondition(multi.estimate == .calibrated && multi.gain == 2 && multi.overflow == 18)
            let confirmed = intermediate.resolve(side: rig.side, on: rig.screen, at: rig.point(0, 540),
                samples: [rig.sample(0.096, 20), rig.sample(0.104, 20), rig.sample(time, 10),
                          rig.sample(0.112, 10)], now: 0.120)
            precondition(confirmed.estimate == .uncertain && confirmed.gain == 2 && confirmed.overflow == 18)
            precondition(multi.calibration == nil && confirmed.calibration == nil)
            let turn = solve([rig.sample(0.104, 10), rig.sample(time, -1), rig.sample(0.112, 10)])
            precondition(turn.estimate == .reversed && !turn.measured)
            let uncertain = solve([rig.sample(0.104, 10), rig.sample(time, 10)])
            precondition(!uncertain.measured && uncertain.estimate == .uncertainBoundary)
            let diagonal = solve([rig.sample(time, 10), rig.sample(0.112, 10, 10), rig.sample(0.116, 16, -3)])
            precondition(diagonal.overflow == 24 && diagonal.remainingY == 5)
            rig.first(diagonal, 24, 542.0 / 1080 * 900 + 5)
        }
        // Do not discard a clearly later report when a clean, non-unit
        // ratio can be inferred from a shorter stretch.
        let clean = rig.history([(0.092, 32, 540), (0.100, 22, 540), (0.108, 2, 540), (0.116, 0, 540)])
        let fitted = clean.resolve(side: rig.side, on: rig.screen, at: rig.point(0, 540),
            samples: [rig.sample(0.09201, 5), rig.sample(0.104, 10), rig.sample(0.109, 10)], now: 0.120)
        precondition(fitted.estimate == .calibrated && fitted.gain == 2 && fitted.overflow == 18)
        print("PASS: M240 \(rig.side) 501 phase offsets, start/anchor, merged bursts, direction and next speed")
    }

    static func slowLearning(_ rig: Rig) {
        typealias Tick = (Double, CGFloat, CGFloat)
        func solve(_ ticks: [Tick], _ samples: [M240Packet], delay: Double = 0.002,
                   line: UInt = #line) -> (speed: Double, gain: CGFloat)? {
            let landing = rig.history(ticks).resolve(side: rig.side, on: rig.screen,
                at: rig.point(0, 540), samples: samples, now: ticks.last!.0 + delay)
            precondition(landing.estimate == .unit && landing.gain == 1 && landing.overflow == 0.25 &&
                         landing.remainingY == 0 && landing.fraction == 0.5, "changed seam at line \(line)")
            rig.first(landing, 0.25, 450, line: line)
            return landing.calibration
        }

        for (step, count) in [(0.008, 6), (0.016, 5)] {
            var ticks = [Tick](), samples = [M240Packet]()
            for i in 0...count {
                let time = 0.100 + Double(i) * step
                let distance = 0.75 + CGFloat(count - i) * 0.75
                ticks.append((time, distance, 540))
                if i < count && step > 0.008 { ticks.append((time + 0.008, distance, 540)) }
                samples.append(rig.sample(time + step - 0.004, 1))
            }
            ticks.append((0.100 + Double(count + 1) * step, 0, 540))
            let learned = solve(ticks, samples)
            precondition(learned?.gain == 0.75 && abs((learned?.speed ?? 0) - 1 / step) < 1e-8)
            precondition(solve(ticks, samples, delay: 0.060) == nil)
            let fast = samples.map { rig.sample(0.100 + ($0.stamp - 0.100) * 0.004 / step, 1) }
            precondition(solve(ticks.map { (0.100 + ($0.0 - 0.100) * 0.004 / step, $0.1, $0.2) }, fast) == nil)

            var noise = ticks
            noise[2].2 += 0.5
            precondition(solve(noise, samples) == nil)
            var unordered = samples
            unordered[0] = rig.sample(0.100, 1)
            precondition(solve(ticks, unordered) == nil)
            unordered[0] = rig.sample(0.100 + step, 1)
            precondition(solve(ticks, unordered) == nil)
            var missed = samples
            missed.remove(at: 2)
            precondition(solve(ticks, missed) == nil)
            var reversed = samples
            reversed[2] = rig.sample(samples[2].stamp, -1)
            precondition(solve(ticks, reversed) == nil)

            // A truncated prefix can only teach from a fully covered suffix.
            let truncated = samples.map { M240Packet(.sample, 17, $0.report, stamp: $0.stamp, historyGap: true) }
            precondition(solve(ticks, truncated)?.gain == 0.75)
            precondition(solve(ticks, Array(truncated.suffix(4))) == nil)
            precondition(solve(ticks, [samples[0]] + truncated.dropFirst()) == nil)
        }

        // Four stationary polls, then three clean moves. The idle time
        // before the first report does not change the measured speed.
        let path: [Tick] = [(0.100, 32, 540), (0.108, 32, 540), (0.116, 32, 540), (0.124, 32, 540),
                            (0.132, 22, 540), (0.140, 12, 540), (0.148, 2, 540), (0.156, 0, 540)]
        let packets = [0.128, 0.136, 0.144, 0.152].map { rig.sample($0, 8) }
        for drift: CGFloat in [0, 0.25] {
            var ticks = path
            ticks[1].2 += drift
            let landing = rig.history(ticks).resolve(side: rig.side, on: rig.screen,
                at: rig.point(0, 540), samples: packets, now: 0.158)
            precondition(landing.estimate == .calibrated && landing.gain == 1.25 && landing.overflow == 8)
            rig.first(landing, 8, 450)
            if drift == 0 {
                precondition(landing.calibration?.gain == 1.25 && abs((landing.calibration?.speed ?? 0) - 1000) < 1e-8)
            } else { precondition(landing.calibration == nil) }
        }
        print("PASS: M240 \(rig.side) low-speed and stationary lead-in learning preserves the seam")
    }

    static func learning(_ rig: Rig) {
        typealias Tick = (Double, CGFloat, CGFloat)
        // At a slow creep a one-point mismatch invalidates the learning
        // sample while the existing landing still carries the same gain.
        for noise: CGFloat in [0, 1] {
            var ticks = [Tick](), samples = [M240Packet]()
            for i in 0...6 {
                let time = 0.100 + Double(i) * 0.008
                ticks.append((time, CGFloat(6 - i), i == 2 ? 540 + noise : 540))
                if i > 0 { samples.append(rig.sample(time - 0.004, 1)) }
            }
            let landing = rig.history(ticks).resolve(side: rig.side, on: rig.screen,
                at: rig.point(0, 540), samples: samples, now: 0.150)
            precondition(landing.estimate == .calibrated && landing.gain == 1 && landing.overflow == 0)
            if noise > 0 { precondition(landing.calibration == nil) }
            else { precondition(abs((landing.calibration?.speed ?? 0) - 125) < 1e-8) }
        }
        // The same physical velocity on a 125 Hz and a 62.5 Hz device.
        // The second includes repeated cursor polls without a new report.
        for cadence in [1, 2] {
            for vertical in [-8, 0, 8] {
                let dx = 6 * cadence, dy = vertical * cadence
                let step = 0.008 * Double(cadence)
                var ticks = [Tick](), samples = [M240Packet]()
                for i in 0...3 {
                    let time = 0.100 + Double(i) * step
                    let distance = 3 + 1.5 * CGFloat((3 - i) * dx)
                    let y = 540 - 1.5 * CGFloat((3 - i) * dy)
                    ticks.append((time, distance, y))
                    if i == 3 { break }
                    if cadence == 2 { ticks.append((time + 0.008, distance, y)) }
                    samples.append(rig.sample(time + step - 0.004, dx, dy))
                }
                // A fast final push belongs to the seam only.
                let end = 0.100 + 4 * step
                samples.append(rig.sample(end - 0.004, 80))
                ticks.append((end, 0, 540))
                let landing = rig.history(ticks).resolve(side: rig.side, on: rig.screen,
                    at: rig.point(0, 540), samples: samples, now: end + 0.002)
                guard let calibration = landing.calibration else { preconditionFailure("lost clean approach") }
                precondition(abs(calibration.speed - hypot(6, Double(vertical)) / 0.008) < 1e-8)
                precondition(calibration.gain == 1.5 && landing.gain == 1.5 && landing.overflow == 117)
                rig.first(landing, 117, 450)
            }
        }

        // These are valid 1.1.2 landings. None should influence future moves.
        let ticks: [Tick] = [(0.100, 32, 540), (0.108, 22, 540), (0.116, 12, 540),
                             (0.124, 2, 540), (0.132, 0, 540)]
        let samples = [rig.sample(0.104, 8), rig.sample(0.112, 8), rig.sample(0.120, 8)]
        func reject(_ path: [Tick], _ pre: [M240Packet], crossing: Double = 0.128, line: UInt = #line) {
            let y = path.last!.2
            let landing = rig.history(path).resolve(side: rig.side, on: rig.screen, at: rig.point(0, y),
                samples: pre + [rig.sample(crossing, 8)], now: 0.155)
            precondition(landing.estimate == .calibrated && landing.gain == 1.25 && landing.overflow == 8,
                         "changed landing at line \(line)")
            precondition(landing.calibration == nil, "unsafe learning at line \(line)")
        }
        reject(Array(ticks.suffix(3)), [samples[2]]) // One known count, no elapsed interval.
        reject(ticks.map { ($0.0, $0.1, 0) }, samples)
        reject(ticks.map { ($0.0, $0.1, rig.screen.frame.height - 1) }, samples)
        reject(ticks, [rig.sample(0.108, 8), samples[1], samples[2]]) // Ambiguous intermediate poll.
        reject(ticks, samples, crossing: 0.134) // Observed touch precedes its supposed cause.
        reject(ticks, samples + [rig.sample(0.126, 0, 1)], crossing: 0.134) // Y-only cannot cross.
        reject(ticks, [samples[0], rig.sample(0.109, 8), rig.sample(0.123, 8)]) // Bursty timing.
        reject([(0.100, 32, 540), (0.108, 22, 545), (0.116, 12, 540)] + ticks.suffix(2),
               [rig.sample(0.104, 8, 4), rig.sample(0.112, 8, -4), samples[2]]) // Vertical reversal.
        reject([(0.100, 32, 540), (0.108, 22, 545)] + ticks.suffix(3), samples) // Y mismatch.
        reject([(0.078, 32, 540), (0.086, 22, 540), (0.094, 22, 540),
                (0.102, 22, 540), (0.110, 22, 540)] + ticks.suffix(3),
               [rig.sample(0.082, 8), samples[1], samples[2]]) // Long HID pause.
        reject([(0.100, 32, 540)] + ticks.suffix(2), samples) // Missing cursor polls.
        reject([(0.100, 1127, 540), (0.108, 752, 540), (0.116, 377, 540)] + ticks.suffix(2),
               [rig.sample(0.104, 300), rig.sample(0.112, 300), rig.sample(0.120, 300)])
        print("PASS: M240 \(rig.side) learns clean planar speeds across cadences, rejects unsafe history")
    }

    static func fractional(_ rig: Rig) {
        var tested = 0
        for d in 5...64 {
            let path = rig.history([(0.100, CGFloat(2*d), 540), (0.108, CGFloat(d), 540), (0.116, 0, 540)])
            for raw in 4...64 {
                let expected = CGFloat(d) / CGFloat(raw)
                guard (0.5...2.5).contains(expected) else { continue }
                let landing = path.resolve(side: rig.side, on: rig.screen, at: rig.point(0, 540),
                    samples: [rig.sample(0.104, raw), rig.sample(0.112, raw)], now: 0.120)
                precondition(landing.estimate == .calibrated && landing.gain == expected)
                precondition(landing.overflow == 0 && landing.remainingY == 0)
                var stream = rig.first(landing, 0, 450)
                let frame = stream.handleM240(dx: rig.sign * raw * 10, dy: 0, buttons: 0, wheel: 0, now: 1.002)
                precondition(frame == [rig.frame(CGFloat(d * 10), 450)])
                tested += 1
            }
        }
        precondition(tested == 2288)
        for diff: CGFloat in [-1e-7, -1e-10, 1e-10, 1e-7] {
            let history = rig.history([(0.108, 10 - diff, 540), (0.116, 0, 545)])
            let result = history.resolve(side: rig.side, on: rig.screen, at: rig.point(0, 545),
                samples: [rig.sample(0.109, 0, 3), rig.sample(0.112, 10, 2)], now: 0.120)
            precondition(result.measured == (diff >= -1e-9))
            if diff <= 1e-9 { precondition(result.overflow == 0 && result.remainingY == 0) }
            else { precondition(abs(result.overflow - diff) < 1e-10) }
        }
        print("PASS: M240 \(rig.side) 2288 exact touches including 15/11, next frame and near-zero gap")
    }

    static func reentry(_ rig: Rig) {
        let h = rig.screen.frame.height - 1
        let target = rig.size.height - 1
        for direction: Int in [-1, 1] {
            let d = CGFloat(direction)
            for inset: CGFloat in [0, 0.25, 0.5] {
                let push = M240Travel(returnedAt: 0.1, returnDistance: inset)
                for diagonal in [0, 20] {
                    let y = h / 2 + d * 60
                    let dy = d * CGFloat(diagonal)
                    let current = rig.point(0, y + dy)
                    let samples = [rig.sample(0.102, 0, direction * 60), rig.sample(0.108, 10, direction * diagonal)]
                    let result = push.resolve(side: rig.side, on: rig.screen, at: current, samples: samples, now: 0.120)
                    let consumed = dy * inset / 10
                    precondition(result.estimate == .reentry && result.remainingY == dy - consumed)
                    precondition(result.calibration == nil)
                    precondition(abs(result.fraction - (y + consumed) / h) < 1e-12)
                    rig.first(result, 10 - inset, (y + consumed) / h * target + dy - consumed)
                }
            }
            let corner = M240Travel(returnedAt: 0.10).resolve(side: rig.side, on: rig.screen,
                at: rig.point(0, d < 0 ? 0 : h), samples: [rig.sample(0.11, 10, 20 * direction)], now: 0.12)
            rig.first(corner, 10, d < 0 ? 0 : target)
        }
        print("PASS: M240 \(rig.side) seam vertical then diagonal, clipped corners, fractional reentry \(h) to \(target)")
    }

    static func cornerTurns(_ rig: Rig) {
        let a = rig.screen.frame.height - 1, b = rig.size.height - 1
        func check(_ landing: M240Travel.Landing, _ depth: CGFloat, _ y: CGFloat, line: UInt = #line) {
            var stream = DesktopStream(size: rig.size, verticalFraction: landing.fraction, now: 1,
                                       side: rig.side, entry: landing.entry(forHeight: rig.size.height))
            let first = stream.begin([])
            guard first == [rig.frame(depth, y)] else {
                print("FAIL: M240 \(rig.side) corner at line \(line), expected depth \(depth), y \(y), got \(first)")
                exit(1)
            }
            precondition(stream.flush(now: 1.001).isEmpty)
        }
        for direction in [-1, 1] {
            let d = CGFloat(direction)
            let edgeA: CGFloat = direction < 0 ? 0 : a
            let edgeB: CGFloat = direction < 0 ? 0 : b
            // A consumes (2, ±2). B must clip the rest at the corner
            // before a second, purely vertical report moves back 8 points.
            let path = rig.history([(0.100, 2, edgeA - d * 2), (0.108, 0, edgeA)])
            let movement = [rig.sample(0.104, 10, direction * 10), rig.sample(0.112, 0, -direction * 8)]
            let landing = path.resolve(side: rig.side, on: rig.screen, at: rig.point(0, edgeA - d * 8),
                                       samples: movement, now: 0.116)
            precondition(landing.overflow == 8 && landing.remainingY == 0 && landing.gain == 1)
            rig.first(landing, 8, edgeB)
            check(landing, 8, edgeB - d * 8)

            // Both vertical limits can be crossed before the grant.
            let across = [movement[0], rig.sample(0.112, 2, -direction * 1800),
                          rig.sample(0.120, 0, direction * 9)]
            check(path.resolve(side: rig.side, on: rig.screen, at: rig.point(0, a - edgeA + d * 9),
                               samples: across, now: 0.124), 10, b - edgeB + d * 9)

            let fitted = rig.history([(0.092, 17, edgeA - d * 2), (0.100, 2, edgeA - d * 2), (0.108, 0, edgeA)])
            let diagonal = [rig.sample(0.096, 10), rig.sample(0.104, 8, direction * 8),
                            rig.sample(0.112, 0, -direction * 3)]
            let fast = fitted.resolve(side: rig.side, on: rig.screen, at: rig.point(0, edgeA - d * 4.5),
                                      samples: diagonal, now: 0.116)
            precondition(fast.gain == 1.5 && fast.remainingY == d * 5.5)
            check(fast, 10, edgeB - d * 4.5)

            // A consumes half a horizontal point and exactly one vertical
            // point. Only the remaining seven can be clipped on B.
            let edgePush = M240Travel(returnedAt: 0.100, returnDistance: 0.5, returnFraction: (edgeA - d) / a)
            let folded = [rig.sample(0.104, 4, direction * 8), rig.sample(0.112, 0, -direction * 7)]
            let half = edgePush.resolve(side: rig.side, on: rig.screen, at: rig.point(0, edgeA - d * 7),
                                        samples: folded, now: 0.116)
            precondition(half.estimate == .reentry && half.remainingY == 0 && half.overflow == 3.5)
            check(half, 3.5, edgeB - d * 7)

            // On reentry, slide along A into a corner, move 1/10 of its
            // height back, then cross diagonally. The same 100-point push
            // clips on the 900-point display but fits on the 1080-point one.
            let along = [rig.sample(0.102, 0, direction * 12),
                         rig.sample(0.107, 0, -direction * Int(a / 10)),
                         rig.sample(0.112, 10, direction * 100), rig.sample(0.117, 0, -direction * 8)]
            let start = (edgeA - d * 5) / a
            let endA = edgeA - d * (max(0, a / 10 - 100) + 8)
            let endB = edgeB - d * (max(0, b / 10 - 100) + 8)
            let push = M240Travel(returnedAt: 0.100, returnFraction: start)
            let result = push.resolve(side: rig.side, on: rig.screen, at: rig.point(0, endA),
                                      samples: along, now: 0.120)
            precondition(result.estimate == .reentry && result.remainingY == d * 92)
            check(result, 10, endB)
            if a < b {
                // Old or contradicted warp locations must not override the
                // visible A point when the history cannot vouch for them.
                let stale = M240Travel(returnedAt: 0.001, returnFraction: start)
                let old = stale.resolve(side: rig.side, on: rig.screen, at: rig.point(0, endA),
                                        samples: along, now: 0.120)
                check(old, 10, edgeB - d * (100 * b / a - 92))
                let mismatch = push.resolve(side: rig.side, on: rig.screen, at: rig.point(0, endA - d * 10),
                                            samples: along, now: 0.120)
                check(mismatch, 10, edgeB - d * (110 * b / a - 92))
            }
        }
        print("PASS: M240 \(rig.side) ordered corner turns and anchored seam reentry \(a) to \(b)")
    }

    // T114-01/02. Round-trip the worker's private sample metadata as well
    // as checking the first frame that the receiver would actually see.
    static func reentryHistory(_ side: DesktopSide) {
        let rig = Rig(side, source: CGSize(width: 1920, height: 900),
                      target: CGSize(width: 1440, height: 1080))
        for d in [-1, 1] {
            let a: CGFloat = d < 0 ? 0 : 899
            let b: CGFloat = d < 0 ? 0 : 1079
            let start = a - CGFloat(d * 90)
            func check(_ travel: Int, prefix: Int = 0, interrupted: Bool = false,
                       epoch: Double = 1, age: Double = 0.032, listenerDelay: Double = 0,
                       recheck: (travel: Int, delay: Double)? = nil,
                       expected: Int, line: UInt = #line) {
                let now = epoch + age
                var history = M240Travel(returnedAt: epoch, returnFraction: start / 899)
                history.listenerReady(at: epoch + listenerDelay) {
                    precondition(listenerDelay > 0)
                    guard let recheck else { return nil }
                    return ((start + CGFloat(d * recheck.travel)) / 899, epoch + recheck.delay)
                }
                var buffer = M240SampleHistory()
                if prefix != 0 {
                    buffer.append(rig.sample(now - 0.016, 0, d * prefix).report, stamp: now - 0.016)
                }
                if interrupted { buffer.interrupt() }
                buffer.append(rig.sample(now - 0.008, 10, d * travel).report, stamp: now - 0.008)
                let packets = buffer.packets(serial: 17, now: now).map { M240Packet($0.bytes)! }
                precondition(!packets.isEmpty && packets.allSatisfy { $0.historyGap == interrupted })
                let result = history.resolve(side: side, on: rig.screen, at: rig.point(0, a),
                                             samples: packets, now: now)
                precondition(result.estimate == .reentry && result.overflow == 10 && result.gain == 1)
                var stream = DesktopStream(size: rig.size, verticalFraction: result.fraction, now: now,
                                           side: side, entry: result.entry(forHeight: rig.size.height))
                precondition(stream.begin([]) == [rig.frame(10, b - CGFloat(d * expected))],
                             "reentry frame mismatch at line \(line)")
            }
            check(90, expected: 18) // Exact A edge, still inside B.
            check(91, expected: 17)
            check(91, prefix: 30, expected: 0)
            check(91, prefix: 30, interrupted: true, expected: 0)
            check(90, prefix: 30, interrupted: true, expected: 0)
            check(91, listenerDelay: 0.004, expected: 0) // Movement before the listener opened is unknowable.
            check(91, listenerDelay: -0.004, expected: 17)
            check(91, listenerDelay: 0.004, recheck: (0, 0.006), expected: 17)
            check(91, listenerDelay: 0.004, recheck: (30, 0.006), expected: 0)
            check(91, listenerDelay: 0.004, recheck: (0, 0.024), expected: 0)
            check(91, listenerDelay: 0.004, recheck: (0, 0.0239), expected: 0)
            for epoch in [100_000.0, 300_000.0] {
                check(91, epoch: epoch, age: 0.099999, expected: 17)
                check(91, epoch: epoch, age: 0.100000, expected: 17)
                check(91, epoch: epoch, age: 0.100001, expected: 0)
            }
        }
        print("PASS: \(side) exact and overshot edges, interrupted history and 100 ms at two uptimes")
    }

    static func sampleContinuity() {
        for epoch in [100_000.0, 300_000.0] {
            var gate = M240Approach()
            gate.observe(dx: -1, now: epoch)
            precondition(gate.accepts(-1, at: epoch + 0.100))
            precondition(!gate.accepts(-1, at: epoch + 0.100001))
            precondition(!gate.accepts(-1, at: epoch - 0.000001))
        }
        let move = M240Report(dx: 10, dy: -91, buttons: 0, wheel: 0)
        var history = M240SampleHistory()
        history.append(move, stamp: 1)
        history.append(move, stamp: 1.010)
        let complete = history.packets(serial: 1, now: 1.100)
        precondition(complete.count == 2 && !complete.contains { $0.historyGap })
        let aged = history.packets(serial: 1, now: 1.101)
        precondition(aged.count == 1 && aged[0].historyGap)
        history.append(move, stamp: 1.105)
        let trimmed = history.packets(serial: 1, now: 1.106)
        precondition(trimmed.count == 2 && trimmed.allSatisfy { $0.historyGap })
        history = M240SampleHistory()
        for i in 0..<33 { history.append(move, stamp: 2 + Double(i) / 1000) }
        let full = history.packets(serial: 2, now: 2.040)
        precondition(full.count == 32 && full.allSatisfy { $0.historyGap })
        history = M240SampleHistory()
        history.append(move, stamp: 3)
        history.append(move, stamp: 0)
        history.append(move, stamp: 3.010)
        let unstamped = history.packets(serial: 3, now: 3.020)
        precondition(unstamped.count == 1 && unstamped[0].historyGap)
        var invalid = unstamped[0].bytes
        precondition(invalid.count == 20 && M240Packet(invalid)?.historyGap == true)
        invalid[3] = 2
        precondition(M240Packet(invalid) == nil)
        invalid[3] = 1
        invalid[0] = M240Packet.Op.motion.rawValue
        precondition(M240Packet(invalid) == nil)
        print("PASS: shared history reset, expiry, eviction and sample-only gap flag")
    }

    static func main() {
        sampleContinuity()
        for side: DesktopSide in [.left, .right] {
            reentryHistory(side)
            let rig = Rig(side)
            split(rig)
            rejectsAmbiguity(rig)
            badCalibration(rig)
            timing(rig)
            learning(rig)
            slowLearning(rig)
            fractional(rig)
            reentry(rig)
            cornerTurns(rig)
            cornerTurns(Rig(side, source: rig.size, target: rig.screen.frame.size))
            cornerTurns(Rig(side, target: rig.screen.frame.size))
            reentry(Rig(side, source: rig.size, target: rig.screen.frame.size))
        }
        randomFirstFrames()
    }
}
