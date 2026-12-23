import AppKit
import Foundation

@main
struct Probe {
    static let help = """
    HIDProbe inventory | preflight
    HIDProbe focus-check | demo | watchdog-test
    HIDProbe seize <registryID> <left|right|now> <1...10 seconds> <none|until|quartz>
    Only 'seize' can exclusively open the specified external mouse. Use a spare
    mouse and keep an independent trackpad. No clicks or keys are forwarded.
    """
    static func main() {
        setbuf(stdout, nil)
        let result: Int32
        do { result = try run(Array(CommandLine.arguments.dropFirst())) }
        catch { print("STOP \(error)"); result = 77 }
        if !Runtime.supervised { print("probe_exit=\(result)") }
        exit(result)
    }

    static func run(_ args: [String]) throws -> Int32 {
        if args.isEmpty || (args.count == 1 && args[0].hasPrefix("-psn_")) {
            return Setup.run()
        }
        switch args.first {
        case "inventory" where args.count == 1:
            let devices = try Registry.devices()
            print("input_monitoring=\(Registry.listenAccess) mouse_interfaces=\(devices.count)")
            for d in devices {
                if !d.isM240 {
                    print("EXCLUDED bus=\(d.bus) reason=\(d.rejection ?? "other-model")")
                } else {
                    print("CANDIDATE profile=M240B registryID=0x\(String(d.id, radix: 16)) element_check=pending")
                }
            }
            print("external_candidates=\(devices.filter { $0.isM240 }.count) opens=0")
            return 0
        case "preflight" where args.count == 1:
            // No IOHIDDeviceOpen, input callbacks, cursor changes or trial.
            let matches = try Registry.devices().filter { $0.isM240 }
            guard matches.count == 1, let target = matches.first else {
                throw Failure("expected one LOGI M240 B, matched \(matches.count)")
            }
            let mouse = try ExclusiveMouse(id: target.id)
            try mouse.revalidate()
            print("profile=M240B element_check=passed input_monitoring=granted opens=0 callbacks=0")
            return 0
        case "demo" where args.count <= 1, "focus-check" where args.count == 1:
            return try preview(short: args.first == "focus-check")
        case "watchdog-test" where args.count == 1:
            // A throwaway child stops itself before any AppKit or HID use.
            if Runtime.supervised {
                signal(SIGTERM, SIG_IGN)
                Runtime.beginTimedSection()
                raise(SIGSTOP)
                return 1
            }
            guard try Runtime.supervise(args, limit: 5, holdLimit: 0.6) == 124 else { return 1 }
            print("PASS: stopped test child reaped by parent; physical device recovery unverified")
            return 0
        case "seize" where args.count == 5:
            let token = args[1].lowercased()
            let raw = token.hasPrefix("0x") ? UInt64(token.dropFirst(2), radix: 16) : UInt64(token)
            guard let id = raw, id > 0, let edge = StartEdge(rawValue: args[2]),
                  let seconds = Int(args[3]), (1...10).contains(seconds), let mode = VisualMode(rawValue: args[4])
            else { print(help); return 64 }
            if !Runtime.supervised {
                let rc = try Runtime.supervise(args, limit: Double(seconds) + (edge == .now ? 5 : 18),
                                               holdLimit: Double(seconds) + 1)
                if rc >= 124 { print("STOP worker interrupted, physical recovery UNVERIFIED") }
                return rc
            }
            return try live(id: id, edge: edge, seconds: seconds, method: mode)
        default: print(help); return 64
        }
    }

    static func desktop() throws -> Observer {
        let observer = Observer()
        _ = NSApplication.shared
        if NSApp.activationPolicy() != .accessory {
            guard NSApp.setActivationPolicy(.accessory) else { throw Failure("accessory activation policy unavailable") }
        }
        guard observer.original != nil else { throw Failure("foreground identity unavailable") }
        guard observer.original != getpid() else { throw Failure("probe was launched in foreground") }
        guard !observer.sample().activated else { throw Failure("foreground changed during startup") }
        return observer
    }

