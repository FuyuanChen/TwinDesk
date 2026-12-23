import Foundation

/// Only the current A display's speed and gain pairs survive a crossing.
/// The curve is rebuilt between strokes. No pointer coordinates are stored.
struct M240SpeedProfile {
    private struct Sample {
        let speed: Double
        let gain: CGFloat
    }
    private static let cuts = [225.0, 500, 1100, 2400, 5200, 11000]
    private var bands = Array(repeating: [Sample](), count: cuts.count + 1)
    private var curve: [Sample] = []
    private(set) var learned = 0

    mutating func observe(speed: Double, gain: CGFloat) {
        guard (40...32_000).contains(speed), (0.5...2.5).contains(gain) else { return }
        let index = Self.cuts.firstIndex(where: { speed < $0 }) ?? Self.cuts.count
        if bands[index].count == 5 { bands[index].removeFirst() }
        bands[index].append(Sample(speed: speed, gain: gain))

        curve.removeAll(keepingCapacity: true)
        for band in bands where band.count >= 3 {
            let median = band.map(\.gain).sorted()[band.count / 2]
            let consistent = band.filter { abs($0.gain - median) <= max(0.08, median * 0.12) }
            guard consistent.count >= 3 else { continue }
            let center = consistent.count / 2
            let speed = consistent.map(\.speed).sorted()[center]
            let gain = consistent.map(\.gain).sorted()[center]
            // Two very close speeds can straddle a bucket boundary. Ignore
            // conflicting fits that would turn timing noise into a large jump.
            if let prior = curve.last {
                let span = (speed - prior.speed) / speed
                guard gain >= prior.gain * 0.88, gain <= prior.gain + 2 * span else { continue }
            }
            curve.append(Sample(speed: speed, gain: max(gain, curve.last?.gain ?? 0)))
        }
        learned = curve.count
        // Fade out unobserved endpoints as measurements approach them.
        // Crossing a band cut must not switch the whole curve at once.
        if let first = curve.first, first.speed > 150 {
            let weight = min(1, (first.speed - 150) / 350)
            let low = first.gain - weight * max(0, first.gain - 1)
            curve.insert(Sample(speed: 150, gain: low), at: 0)
        }
        if let last = curve.last, last.speed < 2000 {
            let weight = min(1, (2000 - last.speed) / 900)
            let high = last.gain + weight * max(0, 1.5 - last.gain)
            curve.append(Sample(speed: 2000, gain: high))
        }
    }

    func gain(at speed: Double) -> CGFloat {
        guard let first = curve.first else {
            // Conservative cold start. Small corrections stay at one point
            // per count. Never extrapolate an unbounded high-speed gain.
            let t = max(0, min(1, (speed - 225) / 1775))
            return 1 + 0.5 * t * t * (3 - 2 * t)
        }
        var lower = first
        for upper in curve {
            if speed <= upper.speed {
                guard speed > lower.speed else { return lower.gain }
                let t = (speed - lower.speed) / (upper.speed - lower.speed)
                return lower.gain + (upper.gain - lower.gain) * t
            }
            lower = upper
        }
        return lower.gain
    }
}

/// A scalar speed filter, never a position filter. Every displacement is
/// consumed exactly once, immediately, including the first one after a pause.
struct M240Motion {
    let profile: M240SpeedProfile
    private let entryTime: TimeInterval?
    private var first: Double?
    private var last: Double?
    private var window: Double = 0
    private var distance: Double = 0
    private var segment: (length: Double, seconds: Double)?
    private var speed: Double?
    private var reports = 0

    init(_ profile: M240SpeedProfile, entryTime: TimeInterval? = nil) {
        self.profile = profile
        self.entryTime = entryTime.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
    }

    mutating func scale(dx: Int, dy: Int, at time: Double, current: CGFloat) -> CGFloat {
        guard dx != 0 || dy != 0, time.isFinite, time > 0 else { return current }
        let length = hypot(Double(dx), Double(dy))
        // An exclusive callback can predate stream creation. Entry is only
        // an idle reference until the first sample, never a sample itself.
        // Two uptime readings can lose one ULP at the 80 ms boundary.
        let tolerance = max(1e-9, time.ulp)
        if let origin = last ?? entryTime, time > origin, time - origin >= 0.080 - tolerance {
            // Rest ends seam protection even before the first or second
            // report. Do not estimate velocity across the silent interval.
            first = nil
            last = time
            speed = nil
            segment = nil
            distance = 0
            window = time
            // A fine correction restarts at the low end of the curve. Keep
            // the last scale for large strokes until timing is reliable.
            let low = profile.gain(at: 0)
            let t = min(1, max(0, (length - 2) / 14))
            return low + (current - low) * t * t * (3 - 2 * t)
        }
        guard let previous = last else {
            first = time
            last = time
            reports = 1
            window = time
            return current
        }
        guard time >= previous else { return current }
        reports += 1
        if time == previous {
            // Preserve the physical counts of equal-clock reports for the
            // next positive interval without advancing the estimate twice.
            distance += length
            return current
        }
        last = time
        // Keep the original seam ratio through both initial reports and
        // very short reversals. Do not count wheel or button-only reports.
        let protected = first.map { reports <= 2 || time - $0 < 0.016 - tolerance } ?? false

        // Short callbacks can arrive in bursts. Only the *speed estimate*
        // accumulates over a window. Position and button ordering never wait.
        distance += length
        let dt = time - window
        guard dt >= 0.006 - 1e-9 else { return current }
        // Adjacent intervals share one callback. Its early/late arrival
        // cancels out in their sum. Bound the history on sparse reports.
        var lengthSum = distance, seconds = dt
        if let segment, segment.seconds + dt <= 0.036 {
            lengthSum += segment.length
            seconds += segment.seconds
        }
        let instant = min(32_000, lengthSum / seconds)
        segment = (distance, dt)
        window = time
        distance = 0
        let previousSpeed = speed ?? instant
        let filtered = previousSpeed + (instant - previousSpeed) * (1 - exp(-dt / 0.010))
        speed = filtered
        guard !protected else { return current }
        // Remove uptime subtraction noise at curve knots. An infinitesimal
        // gain error can tip a half-point to a different wire coordinate.
        let target = profile.gain(at: (filtered * 100).rounded() / 100)
        let limit = min(0.2, 18 * dt)
        return current + max(-limit, min(limit, target - current))
    }
}
