import Foundation

/// Created only by a menu action, discarded on opt-out or quit. Counts and
/// coarse buckets stay on A's main queue. No per-event log or persistent ID.
final class M240Metrics {
    enum EmergencySource { case directed, carbon, capture }
    enum Return { case edge, escape, pointer, drift, timeout, worker, system, configuration, session, aborted }
    enum Estimate {
        case calibrated, unit, reentry, uncertain
        case noSamples, invalid, noAnchor, reversed, short, uncertainBoundary
    }

    private(set) var grants = 0
    private(set) var manualGrants = 0
    private(set) var starts = 0
    var learnedBands = 0
    var speedSamples = 0
    private(set) var adaptiveReports = 0
    private(set) var fixedReports = 0
    private(set) var motionTimes = [0, 0, 0]
    func motion(delay: Double, adaptive: Bool) {
        if adaptive { adaptiveReports += 1 } else { fixedReports += 1 }
        motionTimes[delay < 0.004 ? 0 : delay < 0.012 ? 1 : 2] += 1
    }
    private(set) var manualStarts = 0
    private(set) var firstReports = 0
    private(set) var suppressed = 0
    private(set) var estimates = [Estimate: Int]()
    private(set) var returns = [Return: Int]()
    private(set) var emergencies = [EmergencySource: Int]()
    private(set) var gains = [0, 0, 0]
    private(set) var overflow = [0, 0, 0]
    private(set) var grantTimes = [0, 0, 0]
    private(set) var firstTimes = [0, 0, 0]
    private(set) var readyTimes = [0, 0, 0]
    private var grantTime: Double?
    private var releaseTime: Double?

    func granted(manual: Bool, requested: Double, now: Double) {
        grants += 1
        if manual { manualGrants += 1 }
        grantTimes[now - requested < 0.010 ? 0 : now - requested < 0.025 ? 1 : 2] += 1
        grantTime = now
    }
    func started(_ estimate: Estimate?, gain: CGFloat, extra: CGFloat) {
        starts += 1
        guard let estimate else { manualStarts += 1; return }
        estimates[estimate, default: 0] += 1
        switch estimate {
        case .calibrated, .unit, .reentry, .uncertain:
            gains[gain < 1 ? 0 : gain == 1 ? 1 : 2] += 1
            overflow[extra == 0 ? 0 : extra <= 8 ? 1 : 2] += 1
        default: break
        }
    }
    func receivedFirst(now: Double) {
        guard let grantTime else { return }
        self.grantTime = nil
        firstReports += 1
        firstTimes[now - grantTime < 0.025 ? 0 : now - grantTime < 5 ? 1 : 2] += 1
    }
    func released(now: Double, ignored: Int) {
        suppressed += ignored
        releaseTime = now
    }
    func ready(now: Double) {
        guard let releaseTime else { return }
        self.releaseTime = nil
        readyTimes[now - releaseTime < 0.010 ? 0 : now - releaseTime < 0.035 ? 1 : 2] += 1
    }
    func workerStopped() { releaseTime = nil }
    func returned(_ reason: Return) {
        grantTime = nil
        returns[reason, default: 0] += 1
    }
    func emergency(_ source: EmergencySource) { emergencies[source, default: 0] += 1 }
}