    static func preview(short: Bool) throws -> Int32 {
        let observer = try desktop()
        let panel = ReceiverPanel()
        defer { panel.dismiss() }
        let start = Runtime.now
        let sample = observer.sample()
        guard let trial = Trial(edge: .now, initial: sample, now: start, seconds: short ? 1 : 6) else {
            throw Failure("desktop locked, secure or unavailable")
        }
        // With a synthetic source no HID device is opened and no system
        // cursor change is requested. Inspect focus separately from motion.
        trial.acquire(open: { true }, release: { true })
        panel.present()
        var frames = 0
        let stop = start + (short ? 0.75 : 5)
        var hit = false
        while Runtime.now < stop && trial.reason == nil && !observer.cancelled {
            let now = Runtime.now
            let t = (now - start) * (short ? 8 : 2.7)
            let dx = Int((720 + 540 * sin(t) - trial.receiver.x).rounded())
            let dy = Int((450 + 290 * sin(t * 2) - trial.receiver.y).rounded())
            trial.receive(.x, by: dx, now: now)
            trial.receive(.y, by: dy, now: now)
            let real = observer.sample()
            // No claim about isolation: the real pointer remains free.
            trial.observe(Sample(point: trial.origin, front: real.front, activated: real.activated,
                                 interrupted: real.interrupted), now: now)
            Runtime.draw(panel, trial: trial, preview: true)
            if panel.isVisible { hit = true }
            if panel.isKeyWindow || panel.isMainWindow { trial.stop(.focusChanged) }
            frames += 1
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 1.0 / 60))
        }
        panel.dismiss()
        Runtime.pump()
        let final = observer.sample()
        let ok = !observer.cancelled && hit && frames > 2 && trial.reason == nil &&
                 !observer.focusChanged && !final.activated && final.front == trial.front
        trial.finish()
        print("\(ok ? "PASS" : "FAIL") preview_frames=\(frames) nonactivating=\(ok) synthetic_motion_only=true hid_opens=0 system_cursor=untouched")
        return ok ? 0 : 1
    }

    static func waitForStart(_ observer: Observer, edge: StartEdge) throws {
        let start = Runtime.now
        let screens = NSScreen.screens.map(\.frame)
        guard !screens.isEmpty else { throw Failure("no display") }
        var gate = EntryGate(edge: edge, screens: screens)
        while Runtime.now - start < 15 {
            let state = observer.sample()
            guard !observer.cancelled && !state.activated && !state.interrupted && Runtime.supervised else {
                throw Failure("arming cancelled")
            }
            if gate.hit(point: NSEvent.mouseLocation, buttons: NSEvent.pressedMouseButtons,
                        elapsed: Runtime.now - start) { return }
            Runtime.pump()
        }
        throw Failure("no fresh edge crossing within 15s")
    }

    static func live(id: UInt64, edge: StartEdge, seconds: Int, method: VisualMode) throws -> Int32 {
        let mouse = try ExclusiveMouse(id: id)
        let observer = try desktop()
        let panel = ReceiverPanel()
        let visual = CursorRequest()
        print("ARMED edge=\(edge.rawValue) duration=\(seconds)s method=\(method.rawValue) priority=background")
        try waitForStart(observer, edge: edge)
        try mouse.revalidate()
        let initial = observer.sample()
        let started = Runtime.now
        guard NSEvent.pressedMouseButtons == 0,
              let trial = Trial(edge: edge, initial: initial, now: started, seconds: Double(seconds)) else {
            throw Failure("lost foreground, cursor or desktop")
        }
        // Independent cleanup for device and appearance, including signals.
        guard Runtime.supervised && !observer.cancelled else { throw Failure("cancelled before open") }
        // If the supervisor also disappears, bound a worker stuck inside an OS call.
        signal(SIGALRM, SIG_DFL)
        alarm(UInt32(seconds + 2))
        defer { alarm(0) }
        Runtime.beginTimedSection()
        trial.acquire(open: { mouse.open(for: trial) }, release: { mouse.close() })
        let openMS = (Runtime.now - started) * 1000
        defer { trial.finish(); visual.restore(); panel.dismiss() }
        guard trial.reason == nil else { throw Failure("open refused: " + (mouse.openCode.map(hex) ?? "not attempted")) }
        trial.observe(observer.sample(), now: Runtime.now)
        if trial.reason == nil {
            trial.recordVisualRequest(visual.start(method))
            panel.present()
        }
        var redraw = 0.0
        while trial.reason == nil {
            if observer.cancelled || !Runtime.supervised { trial.stop(.cancelled); break }
            let now = Runtime.now
            trial.observe(observer.sample(), now: now)
            if panel.isKeyWindow || panel.isMainWindow { trial.stop(.focusChanged) }
            if now >= redraw && trial.reason == nil {
                Runtime.draw(panel, trial: trial)
                redraw = now + 1.0 / 60
            }
            if trial.reason == nil { Runtime.pump() }
        }
        trial.observe(observer.sample(), now: Runtime.now)
        trial.finish()
        let shown = visual.restore()
        panel.dismiss()
        Runtime.pump()
        let final = observer.sample()
        let focusOK = !observer.focusChanged && !final.activated && final.front == trial.front
        print("mode=hardware open=\(mouse.openCode.map(hex) ?? "missing") close=\(mouse.closeCode.map(hex) ?? "missing") open_ms=\(String(format: "%.2f", openMS))")
        print("stop=\(trial.reason?.rawValue ?? "unknown") xy_values=\(trial.receiver.samples) travel_counts=\(trial.receiver.travel) checks=\(trial.checks) max_drift_pt=\(trial.maxDrift) unchanged_focus=\(focusOK)")
        print("up_observed=\(trial.sawUp) down_observed=\(trial.sawDown) overshoot_counts=\(trial.receiver.overshoot)")
        print("hide=\(trial.visual) restore_request_ok=\(shown) screen_visibility=UNVERIFIED post_release_motion=UNVERIFIED")
        guard shown && focusOK && trial.isolationObserved else {
            print("FAIL or insufficient evidence of coordinate isolation")
            return 1
        }
        print("OBSERVED: relative input and stable sampled A coordinates. Independent optical evidence required.")
        return 0
    }
}
