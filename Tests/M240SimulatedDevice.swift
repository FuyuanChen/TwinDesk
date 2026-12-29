// Linked instead of DesktopM240Device. No IOKit, TCC or cursor calls.
import Foundation

struct M240Report: Equatable {
    let dx, dy: Int
    let buttons: UInt8
    let wheel: Int
}

enum M240Hardware {
    static var rounds = 0
    static var access = "granted"
    static var ids: [UInt64] = [7]
    static func targets() -> [UInt64] { ids }
    static var fixture: String { ProcessInfo.processInfo.environment["M240_FIXTURE"] ?? "motion" }

    enum Reentry: String, CaseIterable {
        case cancelled, clipped, halfPoint, unstamped, nudge, incompleteNudge, longInward
        case orderedTail, inside, idle, vertical, inward, pressed, previous, localSeam
    }
    static var exclusiveTime = 0.0
    static var reentry: (mode: Reentry, sign: Int)? {
        let parts = fixture.split(separator: ".")
        guard parts.count == 2, let mode = Reentry(rawValue: String(parts[1])) else { return nil }
        return (mode, parts[0] == "left" ? -1 : 1)
    }
}

final class M240Activity {
    init?(id: UInt64, moved: @escaping (M240Report, Double) -> Void, lost: @escaping () -> Void) {
        guard id == 7 else { return nil }
        if let (mode, sign) = M240Hardware.reentry {
            if M240Hardware.rounds == 0 {
                moved(M240Report(dx: sign * 10, dy: 0, buttons: 0, wheel: 0), ProcessInfo.processInfo.systemUptime)
            } else if M240Hardware.rounds == 1 && mode != .idle {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.006) {
                    if mode == .nudge || mode == .incompleteNudge || mode == .longInward {
                        let inward = mode == .longInward ? 10 : mode == .incompleteNudge ? 2 : 1
                        for value in [-inward, mode == .longInward ? 10 : 1] {
                            moved(M240Report(dx: value * sign, dy: 0, buttons: 0, wheel: 0),
                                  ProcessInfo.processInfo.systemUptime)
                        }
                        return
                    }
                    let dx = mode == .vertical ? 0 : sign * (mode == .inward ? -10 : 10)
                    let frame = M240Report(dx: dx, dy: mode == .vertical ? 7 : 0,
                                           buttons: mode == .pressed ? 1 : 0, wheel: 0)
                    let stamp = mode == .previous ? M240Hardware.exclusiveTime : ProcessInfo.processInfo.systemUptime
                    moved(frame, mode == .unstamped ? 0 : stamp)
                }
            }
            return
        }
        if M240Hardware.fixture == "corner" {
            moved(M240Report(dx: -10, dy: -10, buttons: 0, wheel: 0), ProcessInfo.processInfo.systemUptime)
            moved(M240Report(dx: 0, dy: 8, buttons: 0, wheel: 0), ProcessInfo.processInfo.systemUptime)
            return
        }
        let sign = ["left", "tenLeft"].contains(M240Hardware.fixture) ? -1 : 1
        func approach() {
            let travel = ["left", "right", "tail", "tailInputs"].contains(M240Hardware.fixture)
            let ten = M240Hardware.fixture.hasPrefix("ten") || M240Hardware.fixture == "exactPush"
            let frame = M240Report(dx: sign * (ten ? 10 : travel ? 22 : 1), dy: travel || ten ? 0 : 1, buttons: 0, wheel: 0)
            moved(frame, ProcessInfo.processInfo.systemUptime)
        }
        if M240Hardware.fixture == "late" || (M240Hardware.fixture == "exactPush" && M240Hardware.rounds > 0) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.006) { approach() }
        } else { approach() }
    }
    @discardableResult func close() -> Bool { true }
}

final class M240Device {
    private(set) var valid = true
    init?(id: UInt64) { if id != 7 { return nil } }

    func drain() {}

