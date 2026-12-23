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
    // A and B can clip different parts of the same stroke. Keep just the
    // post-seam vertical deltas (at most 32) until B's height is available.
    fileprivate struct VerticalPath {
        let fraction: CGFloat
        let steps: [CGFloat]

        func finish(span: CGFloat) -> (y: CGFloat, clipped: Bool) {
            var y = fraction * span
            var clipped = false
            for step in steps {
                let next = y + step
                y = min(span, max(0, next))
                if next != y { clipped = true }
            }
            return (y, clipped)
        }
    }
    struct Landing {
        let fraction, overflow, remainingY, gain: CGFloat
        typealias Estimate = M240Metrics.Estimate
        let estimate: Estimate
        // Optional session learning input. Never part of the wire entry.
        var calibration: (speed: Double, gain: CGFloat)? = nil
        fileprivate var vertical: VerticalPath?
        var measured: Bool {
            switch estimate {
            case .calibrated, .unit, .reentry, .uncertain: return true
            default: return false
            }
        }
        var entry: DesktopEntry { .edge(overflow: overflow, remainingY: remainingY, gain: gain) }

        func entry(forHeight height: CGFloat) -> DesktopEntry {
            guard let vertical, height.isFinite, height > 1 else { return entry }
            let span = height - 1
            let end = vertical.finish(span: span)
            // Keep the original arithmetic (including half-point rounding)
            // unless clipping on either display changes the landing.
            guard end.clipped || vertical.fraction != fraction else { return entry }
            return .edge(overflow: overflow, remainingY: end.y - fraction * span, gain: gain)
        }
    }

    private let returnedAt: Double?
    private let returnDistance: CGFloat
    private var returnFraction: CGFloat?
    private var recheckedAt: Double?
    init(returnedAt: Double? = nil, returnDistance: CGFloat = 0, returnFraction: CGFloat? = nil) {
        self.returnedAt = returnedAt
        self.returnDistance = returnDistance
        self.returnFraction = returnFraction
    }

    // Release is acknowledged before the shared listener is rebuilt. If
    // readiness trails the return, re-read the seam once, without waiting.
    // Never replay motion already included in this newer observation.
    mutating func listenerReady(at opened: Double, sample: () -> (fraction: CGFloat, time: Double)?) {
        guard let returnedAt, opened > returnedAt else { return }
        returnFraction = nil
        guard opened <= returnedAt + 0.10, let point = sample(), point.time >= opened else { return }
        returnFraction = point.fraction
        recheckedAt = point.time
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
    private func calibration(through anchor: Point, samples: [M240Packet], sign: CGFloat) -> (CGFloat, Landing.Estimate, Point?) {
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
                return (gain, nearAnchor ? .uncertain : .calibrated, nearAnchor ? nil : start)
            }
        }
        return (1, fallback, nil)
    }

    // Reuse only the still-unclipped part of a successful approach.
    // The first HID report has no known start time. Count motion *after* it
    // over the actual device span, independent of the cursor polling cadence.
    private func learningSample(from fitted: Point?, through anchor: Point, splitAt: Double,
                                samples: [M240Packet], sign: CGFloat, landingGain: CGFloat,
                                size: CGSize, now: Double) -> (Double, CGFloat)? {
        // At 125 Hz, six one-count reports at 0.75 pt/count move just
        // 4.5 pt. For learning only, allow one longer, tightly checked fit.
        // Never retry a rejected five-point approach with a shorter suffix.
        let slow = fitted == nil
        if slow && points.contains(where: { anchor.time - $0.time <= 0.050 && $0.distance - anchor.distance >= 5 }) {
            return nil
        }
        let head = samples[0]
        guard let start = fitted ?? points.first(where: {
            anchor.time <= $0.time + 0.080 && (!head.historyGap || $0.time > head.stamp + Self.phase)
        }) else { return nil }
        let part = samples.filter { $0.stamp > start.time && $0.stamp < anchor.time }
        guard part.count >= 3, let first = part.first, let last = part.last,
              last.stamp - first.stamp >= 0.010,
              let touch = points.first(where: { $0.time > anchor.time }),
              splitAt < touch.time - Self.phase, (0.002...0.020).contains(splitAt - last.stamp),
              touch.time - anchor.time <= 0.020 else { return nil }

        let idle = first.stamp - start.time > 0.020
        if slow || idle {
            // A dropped prefix is harmless only when a retained report
            // predates the whole fitted interval. Never bridge a gap.
            guard now <= head.stamp + 0.1, !head.historyGap || head.stamp < start.time - Self.phase,
                  samples.allSatisfy({ $0.historyGap == head.historyGap && abs($0.stamp - start.time) > Self.phase })
            else { return nil }
        }
        if idle {
            // Ignore a proven stationary lead-in, never a mid-stroke pause.
            let lead = points.filter { $0.time >= start.time && $0.time < first.stamp }
            guard let end = lead.last, first.stamp - end.time <= 0.020,
                  lead.allSatisfy({ $0.distance == start.distance && $0.y == start.y }) else { return nil }
        }

        var counts = 0.0
        var previous = first.stamp
        for packet in part.dropFirst() {
            let dt = packet.stamp - previous
            guard (0.002...0.020).contains(dt) else { return nil }
            counts += hypot(Double(packet.report.dx), Double(packet.report.dy))
            previous = packet.stamp
        }
        let speed = counts / (last.stamp - first.stamp)
        guard (40...32_000).contains(speed) else { return nil }

        var gain = landingGain
        if slow {
            let dx = start.distance - anchor.distance, dy = anchor.y - start.y
            let x = part.reduce(CGFloat.zero) { $0 + CGFloat($1.report.dx) * sign }
            let y = part.reduce(CGFloat.zero) { $0 + CGFloat($1.report.dy) }
            guard speed < 225, dx >= 3, x >= 4 else { return nil }
            gain = (dx * x + dy * y) / (x * x + y * y)
            guard (0.5...2.5).contains(gain) else { return nil }
        }

        // Demand independently visible progress and agreement on both axes.
        // A single missed report, reversal or clipped poll can be tolerable
        // for one landing but should not teach a persistent gain.
        var i = 0, moves = 0
        var x: CGFloat = 0, y: CGFloat = 0
        var prior = start
        // At one count per report even a full 50 ms can cover only 5–7
        // points. A one-point discrepancy would bias that slope materially.
        let short = start.distance - anchor.distance < 8
        for q in points where q.time >= start.time && q.time <= anchor.time {
            guard q.time - prior.time <= 0.020, q.distance <= prior.distance,
                  q.distance > 0.5, q.distance < size.width - 1.5,
                  q.y > 0.5, q.y < size.height - 1.5 else { return nil }
            let previousCount = i
            while i < part.count && part[i].stamp < q.time - Self.phase {
                let dx = CGFloat(part[i].report.dx) * sign, dy = CGFloat(part[i].report.dy)
                let seconds = i == 0 ? (last.stamp - first.stamp) / Double(part.count - 1)
                                     : part[i].stamp - part[i - 1].stamp
                let ratio = Double(hypot(dx, dy)) / (seconds * speed)
                guard dx > 0, y * dy >= 0, (0.5...1.75).contains(ratio) else { return nil }
                x += dx
                y += dy
                i += 1
            }
            let tolerance: CGFloat = slow ? 0.25 : (short ? 0.5 : max(1.5, (start.distance - q.distance) * 0.05))
            guard i == part.count || part[i].stamp > q.time + Self.phase,
                  hypot(start.distance - q.distance - x * gain, q.y - start.y - y * gain)
                    <= tolerance else { return nil }
            if q.distance < prior.distance && (!slow || i > previousCount) { moves += 1 }
            prior = q
        }
        return i == part.count && moves >= (slow ? 4 : 2) ? (speed, gain) : nil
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
                  samples.allSatisfy({ $0.stamp > returnedAt && now <= $0.stamp + 0.10 }) else {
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
            var steps = samples[first...].map { CGFloat($0.report.dy) }
            steps[0] -= consumed
            var vertical = VerticalPath(fraction: seam, steps: steps)
            // An exact hit and an overshoot both lose the starting Y on A.
            // Endpoint agreement alone cannot rule out a discarded prefix.
            // Compare deadlines directly: subtracting large uptimes can put
            // a sample exactly at 100 ms on either side of the limit.
            if let returnFraction, (0...1).contains(returnFraction),
               now <= returnedAt + 0.10, samples.count < 32,
               samples[0].stamp > (recheckedAt ?? -.infinity) + Self.phase,
               !samples.contains(where: { $0.historyGap }) {
                var local = returnFraction * height
                for packet in samples[..<first] {
                    local = min(height, max(0, local + CGFloat(packet.report.dy)))
                }
                let crossing = min(height, max(0, local + consumed))
                let anchored = VerticalPath(fraction: crossing / height, steps: steps)
                let predicted = anchored.finish(span: height)
                let error = abs(predicted.y - at * height)
                if (predicted.clipped && error <= 1) || (clipped && error <= 1e-9) {
                    vertical = anchored
                }
            }
            return Landing(fraction: seam, overflow: dx - returnDistance,
                           remainingY: remaining, gain: 1, estimate: .reentry, vertical: vertical)
        }
        guard screen.id == display, let touch = points.last, touch.distance <= 0.5,
              let index = points.lastIndex(where: { $0.distance > 0.5 }),
              index + 1 < points.count, points[index + 1].time - points[index].time <= 0.025,
              now >= touch.time, now <= points[index].time + 0.1 else { return boundary(.noAnchor) }
        let anchor = points[index]
        let (gain, estimate, start) = calibration(through: anchor, samples: samples, sign: sign)
        var distance = anchor.distance, y = anchor.y, extra: CGFloat = 0, remaining: CGFloat = 0
        var steps = [CGFloat]()
        var splitAt: Double?
        // Never replay a report that A may already have displayed. Still
        // reject reversals in the uncertainty band, even on the earlier side.
        for packet in samples where packet.stamp >= anchor.time - Self.phase {
            let dx = sign * CGFloat(packet.report.dx) * gain
            let dy = CGFloat(packet.report.dy) * gain
            guard dx >= 0 else { return boundary(.reversed) }
            if packet.stamp <= anchor.time + Self.phase { continue }
            if splitAt != nil {
                extra += dx
                if steps.isEmpty { steps.append(remaining) }
                steps.append(dy)
                remaining += dy
            } else if dx > 0 && dx - distance >= -1e-9 {
                // Mirror the return comparison, preserving the fitted gain
                // for the next exclusive packet even if dx rounded down.
                let exact = abs(dx - distance) <= 1e-9
                let consumed = exact ? dy : dy * distance / dx
                y = min(height, max(0, y + consumed))
                extra = exact ? 0 : dx - distance
                remaining = dy - consumed
                splitAt = packet.stamp
            } else {
                distance -= dx
                y = min(height, max(0, y + dy))
            }
        }
        guard let splitAt else { return boundary(estimate == .uncertain ? .uncertainBoundary : .short) }
        let learned = estimate == .uncertain ? nil : learningSample(
            from: start, through: anchor, splitAt: splitAt, samples: samples,
            sign: sign, landingGain: gain, size: screen.frame.size, now: now)
        return Landing(fraction: y / height, overflow: extra, remainingY: remaining,
                       gain: gain, estimate: estimate, calibration: learned,
                       vertical: steps.isEmpty ? nil : VerticalPath(fraction: y / height, steps: steps))
    }
}
