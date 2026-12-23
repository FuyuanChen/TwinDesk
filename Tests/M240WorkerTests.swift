import Foundation

@main struct WorkerTests {
    static var now: Double { ProcessInfo.processInfo.systemUptime }
    static func wait(_ c: @autoclosure () -> Bool, _ message: String) {
        let deadline = now + 4
        while !c() {
            precondition(now < deadline, message)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.002))
        }
    }
    static func main() {
        if CommandLine.arguments.dropFirst().first == M240Worker.flag { M240Worker.run() }
        var gate = M240Approach()
        precondition(!gate.accepts(-1, at: 0) && gate.accepts(0, at: 0))
        gate.observe(dx: 1, now: 0.1)
        precondition(!gate.accepts(-1, at: 0.11) && gate.accepts(1, at: 0.12))
        gate.observe(dx: 0, now: 0.2)
        precondition(!gate.accepts(1, at: 0.21))
        gate.observe(dx: -2, now: 0.3)
        precondition(gate.accepts(-1, at: 0.31))
        let report = M240Report(dx: -2048, dy: 2047, buttons: 7, wheel: -128)
        let bytes = M240Packet(.motion, UInt32.max, report).bytes
        let packet = M240Packet(bytes)!
        precondition(packet.report == report && packet.serial == UInt32.max && packet.op == .motion)
        for n in 0..<bytes.count { precondition(M240Packet(Array(bytes.prefix(n))) == nil) }
        for i in [0,1,3,5,7] {
            var bad = bytes
            bad[i] = 0x73
            precondition(M240Packet(bad) == nil)
        }
        print("PASS: private packet validation and relative edge direction, stale/trackpad rejection")
        var quiet = M240Silence()
        quiet.begin(1)
        precondition(quiet.check(5.99) == .waiting)
        precondition(quiet.check(6) == .quiet && quiet.check(6.1) == .waiting)
        precondition(quiet.check(120.99) == .waiting && quiet.check(121) == .expired)
        quiet.received()
        precondition(quiet.check(10000) == .waiting)
        print("PASS: quiet notice once, no-first-packet safety deadline and unlimited idle after first packet")
        let suite = "local.twindesk.mock." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let controller = M240Controller(defaults: defaults)
        let owner = NSObject(), second = NSObject()
        var reports = [M240Report]()
        var failures = 0
        func enter(_ direction: Int = 0) -> M240Entry {
            controller.begin(direction: direction, report: { reports.append($0) }, interrupted: { failures += 1 })
        }
        precondition(!controller.enabled)
        controller.register(owner, eligible: true)
        precondition(enter() == .ordinary)
        M240Hardware.access = "denied"
        controller.enabled = true
        precondition(enter() == .ordinary && !controller.isReady)
        M240Hardware.access = "granted"
        for ids: [UInt64] in [[], [7, 14]] {
            M240Hardware.ids = ids
            controller.enabled = true
            precondition(enter() == .ordinary && !controller.isReady)
        }
        print("PASS: disabled, denied, absent and ambiguous mice use ordinary capture")
        M240Hardware.ids = [7]
        func start(_ name: String) {
            controller.enabled = false
            setenv("M240_FIXTURE", name, 1)
            controller.enabled = true
            wait(controller.isReady, "worker failed to prepare: " + name)
        }
        controller.enabled = false
        setenv("M240_FIXTURE", "late", 1)
        controller.enabled = true
        precondition(enter() == .skip, "ordinary mode leaked during startup")
        wait(controller.isReady, "delayed worker failed to prepare")
        precondition(enter(1) == .exclusive && controller.active)
        wait(reports.count == 2, "no movement after late direction match")
        reports.removeAll()
        controller.end()
        precondition(controller.lastAttempt == "上次独占已释放")
        print("PASS: startup guard and matching a delayed first horizontal report")
        start("timedBurst")
        var times = [TimeInterval]()
        let beforeBurst = now
        precondition(controller.begin(direction: 0, report: { frame in
            reports.append(frame)
            times.append(controller.motionTime)
        }, interrupted: { preconditionFailure("unexpected burst interruption") }) == .exclusive)
        precondition(controller.motionTime == 0)
        wait(times.count == 11, "timed burst missing or repeated input")
        precondition(times.first! >= beforeBurst && times.last! <= now && times == times.sorted())
        for (stamp, ms) in zip(times, [0, 8, 16, 16, 16, 24]) {
            precondition(abs(stamp - times[0] - Double(ms) / 1000) < 1e-8, "IPC changed report cadence")
        }
        precondition(times[6] > times[5])
        precondition(reports.map(\.dx) == [1, 2, 3, 4, 5, 6, 7, 7, 7, 7, 7])
        precondition(reports.map(\.dy) == [0, -1, -2, -3, -4, -5, -6, -6, -6, -6, -6])
        precondition(reports.map(\.buttons) == [0, 0, 1, 1, 0, 0, 0, 0, 0, 0, 0])
        precondition(reports.map(\.wheel) == [0, 0, 0, -1, 0, 0, 0, 0, 0, 0, 0])
        controller.end()
        wait(controller.isReady, "timed burst did not release")
        reports.removeAll()
        print("PASS: batched IPC preserves callback spacing, ordered input and equal, reversed or invalid clocks")
        start("motion")
        precondition(enter(-1) == .skip && !controller.active)
        precondition(controller.lastAttempt?.contains("未匹配") == true)
        controller.register(second, eligible: true)
        controller.register(owner, eligible: false)
        for i in 1...40 {
            precondition(enter() == .exclusive && controller.active)
            wait(reports.count == i * 2, "missing or repeated motion packet")
            precondition(reports[i * 2 - 2] == report && reports.last?.wheel == 127)
            controller.end()
            precondition(!controller.active && !controller.isReady && controller.waitingLocally)
            wait(controller.isReady, "exclusive release did not restore shared listening")
            precondition(!controller.active && controller.isReady)
        }
        precondition(failures == 0)
        print("PASS: real parent/child IPC, 40 simulated acquisitions, movement/buttons/wheel and release")
        start("idle")
        precondition(enter() == .exclusive)
        let until = now + 1.6
        while now < until { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }
        precondition(controller.active && controller.isReady && failures == 0)
        controller.end()
        precondition(controller.lastAttempt?.contains("未收到鼠标数据") == true)
        // Immediate reacquisition cannot race the asynchronous ready reply.
        precondition(!controller.isReady && enter() == .exclusive && controller.active)
        controller.end()
        #if LAB_NO_FORCE
        let openCases = ["refuse"]
        let failureCases = ["unplug", "crash", "idle"]
        print("SKIP: blocked open and frozen simulated child require forced termination")
        #else
        let openCases = ["stuckOpen", "refuse"]
        let failureCases = ["unplug", "crash", "hang", "idle"]
        #endif
        func verifyRecovery(_ reason: String) {
            precondition(enter() == .skip && controller.waitingLocally, "ordinary capture during recovery")
            let t = now
            wait(controller.isReady, reason)
            precondition(now - t < 2 && !controller.active)
            controller.enabled = false
            wait(enter() == .ordinary, "fallback before stuck child exits")
        }
        start("stale")
        var staleInterruptions = 0
        precondition(controller.begin(direction: 0, report: { _ in
            preconditionFailure("stale input replayed")
        }, interrupted: { staleInterruptions += 1 }) == .exclusive)
        wait(!controller.active, "stale callback incorrectly re-dated on send")
        precondition(staleInterruptions == 1 && controller.motionTime == 0)
        verifyRecovery("stale input did not rearm")
        print("PASS: stale callbacks interrupt once, never replay and release before rearming")
        for mode in openCases {
            start(mode)
            let began = now
            precondition(enter() == .skip && now - began < 0.5 && !controller.active)
            if mode == "stuckOpen" { precondition(enter() == .skip) }
            verifyRecovery("failed open did not rearm")
        }
        start("closeError")
        precondition(enter() == .exclusive)
        controller.end()
        precondition(!controller.isReady && !controller.active)
        verifyRecovery("failed close did not retire worker")
        for mode in failureCases {
            start(mode)
            let before = failures
            precondition(enter() == .exclusive)
            // Simulate the parent being unable to send heartbeats.
            if mode == "idle" { Thread.sleep(forTimeInterval: 1.8) }
            wait(!controller.active, "watchdog failed: " + mode)
            precondition(!controller.isReady && failures == before + 1)
            verifyRecovery("fallback never recovered")
        }
        print("PASS: heartbeat, open rejection, failed close, disconnect, voluntary child exit, stalled parent and guarded recovery")
        #if !LAB_NO_FORCE
        print("PASS: blocked open and frozen child")
        #endif
        let expectedFailures = failureCases.count
        precondition(failures == expectedFailures)
        start("idle")
        precondition(enter() == .exclusive)
        let silentDeadline = now + 7
        while controller.active && now < silentDeadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        }
        precondition(controller.active && controller.isReady && failures == expectedFailures)
        precondition(controller.status.contains("首次移动"))
        controller.end()
        wait(controller.isReady, "quiet release stalled")
        start("delayed")
        reports.removeAll()
        precondition(enter() == .exclusive)
        let delayedDeadline = now + 7
        while reports.isEmpty && now < delayedDeadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        precondition(controller.active && reports == [M240Report(dx: 3, dy: 4, buttons: 0, wheel: 0)])
        precondition(!controller.status.contains("首次移动") && failures == expectedFailures)
        let afterFirst = now + 5.5
        while now < afterFirst { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02)) }
        precondition(controller.active && controller.isReady && failures == expectedFailures)
        controller.end()
        print("PASS: idle 7s, first packet after 5.25s, continued idle and clean re-entry")
        start("idle")
        precondition(enter() == .exclusive)
        controller.register(second, eligible: false)
        precondition(failures == expectedFailures + 1 && !controller.active && !controller.isReady)
        controller.enabled = false
        wait(enter() == .ordinary, "disconnect cleanup")
    }
}
