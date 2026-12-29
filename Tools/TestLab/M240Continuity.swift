// Compile this same probe against the archived revisions and the candidate. Only synthetic deltas and
// the simulated device types are linked. No HID calls, event posting or peers.
import AppKit

@main struct M240Continuity {
    // Preserve the historical stdout format. A sidecar gives the comparison
    // script aligned rows even if different reports produce wire frames.
    static func saveMetrics(_ data: Data) throws {
        let args = CommandLine.arguments
        guard args.count == 4, args[2] == "--metrics" else { return }
        try data.write(to: URL(fileURLWithPath: args[3]), options: .withoutOverwriting)
    }

    static func entry(_ landing: M240Travel.Landing, height: CGFloat) -> DesktopEntry {
        #if ORDERED_CORNERS
        return landing.entry(forHeight: height)
        #else
        return landing.entry
        #endif
    }

    #if ADAPTIVE
    // Simultaneous scrolling, variable pointer speed, dragging and edge return.
    static func mixed() {
        let accelerate = CommandLine.arguments.contains("--accelerate")
        let normalize = CommandLine.arguments.contains("--normalize")
        var trace = Data(), wheel = 0, motions = 0, holds = 0, seed: UInt64 = 116028
        func next(_ n: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int(seed >> 32) % n
        }
        func collect(_ frames: [Frame]) {
            for frame in frames {
                if case .desktop(.scroll(let y, let x)) = frame {
                    precondition(y != 0 && x == 0)
                    wheel += 1
                    // Compare every legacy byte. For the accelerated trace
                    // only magnitude may differ, preserving sign and order.
                    if accelerate { precondition(abs(y) >= 24) }
                    trace.append(normalize ? Frame.desktop(.scroll(y.signum(), 0)).data : frame.data)
                } else {
                    if case .desktop(.move) = frame { motions += 1 }
                    if case .desktop(.button) = frame { holds += 1 }
                    trace.append(frame.data)
                }
            }
        }
        for i in 0..<4096 {
            let sign = i % 2 == 0 ? 1 : -1
            let side: DesktopSide = sign == 1 ? .right : .left
            var stream = DesktopStream(size: CGSize(width: 1440, height: 901), verticalFraction: 0.5,
                now: 1, side: side, entry: .edge(overflow: 80, remainingY: 0, gain: CGFloat(next(5) + 1) / 2))
            if i % 4 < 2 { stream.followSpeed(M240SpeedProfile()) }
            #if ADAPTIVE_WHEEL
            if accelerate { stream.followWheelSpeed(factor: [0.75, 1, 1.25][i % 3]) }
            #endif
            collect(stream.begin([]))
            var sample = 1.0
            for j in 0..<64 {
                sample += Double(2 + next(15)) / 1000
                let held = (j >= 10 && j < 28) || (j >= 40 && j < 58)
                let count = next(3) == 0 ? 0 : (next(5) == 0 ? -1 : 1) * (1 + next(2))
                collect(stream.handleM240(dx: sign * (next(6) - 1), dy: next(13) - 6,
                    buttons: held ? 1 : 0, wheel: count, now: sample))
                precondition(!stream.closed)
                withUnsafeBytes(of: Double(stream.gain).bitPattern.littleEndian) { trace.append(contentsOf: $0) }
            }
            collect(stream.handleM240(dx: -sign * 2047, dy: 7, buttons: 0, wheel: 1, now: sample + 0.01))
            precondition(stream.closed)
            for value in [stream.verticalFraction, stream.returnOverflow!, stream.gain] {
                withUnsafeBytes(of: Double(value).bitPattern.littleEndian) { trace.append(contentsOf: $0) }
            }
        }
        precondition(wheel == 178562 && motions == 256196 && holds == 16384)
        FileHandle.standardOutput.write(trace)
    }