    func seize(onReport deliver: @escaping (M240Report, TimeInterval) -> Void, onLost: @escaping () -> Void) -> Bool {
        func onReport(_ report: M240Report) { deliver(report, ProcessInfo.processInfo.systemUptime) }
        let mode = M240Hardware.fixture
        M240Hardware.rounds += 1
        if mode == "refuse" { return false }
        if mode == "stuckOpen" { signal(SIGTERM, SIG_IGN); raise(SIGSTOP) }
        let speedBurst = mode == "adaptiveBurst" || mode == "linearBurst"
        let delay = (speedBurst || mode == "delayedEdge" || mode == "wheelBurst") ? 0.120 : (mode == "timedBurst" ? 0.040 : 0.006)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard self?.valid == true else { return }
            if let (scenario, sign) = M240Hardware.reentry {
                guard M240Hardware.rounds == 1 else { return }
                // Start 8 pt into B, approach to 2. Test clock validity
                // independently of the release tail on exact returns.
                M240Hardware.exclusiveTime = ProcessInfo.processInfo.systemUptime
                onReport(M240Report(dx: -sign * 6, dy: 0, buttons: 0, wheel: 0))
                if scenario == .unstamped || scenario == .previous {
                    onReport(M240Report(dx: -sign * 2, dy: 0, buttons: 0, wheel: 0))
                    return
                }
                // Cross by 1. The next report is already in flight
                // while A requests release.
                onReport(M240Report(dx: -sign * 3, dy: 0, buttons: 0, wheel: 0))
                if scenario == .orderedTail {
                    // A starts 1 pt inside. Clip to 0 first, then move
                    // 2 pt inward. Applying the net delta would leave 0.
                    onReport(M240Report(dx: sign * 3, dy: 0, buttons: 0, wheel: 0))
                    onReport(M240Report(dx: -sign * 2, dy: 0, buttons: 0, wheel: 0))
                } else if scenario != .inside {
                    onReport(M240Report(dx: sign * (scenario == .clipped ? 2 : 1), dy: 0, buttons: 0, wheel: 0))
                }
                return
            }
            switch mode {
            case "wheelBurst":
                let end = ProcessInfo.processInfo.systemUptime
                for (index, count) in [1, 1, 1, 1, 1, -1].enumerated() {
                    deliver(M240Report(dx: 0, dy: 0, buttons: 0, wheel: count),
                            end - Double(5 - index) * 0.010)
                }
            case "adaptiveBurst", "linearBurst":
                // Drain 14 queued 125 Hz reports in one turn. A final wheel
                // event forces the last movement out ahead of a known marker.
                let end = ProcessInfo.processInfo.systemUptime
                for remaining in (1...14).reversed() {
                    deliver(M240Report(dx: 16, dy: 0, buttons: 0, wheel: 0),
                            end - Double(remaining) * 0.008)
                }
                deliver(M240Report(dx: 0, dy: 0, buttons: 0, wheel: 1), end)
            case "delayedEdge":
                // Two real timestamps arrive in a single read batch. The
                // final wheel is also a marker for an ordered movement flush.
                let end = ProcessInfo.processInfo.systemUptime
                deliver(M240Report(dx: -18, dy: 0, buttons: 0, wheel: 0), end - 0.096)
                deliver(M240Report(dx: -2, dy: 0, buttons: 0, wheel: 1), end)
            case "corner": break
            case "timedBurst":
                // Simulate a delayed drain of three 8 ms intervals with a button
                // transition and a slightly out-of-order clock reading.
                let start = ProcessInfo.processInfo.systemUptime - 0.032
                for (i, offset) in [0, 8, 16, 16, 15, 24].enumerated() {
                    let frame = M240Report(dx: i + 1, dy: -i, buttons: (2...3).contains(i) ? 1 : 0,
                                           wheel: i == 3 ? -1 : 0)
                    deliver(frame, start + Double(offset) / 1000)
                }
                for invalid in [0.0, -1, .nan, .infinity, start + 60] {
                    deliver(M240Report(dx: 7, dy: -6, buttons: 0, wheel: 0), invalid)
                }
            case "stale":
                deliver(M240Report(dx: 1, dy: 0, buttons: 1, wheel: 0), ProcessInfo.processInfo.systemUptime - 0.3)
            case "delayed":
                DispatchQueue.main.asyncAfter(deadline: .now() + 5.25) { [weak self] in
                    if self?.valid == true { onReport(M240Report(dx: 3, dy: 4, buttons: 0, wheel: 0)) }
                }
            case "unplug": onLost()
            case "crash": exit(71)
            case "hang": signal(SIGTERM, SIG_IGN); raise(SIGSTOP)
            case "idle", "drift", "trackpad", "settings", "escape": break
            case "exactPush":
                if M240Hardware.rounds == 1 {
                    onReport(M240Report(dx: 22, dy: 0, buttons: 0, wheel: 0))
                    onReport(M240Report(dx: -30, dy: 0, buttons: 0, wheel: 0))
                }
            case "ten", "tenLeft":
                let sign = mode == "tenLeft" ? 1 : -1
                onReport(M240Report(dx: 6 * sign, dy: 0, buttons: 0, wheel: 0))
                onReport(M240Report(dx: 10 * sign, dy: 20, buttons: 0, wheel: 0))
            case "left", "right", "tail", "tailInputs":
                let sign = mode == "left" ? 1 : -1
                onReport(M240Report(dx: 18 * sign, dy: 0, buttons: 0, wheel: 0))
                onReport(M240Report(dx: 10 * sign, dy: 20, buttons: 0, wheel: 0))
                if mode == "tail" || mode == "tailInputs" {
                    onReport(M240Report(dx: -3, dy: 1, buttons: 0, wheel: 0))
                    onReport(M240Report(dx: -4, dy: 2, buttons: 0, wheel: 0))
                    if mode == "tailInputs" {
                        onReport(M240Report(dx: 0, dy: 0, buttons: 1, wheel: 1))
                        onReport(M240Report(dx: 0, dy: 0, buttons: 0, wheel: 0))
                    }
                }
            default:
                onReport(M240Report(dx: -2048, dy: 2047, buttons: 7, wheel: -128))
                onReport(M240Report(dx: 0, dy: 0, buttons: 0, wheel: 127))
            }
        }
        return true
    }
    @discardableResult func close() -> Bool {
        if M240Hardware.fixture == "tail" { Thread.sleep(forTimeInterval: 0.008) }
        valid = false
        return M240Hardware.fixture != "closeError"
    }
}
