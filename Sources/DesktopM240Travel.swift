import CoreGraphics
import Foundation

// One short, local record per cursor sample. X is distance to the chosen
// seam, Y is logical distance down from the top of this particular display.
// Neither system desktop coordinates nor HID reports are sent to the peer.
struct M240Travel {
    private struct Point {
        let time: Double
        let distance, y: CGFloat
    }
    struct Landing {
        let fraction, overflow, remainingY, gain: CGFloat
        let measured: Bool
        var entry: DesktopEntry { .edge(overflow: overflow, remainingY: remainingY, gain: gain) }
    }

    private let returnedAt: Double?
    init(returnedAt: Double? = nil) { self.returnedAt = returnedAt }

    private var display: CGDirectDisplayID?
    private var points = [Point]()

    mutating func observe(_ p: CGPoint, side: DesktopSide, screens: [CaptureScreen], buttons: Int, time: Double) {
        guard buttons == 0, let screen = screens.first(where: { $0.contains(p) }) else {
            points.removeAll(keepingCapacity: true)
            return
        }
        if display != screen.id || time <= (points.last?.time ?? -.infinity) {
            points.removeAll(keepingCapacity: true)
        }
        display = screen.id
        let distance = side == .left ? p.x - screen.frame.minX : screen.frame.maxX - 1 - p.x
        points.append(Point(time: time, distance: max(0, distance), y: screen.frame.maxY - p.y))
        while points.count > 16 || time - points[0].time > 0.12 { points.removeFirst() }
    }

    // An aligned, unclipped stretch estimates the local ratio of macOS points
    // to device counts. Ignore turns, quantization noise and incompatible
    // observations. This is a local slope, not a reproduction of acceleration.
    private func calibration(through anchor: Point, samples: [M240Packet], sign: CGFloat) -> CGFloat {
        let prior = samples.filter { $0.stamp <= anchor.time }
        guard !prior.isEmpty else { return 1 }
        for start in points where anchor.time - start.time <= 0.050 && start.distance - anchor.distance >= 5 {
            let part = prior.filter { $0.stamp > start.time }
            guard !part.isEmpty, part.allSatisfy({ CGFloat($0.report.dx) * sign >= 0 }) else { continue }
            let x = part.reduce(CGFloat.zero) { $0 + CGFloat($1.report.dx) * sign }
            let y = part.reduce(CGFloat.zero) { $0 + CGFloat($1.report.dy) }
            let dx = start.distance - anchor.distance, dy = anchor.y - start.y
            guard x >= 4 else { continue }
            let gain = (dx * x + dy * y) / (x * x + y * y)
            guard (0.5...2.5).contains(gain),
                  hypot(dx - gain * x, dy - gain * y) <= max(1.5, dx * 0.12) else { continue }
            // If a polling interval straddles a pending system update, a
            // single extra report can bias the whole stroke. Check the fit.
            let fits = points.allSatisfy { q in
                guard q.time > start.time && q.time < anchor.time else { return true }
                let raw = part.filter { $0.stamp <= q.time }.reduce(0) { $0 + $1.report.dx }
                return abs(start.distance - q.distance - CGFloat(raw) * sign * gain) <= max(2, dx * 0.15)
            }
            if fits { return gain }
        }
        return 1
    }

    func resolve(side: DesktopSide, on screen: CaptureScreen, at current: CGPoint,
                 samples: [M240Packet], now: Double) -> Landing {
        // With no trustworthy correspondence, start exactly at the observed
        // boundary. Never guess an inset or replay a previous crossing.
        let boundary = Landing(fraction: screen.fraction(at: current), overflow: 0,
                               remainingY: 0, gain: 1, measured: false)
        guard !samples.isEmpty, samples.count <= 32 else { return boundary }
        var previous = -Double.infinity
        for packet in samples {
            guard packet.op == .sample, packet.serial == samples[0].serial, packet.stamp > previous, packet.stamp <= now,
                  packet.report.buttons == 0, packet.report.wheel == 0 else { return boundary }
            previous = packet.stamp
        }
        if let returnedAt {
            let dx = samples.reduce(CGFloat.zero) { $0 + CGFloat($1.report.dx) } * (side == .left ? -1 : 1)
            let y = samples.reduce(CGFloat.zero) { $0 + CGFloat($1.report.dy) }
            guard dx > 0, samples.allSatisfy({ $0.stamp > returnedAt && now - $0.stamp <= 0.10 &&
                (side == .left ? $0.report.dx <= 0 : $0.report.dx >= 0) }) else { return boundary }
            let h = max(1, screen.frame.height - 1)
            return Landing(fraction: min(1, max(0, screen.fraction(at: current) - y / h)), overflow: dx,
                           remainingY: y, gain: 1, measured: true)
        }
        guard screen.id == display, let touch = points.last, touch.distance <= 0.5,
              let index = points.lastIndex(where: { $0.distance > 0.5 }),
              index + 1 < points.count, points[index + 1].time - points[index].time <= 0.025,
              now >= touch.time, now - points[index].time <= 0.1 else { return boundary }
        let anchor = points[index], sign: CGFloat = side == .left ? -1 : 1
        let gain = calibration(through: anchor, samples: samples, sign: sign)
        var distance = anchor.distance, y = anchor.y, extra: CGFloat = 0, remaining: CGFloat = 0
        var split = false
        let height = max(1, screen.frame.height - 1)
        // Exactly one half-open interval (anchor, shared close]. Once split,
        // every later shared report belongs to B. The exclusive input stream
        // starts only after this snapshot, with a different packet type.
        for packet in samples where packet.stamp > anchor.time {
            let dx = sign * CGFloat(packet.report.dx) * gain
            let dy = CGFloat(packet.report.dy) * gain
            guard dx >= 0 else { return boundary }
            if split {
                extra += dx
                remaining += dy
            } else if dx >= distance {
                let consumed = dy * distance / dx
                y = min(height, max(0, y + consumed))
                extra = dx - distance
                remaining = dy - consumed
                split = true
            } else {
                distance -= dx
                y = min(height, max(0, y + dy))
            }
        }
        guard split else { return boundary }
        return Landing(fraction: y / height, overflow: extra, remainingY: remaining,
                       gain: gain, measured: true)
    }
}