    // Independent from the short entry/return test. Compare the wire stream
    // and gain at every report on uninterrupted strokes, including reversals,
    // fast and slow motion, and both cold and calibrated speed curves.
    static func continuous() throws {
        var seed: UInt64 = 11426003
        func next(_ n: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int(seed >> 32) % n
        }
        var learned = M240SpeedProfile()
        for _ in 0..<3 {
            learned.observe(speed: 125, gain: 0.75)
            learned.observe(speed: 1000, gain: 1.25)
            learned.observe(speed: 2000, gain: 2)
        }
        precondition(learned.learned == 3)
        var wire = Data(), metrics = Data()
        for run in 0..<4096 {
            let sign = run.isMultiple(of: 2) ? -1 : 1
            let size = CGSize(width: 1440, height: 901)
            let side: DesktopSide = sign < 0 ? .left : .right
            let base = Double(next(4_000_000))
            let scale = CGFloat(next(33) + 8) / 16
            var s = DesktopStream(size: size, verticalFraction: 0.5, now: base, side: side,
                                  entry: .edge(overflow: 12, remainingY: 0, gain: scale))
            s.followSpeed(run % 4 < 2 ? M240SpeedProfile() : learned)
            var x: CGFloat = sign < 0 ? 1427 : 12, y: CGFloat = 450
            func position() -> Frame { .desktop(.move(UInt16(x.rounded()), UInt16(y.rounded()))) }
            let initial = s.begin([])
            precondition(initial == [position()])
            wire.append(initial[0].data)
            var batch = s, last = initial[0], batchLast = last
            var tm = base, delivery = base
            for i in 0..<128 {
                tm += Double(1 + next(17)) / 1000
                let dx = i < 48 ? 4 + next(4) : next(6) - 2
                let dy = next(25) - 12
                let frames = s.handleM240(dx: sign * dx, dy: dy,
                                          buttons: 0, wheel: 0, now: tm, sampledAt: tm)
                // Deliver eight samples together, preserving the sensor times.
                // Seven intervals of at most 17 ms fit in the 120 ms delay.
                if i % 8 == 0 { delivery = tm + 0.120 }
                let queued = batch.handleM240(dx: sign * dx, dy: dy, buttons: 0, wheel: 0,
                                              now: delivery, sampledAt: tm)
                precondition(!s.closed && !batch.closed && (0.5...2.5).contains(s.gain) && s.gain == batch.gain)
                x = min(1439, max(0, x + CGFloat(sign * dx) * s.gain))
                y = min(900, max(0, y + CGFloat(dy) * s.gain))
                let point = position()
                precondition(frames.isEmpty || frames == [point])
                precondition(queued.isEmpty || queued == [point])
                last = frames.last ?? last
                batchLast = queued.last ?? batchLast
                precondition(s.movePending || last == point)
                if i % 8 == 7 {
                    batchLast = batch.flush(now: delivery).last ?? batchLast
                    precondition(!batch.movePending && batchLast == point)
                }
                withUnsafeBytes(of: Double(s.gain).bitPattern.littleEndian) {
                    wire.append(contentsOf: $0)
                    metrics.append(contentsOf: $0)
                }
                metrics.append(point.data)
                wire.append(UInt8(frames.count))
                for f in frames { wire.append(f.data) }
            }
            for f in s.flush(now: tm + 0.004) { wire.append(f.data); last = f }
            precondition(!s.movePending && last == position() && last == batchLast)
            let end = s.handleM240(dx: -sign * 2047, dy: 7, buttons: 0, wheel: 0, now: tm + 0.008)
            let delayed = batch.handleM240(dx: -sign * 2047, dy: 7, buttons: 0, wheel: 0,
                                           now: delivery + 0.008, sampledAt: tm + 0.008)
            precondition(s.closed && batch.closed && end == [.leave] && delayed == end)
            precondition(batch.gain == s.gain && batch.returnOverflow == s.returnOverflow &&
                         batch.verticalFraction == s.verticalFraction && batch.edgeFrame == s.edgeFrame)
            if let f = s.edgeFrame { wire.append(f.data) }
            for n in [s.returnOverflow!, s.verticalFraction, s.gain] {
                withUnsafeBytes(of: Double(n).bitPattern.littleEndian) { wire.append(contentsOf: $0) }
            }
        }
        try saveMetrics(metrics)
        FileHandle.standardOutput.write(wire)
    }
    #endif

