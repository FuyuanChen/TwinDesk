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
        typealias Estimate = M240Metrics.Estimate
        let estimate: Estimate
        var measured: Bool {
            switch estimate {
            case .calibrated, .unit, .reentry, .uncertain: return true
            default: return false
            }
        }
        var entry: DesktopEntry { .edge(overflow: overflow, remainingY: remainingY, gain: gain) }
    }

    private let returnedAt: Double?
    private let returnDistance: CGFloat
    init(returnedAt: Double? = nil, returnDistance: CGFloat = 0) {
        self.returnedAt = returnedAt
        self.returnDistance = returnDistance
    }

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

    // HID and cursor polling do not have a common delivery barrier. Treat
    // reports within 1/4 ms of a poll as unordered relative to that poll.
    // This is an uncertainty band, not a wait or a shift of all timestamps.
    private static let phase = 0.00025

    // An aligned, unclipped stretch estimates the local ratio of macOS points
    // to device counts. Ignore turns, quantization noise and incompatible
    // observations. This is a local slope, not a reproduction of acceleration.
    private func calibration(through anchor: Point, samples: [M240Packet], sign: CGFloat) -> (CGFloat, Landing.Estimate) {
        let prior = samples.filter { $0.stamp < anchor.time - Self.phase }
        let nearAnchor = samples.contains { $0.stamp >= anchor.time - Self.phase && $0.stamp <= anchor.time + Self.phase }
        var fallback: Landing.Estimate = nearAnchor ? .uncertain : .unit
        for start in points where anchor.time - start.time <= 0.050 && start.distance - anchor.distance >= 5 {
            // An uncertain start can change the denominator just as much
            // as an uncertain end. Try a shorter, well-aligned stretch.
            if prior.contains(where: { $0.stamp >= start.time - Self.phase && $0.stamp <= start.time + Self.phase }) {
                fallback = .uncertain
                continue
            }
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
            var corroborated = false
            let fits = points.allSatisfy { q in
                guard q.time > start.time && q.time < anchor.time else { return true }
                let observed = start.distance - q.distance
                let tolerance = max(2, dx * 0.15)
                var raw: CGFloat = 0
                var ambiguous = false
                // Test only whole, ordered report prefixes at an intermediate
                // poll. One timestamp crossing q cannot flip the fitted speed.
                for packet in part {
                    if packet.stamp > q.time + Self.phase { break }
                    if packet.stamp >= q.time - Self.phase {
                        ambiguous = true
                        if abs(observed - raw * gain) <= tolerance { return true }
                    }
                    raw += CGFloat(packet.report.dx) * sign
                }
                let error = abs(observed - raw * gain)
                if !ambiguous && observed >= 5 && raw >= 4 && error <= max(1.5, observed * 0.12) {
                    corroborated = true
                }
                return error <= tolerance
            }
            // If the last poll is ambiguous, the earlier unambiguous
            // movement must independently support the same multiplier.
            if fits && (!nearAnchor || corroborated) {
                return (gain, nearAnchor ? .uncertain : .calibrated)
            }
        }
        return (1, fallback)
    }

    func resolve(side: DesktopSide, on screen: CaptureScreen, at current: CGPoint,
                 samples: [M240Packet], now: Double) -> Landing {
        // With no trustworthy correspondence, start exactly at the observed
        // boundary. Never guess an inset or replay a previous crossing.
        func boundary(_ reason: Landing.Estimate) -> Landing {
            Landing(fraction: screen.fraction(at: current), overflow: 0,
                    remainingY: 0, gain: 1, estimate: reason)
        }
        guard !samples.isEmpty else { return boundary(.noSamples) }
        guard now.isFinite, samples.count <= 32 else { return boundary(.invalid) }
        var previous = 0.0
        for packet in samples {
            guard packet.op == .sample, packet.serial == samples[0].serial, packet.stamp > previous, packet.stamp <= now,
                  packet.report.buttons == 0, packet.report.wheel == 0 else { return boundary(.invalid) }
            previous = packet.stamp
        }
        let sign: CGFloat = side == .left ? -1 : 1
        let height = max(1, screen.frame.height - 1)
        if let returnedAt {
            guard returnDistance >= 0, returnDistance <= 0.5,
                  samples.allSatisfy({ $0.stamp > returnedAt && now - $0.stamp <= 0.10 }) else {
                return boundary(.invalid)
            }
            guard samples.allSatisfy({ CGFloat($0.report.dx) * sign >= 0 }),
                  let first = samples.firstIndex(where: { $0.report.dx != 0 }) else { return boundary(.reversed) }
            // A has already displayed all vertical travel before the first
            // outward push. Only the diagonal suffix can belong to B.
            let dx = samples[first...].reduce(CGFloat.zero) { $0 + CGFloat($1.report.dx) * sign }
            let y = samples[first...].reduce(CGFloat.zero) { $0 + CGFloat($1.report.dy) }
            let consumed = CGFloat(samples[first].report.dy) * returnDistance / abs(CGFloat(samples[first].report.dx))
            let remaining = y - consumed
            let at = screen.fraction(at: current)
            // At a clipped corner the pre-clip Y is unknowable. Keep the
            // pointer on the common edge instead of inventing a reverse move.
            let clipped = (at == 0 && remaining < 0) || (at == 1 && remaining > 0)
            let seam = clipped ? at : min(1, max(0, at - remaining / height))
            return Landing(fraction: seam, overflow: dx - returnDistance,
                           remainingY: remaining, gain: 1, estimate: .reentry)
        }
        guard screen.id == display, let touch = points.last, touch.distance <= 0.5,
              let index = points.lastIndex(where: { $0.distance > 0.5 }),
              index + 1 < points.count, points[index + 1].time - points[index].time <= 0.025,
              now >= touch.time, now - points[index].time <= 0.1 else { return boundary(.noAnchor) }
        let anchor = points[index]
        let (gain, estimate) = calibration(through: anchor, samples: samples, sign: sign)
        var distance = anchor.distance, y = anchor.y, extra: CGFloat = 0, remaining: CGFloat = 0
        var split = false
        // Never replay a report that A may already have displayed. Still
        // reject reversals in the uncertainty band, even on the earlier side.
        for packet in samples where packet.stamp >= anchor.time - Self.phase {
            let dx = sign * CGFloat(packet.report.dx) * gain
            let dy = CGFloat(packet.report.dy) * gain
            guard dx >= 0 else { return boundary(.reversed) }
            if packet.stamp <= anchor.time + Self.phase { continue }
            if split {
                extra += dx
                remaining += dy
            } else if dx > 0 && dx - distance >= -1e-9 {
                // Mirror the return comparison, preserving the fitted gain
                // for the next exclusive packet even if dx rounded down.
                let exact = abs(dx - distance) <= 1e-9
                let consumed = exact ? dy : dy * distance / dx
                y = min(height, max(0, y + consumed))
                extra = exact ? 0 : dx - distance
                remaining = dy - consumed
                split = true
            } else {
                distance -= dx
                y = min(height, max(0, y + dy))
            }
        }
        guard split else { return boundary(estimate == .uncertain ? .uncertainBoundary : .short) }
        return Landing(fraction: y / height, overflow: extra, remainingY: remaining,
                       gain: gain, estimate: estimate)
    }
}
