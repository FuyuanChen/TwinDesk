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
    private var confidence: CGFloat = 1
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
        confidence = 1
        extendEndpoints()
    }

    // A validated approach already tells us how fast A moved on this
    // stroke. Keep that observation local to the stream until three
    // consistent approaches qualify a persistent band. Disagreement in
    // the same band, or an established profile, takes precedence.
    func forStroke(_ sample: (speed: Double, gain: CGFloat)?) -> Self {
        guard learned == 0, let sample else { return self }
        let index = Self.cuts.firstIndex(where: { sample.speed < $0 }) ?? Self.cuts.count
        let band = bands[index]
        // A single extreme slope needs corroboration. A bucket cut must
        // not make contradictory measurements of one speed look distinct.
        guard let recent = band.last, recent.speed == sample.speed, recent.gain == sample.gain,
              bands.enumerated().allSatisfy({ i, history in
                  history.allSatisfy { other in
                      let nearby = abs(other.speed - recent.speed) <= 0.12 * max(other.speed, recent.speed)
                      return (i != index && !nearby) || abs(other.gain - recent.gain) <= max(0.08, recent.gain * 0.12)
                  }
              })
        else { return self }
        // Fade the influence of outliers rather than dropping from the
        // measured value to the default at a single rounding boundary.
        let base = Self.coldGain(at: recent.speed)
        let delta = recent.gain - base
        let confidence = min(1, max(0, (0.75 - abs(delta)) / 0.25))
        guard confidence > 0 else { return self }
        var local = self
        local.confidence = confidence
        local.curve = [recent]
        local.extendEndpoints()
        return local
    }

    private mutating func extendEndpoints() {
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

    private static func coldGain(at speed: Double) -> CGFloat {
        let t = max(0, min(1, (speed - 225) / 1775))
        return 1 + 0.5 * t * t * (3 - 2 * t)
    }

    func gain(at speed: Double) -> CGFloat {
        guard let first = curve.first else { return Self.coldGain(at: speed) }
        let fitted = interpolate(at: speed, startingAt: first)
        guard confidence < 1 else { return fitted }
        let base = Self.coldGain(at: speed)
        return base + confidence * (fitted - base)
    }

    private func interpolate(at speed: Double, startingAt first: Sample) -> CGFloat {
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
    private var lastLength: Double?
    private var interval: Double?
    private var period: Double?
    private var run = 0

    init(_ profile: M240SpeedProfile, entryTime: TimeInterval? = nil) {
        self.profile = profile
        self.entryTime = entryTime.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
    }

    private mutating func updateCadence(length: Double, at time: Double, tolerance: Double) {
        defer { lastLength = length }
        // Equal-length runs let us estimate cadence without turning FIFO
        // jitter into changes in pointer gain. Pair intervals to cancel
        // alternating latency, including two reports with the same stamp.
        if let last, lastLength == length, time - last <= 0.050 + tolerance {
            let elapsed = time - last
            if let interval {
                let pair = (elapsed + interval) * 0.5
                if pair >= 0.001 - tolerance {
                    // When two consecutive periods agree on a new cadence,
                    // follow the pace change instead of dragging stale speed.
                    if let old = period, abs(elapsed - interval) <= pair * 0.15 + 2 * tolerance,
                       max(old, pair) + 2 * tolerance >= 1.5 * min(old, pair) {
                        period = pair
                    } else {
                        period = period.map { $0 + (pair - $0) * 0.25 } ?? pair
                    }
                } else {
                    // Three or more bunched reports have no usable pair
                    // cadence. Fall back to total counts in a timed window.
                    run = 0
                    period = nil
                }
            }
            interval = elapsed
            run = min(8, run + 1)
        } else {
            interval = nil
            period = nil
            run = 1
        }
    }

    mutating func scale(dx: Int, dy: Int, at time: Double, current: CGFloat) -> CGFloat {
        guard dx != 0 || dy != 0, time.isFinite, time > 0 else { return current }
        if let last, time < last { return current }
        let length = hypot(Double(dx), Double(dy))
        let priorLength = lastLength
        let tolerance = max(1e-9, time.ulp)
        updateCadence(length: length, at: time, tolerance: tolerance)
        // An exclusive callback can predate stream creation. Entry is only
        // an idle reference until the first sample, never a sample itself.
        // Two uptime readings can lose one ULP at the 80 ms boundary.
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
        let prior = segment
        let travel = distance
        segment = (distance, dt)
        window = time
        distance = 0
        let previousSpeed = speed ?? instant
        var filtered = previousSpeed + (instant - previousSpeed) * (1 - exp(-dt / 0.010))
        speed = filtered
        guard !protected else { return current }
        var fall = min(0.2, 18 * dt)
        var rise = fall
        if let prior, let priorLength {
            let span = max(dt, prior.seconds)
            let rate = (travel + prior.length) / (dt + prior.seconds)
            // Both the per-report counts and the complete time windows
            // must agree on a large step. A timing gap alone is not one.
            let step = span <= 0.020 + tolerance && abs(dt - prior.seconds) <= 0.15 * span + 2 * tolerance
                && max(length, priorLength) >= 2.5 * min(length, priorLength)
                && max(travel, prior.length) >= max(6, 2.5 * min(travel, prior.length))
                && (length > priorLength) == (travel > prior.length)
            // Include a two-count diagonal at 125 Hz (~354 counts/s).
            let fine = max(travel, prior.length) <= 8 && travel + prior.length <= 375 * (dt + prior.seconds + tolerance)
                && dt <= 0.032 + tolerance && prior.seconds < 0.080
            if run >= 8, let period {
                filtered = min(32_000, length / period)
            } else if step {
                filtered = min(32_000, travel / dt)
            } else if fine && filtered > max(375, 1.25 * rate) {
                // Don't bias ordinary low-speed quantization downward.
                filtered = rate
            }
            // Shed stale acceleration quickly on small corrections. Limit
            // the extra braking on a large report to two points of travel.
            if fine || step { fall = max(fall, min(0.75, 2 / travel)) }
            if step {
                rise = max(rise, min(0.75, 96 * dt))
            } else if span <= 0.020 + tolerance, length >= 6, length > priorLength,
                      travel > prior.length, filtered > 1.25 * previousSpeed {
                // A gradual acceleration out of a turn can span several
                // reports. A shorter interval alone must not raise the cap.
                rise = min(0.35, 36 * dt)
            }
            speed = filtered
        } else if first == nil, let priorLength, dt <= 0.020 + tolerance,
                  travel == length, min(length, priorLength) >= 6,
                  max(length, priorLength) <= 1.5 * min(length, priorLength) {
            // After rest the first large report has no usable timing.
            // A second comparable one now confirms the faster stroke.
            rise = max(rise, min(0.75, 96 * dt))
        }
        // Remove uptime subtraction noise at curve knots. An infinitesimal
        // gain error can tip a half-point to a different wire coordinate.
        let target = profile.gain(at: (filtered * 100).rounded() / 100)
        return current + max(-fall, min(rise, target - current))
    }
}