    // Exercise wire serialization and the receiver's Quartz event builder.
    // The injected sink never posts to the WindowServer.
    static func fineMotion() throws {
        var metrics = Data()
        let rect = CGRect(x: 0, y: 0, width: 1920, height: 1081)
        let screen = CaptureScreen(id: 1, frame: rect, bounds: rect)
        for points in [5, 10, 15, 20, 25] {
            var history = M240Travel()
            for (t, d) in [(0.100, 2 + points), (0.108, 2), (0.116, 0)] {
                history.observe(CGPoint(x: d, y: 541), side: .left, screens: [screen], buttons: 0, time: t)
            }
            let shared = [0.104, 0.112].map {
                M240Packet(.sample, 1, M240Report(dx: -10, dy: 0, buttons: 0, wheel: 0), stamp: $0)
            }
            let landing = history.resolve(side: .left, on: screen, at: CGPoint(x: 0, y: 541),
                                          samples: shared, now: 0.120)
            precondition(landing.gain == CGFloat(points) / 10)
            var s = DesktopStream(size: CGSize(width: 1440, height: 901), verticalFraction: landing.fraction,
                                  now: 0.121, side: .left, entry: entry(landing, height: 901))
            #if ADAPTIVE
            s.followSpeed(M240SpeedProfile())
            #endif
            var x = 0, updates = 0
            let output = DesktopOutput { e in
                precondition(e.location.y == 450 && e.type == .mouseMoved)
                x = Int(e.location.x)
                updates += 1
            }
            func transmit(_ frames: [Frame]) {
                for f in frames {
                    guard case let .desktop(input) = Frame(f.data) else { fatalError() }
                    precondition(output.apply(input))
                }
            }
            transmit(s.begin([]))
            let start = x
            var steps = [Int]()
            for i in 1...120 {
                let last = x
                transmit(s.handleM240(dx: -1, dy: 0, buttons: 0, wheel: 0, now: 0.121 + Double(i) * 0.008))
                precondition(x <= last)
                steps.append(last - x)
            }
            let end = x, delivered = updates
            for i in 1...120 { transmit(s.flush(now: 1.1 + Double(i) * 0.01)) }
            precondition(end == x && delivered == updates)
            metrics.append(contentsOf: steps.map { UInt8($0) })
            let steady = steps.suffix(100)
            #if ADAPTIVE
            precondition(steady.allSatisfy { $0 == 1 })
            #else
            precondition(steady.reduce(0, +) == 10 * points)
            #endif
            print("gain", landing.gain, "first 100", steps.prefix(100).reduce(0, +), "steady 100",
                  steady.reduce(0, +), "steps", steady.min()!, steady.max()!, "total", start - end)
        }
        try saveMetrics(metrics)
    }

    static func main() throws {
        #if ADAPTIVE
        if CommandLine.arguments.contains("--mixed") { return mixed() }
        if CommandLine.arguments.contains("--continuous") { return try continuous() }
        #endif
        if CommandLine.arguments.contains("--fine") { return try fineMotion() }
        var seed: UInt64 = 0x112_24
        func next(_ n: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int(seed >> 32) % n
        }
        var wire = Data()
        for run in 0..<10_000 {
            let side: DesktopSide = run.isMultiple(of: 2) ? .left : .right
            let sign = side == .left ? -1 : 1
            let source = CGRect(x: -1920, y: 25, width: 1920, height: next(2) == 0 ? 1080 : 982)
            let target = CGSize(width: 1440, height: next(2) == 0 ? 900 : 1080)
            let screen = CaptureScreen(id: 1, frame: source, bounds: source)
            let edge = sign < 0 ? source.minX : source.maxX - 1
            func pos(_ distance: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: edge - CGFloat(sign) * distance, y: source.maxY - y)
            }
            func report(_ time: Double, _ x: Int, _ y: Int) -> M240Packet {
                M240Packet(.sample, 1, M240Report(dx: sign * x, dy: y, buttons: 0, wheel: 0), stamp: time)
            }
            // Keep both the prior and the crossing reports away from poll
            // boundaries. Exact seam rounding and uncertain clocks have
            // separate tests because their old output is intentionally wrong.
            let scale = CGFloat(8 + next(33)) / 16
            let y = CGFloat(200 + next(400))
            let before = 2 + next(36), extra = 1 + next(85), after = next(12)
            let dy = next(49) - 24
            let distance = CGFloat(before) * scale
            let current = pos(0, y + CGFloat(dy) * scale)
            var travel = M240Travel()
            for (time, point) in [(0.100, pos(distance + 16 * scale, y)), (0.108, pos(distance, y)), (0.116, current)] {
                travel.observe(point, side: side, screens: [screen], buttons: 0, time: time)
            }
            let samples = [report(0.104, 16, 0), report(0.112, before + extra, dy), report(0.118, after, 0)]
            let landing = travel.resolve(side: side, on: screen, at: current, samples: samples, now: 0.120)
            precondition(landing.measured && landing.gain == scale && landing.overflow == CGFloat(extra + after) * scale)
            var stream = DesktopStream(size: target, verticalFraction: landing.fraction, now: 1, side: side, entry: entry(landing, height: target.height))
            #if ADAPTIVE
            stream.followSpeed(M240SpeedProfile())
            #endif
            var frames = stream.begin([])
            frames += stream.handleM240(dx: sign * 6, dy: 2, buttons: 0, wheel: 0, now: 1.01)
            frames += stream.handleM240(dx: -sign * (extra + after + 14), dy: -5, buttons: 0, wheel: 0, now: 1.02)
            precondition(frames.count == 3 && frames.last == .leave && stream.returnOverflow == 8 * scale)
            for frame in frames { wire.append(frame.data) }
            let end = stream.returnPoint(on: screen)
            for value in [landing.fraction, landing.gain, landing.overflow, landing.remainingY, end.x, end.y] {
                withUnsafeBytes(of: Double(value).bitPattern.littleEndian) { wire.append(contentsOf: $0) }
            }
        }
        FileHandle.standardOutput.write(wire)
    }
}
