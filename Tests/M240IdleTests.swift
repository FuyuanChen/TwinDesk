// Optional two-minute check. Link M240SimulatedDevice instead of IOKit.
// Compile with -D LAB_NO_FORCE. This process and its worker exit normally.
import Foundation

#if !LAB_NO_FORCE
#error("Idle observation requires cooperative shutdown")
#endif

@main struct M240IdleTests {
    static var now: Double { ProcessInfo.processInfo.systemUptime }
    static func wait(_ done: @autoclosure () -> Bool, until deadline: Double) {
        while !done() {
            precondition(now < deadline, "timed out")
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        }
    }
    static func main() {
        if CommandLine.arguments.dropFirst().first == M240Worker.flag { M240Worker.run() }
        let cycles = CommandLine.arguments.contains("--cycles")
        let afterFirst = CommandLine.arguments.contains("--after-first")
        setenv("M240_FIXTURE", cycles || afterFirst ? "motion" : "idle", 1)
        let suite = "local.twindesk.mock." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let control = M240Controller(defaults: defaults)
        let sender = NSObject()
        var exits = 0
        func begin() -> M240Entry {
            control.begin(direction: 0, report: { _ in fatalError("unexpected movement") }, interrupted: { exits += 1 })
        }
        let stats = M240Metrics()
        control.metrics = stats
        control.enabled = true
        control.register(sender, eligible: true)
        wait(control.isReady, until: now + 5)
        if afterFirst {
            var reports = 0
            precondition(control.begin(direction: 0, report: { _ in reports += 1 },
                                       interrupted: { exits += 1 }) == .exclusive)
            wait(reports == 2, until: now + 1)
            let start = now
            while control.active && now - start < 180 {
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.03))
            }
            precondition(now - start >= 180 && control.active && reports == 2 && exits == 0)
            precondition(stats.firstReports == 1 && stats.firstTimes.reduce(0, +) == 1)
            control.end()
            wait(control.isReady, until: now + 1)
            precondition(begin() == .exclusive && !control.expired)
            control.end()
            wait(control.isReady, until: now + 1)
            control.register(sender, eligible: false)
            control.enabled = false
            wait(begin() == .ordinary, until: now + 2)
            precondition(stats.readyTimes.reduce(0, +) == 2 && exits == 0)
            print("PASS: 180s idle after first reports, one first-packet count, same worker reusable")
            return
        }
        if cycles {
            var frames = 0
            for i in 1...1000 {
                let result = control.begin(direction: 0, report: { frame in
                    if frames.isMultiple(of: 2) {
                        precondition(frame == M240Report(dx: -2048, dy: 2047, buttons: 7, wheel: -128))
                    } else {
                        precondition(frame == M240Report(dx: 0, dy: 0, buttons: 0, wheel: 127))
                    }
                    frames += 1
                }, interrupted: { exits += 1 })
                precondition(result == .exclusive && control.active)
                wait(frames == i * 2, until: now + 1)
                precondition(control.end() == .zero && !control.active)
                precondition(control.suppressedTail == 0 && exits == 0)
            }
            wait(control.isReady, until: now + 1)
            control.register(sender, eligible: false)
            control.enabled = false
            wait(begin() == .ordinary, until: now + 2)
            precondition(frames == 2000 && exits == 0)
            precondition(stats.grants == 1000 && stats.manualGrants == 1000 && stats.firstReports == 1000)
            precondition(stats.grantTimes.reduce(0, +) == 1000 && stats.readyTimes.reduce(0, +) == 1000)
            print("METRIC grants under 10/25ms or longer \(stats.grantTimes), ready under 10/35ms or longer \(stats.readyTimes)")
            print("PASS: 1000 IPC acquisitions, 2000 ordered reports and 1000 clean releases")
            return
        }
        let start = now
        precondition(begin() == .exclusive)
        wait(control.status.contains("首次移动"), until: start + 7)
        precondition(control.active && now - start >= 5)
        wait(!control.active, until: start + 124)
        let duration = now - start
        precondition(control.expired && stats.firstReports == 0)
        precondition(duration >= 120 && exits == 1 && control.lastAttempt?.contains("两分钟") == true)
        wait(control.isReady, until: now + 1)
        precondition(begin() == .exclusive && control.active)
        control.end()
        wait(control.isReady, until: now + 1)
        control.register(sender, eligible: false)
        control.enabled = false
        wait(begin() == .ordinary, until: now + 2)
        precondition(!control.active && !control.isReady && exits == 1)
        precondition(!control.expired && stats.readyTimes.reduce(0, +) == 2)
        print("PASS: no early idle exit, one safety release, shared ready and immediate reuse")
        print(String(format: "METRIC first_report_limit %.3f seconds", duration))
    }
}
