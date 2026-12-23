// Compile this same probe against both revisions. Only synthetic deltas and
// the simulated device types are linked. No HID calls, event posting or peers.
import AppKit

@main struct M240Continuity {
    static func main() {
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
            var stream = DesktopStream(size: target, verticalFraction: landing.fraction, now: 1, side: side, entry: landing.entry)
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
