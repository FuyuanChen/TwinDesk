import AppKit
import Carbon.HIToolbox

// Separate executable. Link the production DesktopCapture, DesktopHandoff,
// DesktopStream and real NSPanel. Replace the hardware, tap and transport,
// so a regression can neither take over the test host nor send it input.
enum DesktopCaptureSystem {
    static var simulated: [CaptureScreen]?
    static func screens() -> [CaptureScreen] { simulated ?? CaptureScreen.current() }
    static func stillValid(_ screen: CaptureScreen) -> Bool {
        if let simulated { return simulated.contains(screen) }
        return CGDisplayIsActive(screen.id) != 0 && CGDisplayBounds(screen.id) == screen.bounds
    }
    static var mouseLocation = CGPoint.zero
    static let buttons = 0
    static var secure = false
    static var blocker: DesktopHandoff.Failure?
    static var enabled = true
    static var initiallyCovered = false
    static var refusePin = false
    static var position = CGPoint.zero
    static var pins = [CGPoint]()
    static var returns = [CGPoint]()
    static var temporaryHide = false
    static var quartzHide = false
    static var allowHide = false
    static var currentPanel: DesktopCursorPanel?
    static weak var tap: DesktopHandoff?

    static let pointer = DesktopPointerLock(setHidden: { hidden in
        guard allowHide else { return false }
        quartzHide = hidden
        return true
    }, associate: { connected in
        precondition(connected, "background capture must not detach the user")
        return true
    }, warp: {
        returns.append($0)
        position = $0
        return true
    }, schedule: { _, _ in fatalError("unexpected recovery") })

    static func start(_ handoff: DesktopHandoff) -> DesktopHandoff.Failure? {
        if let blocker { return blocker }
        tap = handoff
        return nil
    }

    static func active(_ handoff: DesktopHandoff) -> Bool {
        enabled && tap === handoff && handoff.entryPoint != nil
    }

    static func anchor(on screen: CaptureScreen) -> DesktopCursorAnchor? {
        DesktopCursorAnchor(on: screen, read: { position }, warp: {
            pins.append($0)
            if refusePin { return false }
            position = $0
            return true
        })
    }

    static func panel(on screen: CaptureScreen, at point: CGPoint) -> DesktopCursorPanel? {
        let result = DesktopCursorPanel(on: screen, at: point, selectCursor: { _ in })
        result?.ignoresMouseEvents = initiallyCovered
        currentPanel = result
        return result
    }

    static func hideUntilMoved(_ value: Bool) { temporaryHide = value }
}

final class Session {
    let desktopSize = CGSize(width: 1440, height: 901)
    var frames = [Frame]()
    var receiverPosition: CGPoint?
    private lazy var output = DesktopOutput { [weak self] event in
        if event.type == .mouseMoved { self?.receiverPosition = event.location }
    }
    func send(_ frame: Frame) {
        frames.append(frame)
        if case .desktop(let input) = frame { precondition(output.apply(input)) }
        if frame == .leave { output.releaseAll() }
    }
    func disconnect() { fatalError("unexpected disconnect") }
    func stop(_ message: String) { fatalError(message) }
}

final class DesktopCapsLock {
    let pending = false
    let failed = false
    func begin(_ flags: NSEvent.ModifierFlags) -> NSEvent.ModifierFlags { [] }
    func receive(_ event: NSEvent) -> Bool { false }
    func tick() {}
    func end(allowRestore: Bool) {}
}

final class DesktopEdgeWatcher {
    static weak var current: DesktopEdgeWatcher?
    var crossing = M240Travel()
    let outerScreen: CaptureScreen
    let reached: (DesktopEdgeWatcher, CaptureScreen) -> Void
    init(side: DesktopSide, screens: [CaptureScreen], returnedAt: TimeInterval?,
         verifiedReentry: Bool = false, reached: @escaping (DesktopEdgeWatcher, CaptureScreen) -> Void) {
        // The primary display can have an internal seam on either side.
        outerScreen = screens.min {
            side == .left ? $0.frame.minX < $1.frame.minX : $0.frame.maxX > $1.frame.maxX
        }!
        self.reached = reached
        Self.current = self
    }
    func stop() { if Self.current === self { Self.current = nil } }
}

@main struct CaptureHandoffTests {
    typealias Device = DesktopCaptureSystem
    enum Scenario: CaseIterable { case covered, intermittent, escape, disabled, refusedPin, secure, permission, stop }

    static func waitFor(_ condition: @autoclosure () -> Bool) {
        let deadline = ProcessInfo.processInfo.systemUptime + 3
        while !condition() {
            precondition(ProcessInfo.processInfo.systemUptime < deadline, "window or transfer timed out")
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.005))
        }
    }

    static func exercise(_ scenario: Scenario, side: DesktopSide, hidden: Bool) {
        let sign: Int64 = side == .left ? 1 : -1
        Device.pins = []
        Device.returns = []
        Device.enabled = true
        Device.secure = false
        Device.blocker = nil
        Device.refusePin = false
        Device.allowHide = side == .right
        Device.initiallyCovered = scenario == .covered
        let session = Session()
        let capture = DesktopCapture(session: session, side: side, backgroundEnabled: true)
        var states = [Bool]()
        var errors = [DesktopHandoff.Failure]()
        capture.changed = { states.append($0) }
        capture.activationFailed = { errors.append($0) }
        capture.start()
        let watcher = DesktopEdgeWatcher.current!
        let screen = watcher.outerScreen
        let frame = screen.frame
        let box = screen.bounds
        let entry = CGPoint(x: side == .left ? box.minX : box.maxX - 1, y: box.midY)
        Device.position = entry
        Device.mouseLocation = CGPoint(x: side == .left ? frame.minX : frame.maxX - 1, y: frame.midY)
        watcher.reached(watcher, screen)
        let transfer = Device.tap!
        let panel = Device.currentPanel!
        precondition(states == [true] && capture.engaged && !session.frames.isEmpty)
        precondition(Device.pins.isEmpty && Device.returns.isEmpty && Device.position == entry)
        precondition(Device.quartzHide != Device.temporaryHide && !NSApp.isActive && NSApp.isHidden == hidden)
        if !Device.initiallyCovered { waitFor(panel.ownsPoint) }
        precondition(!panel.isMainWindow && !panel.isKeyWindow)
        capture.resignFocus()
        let source = CGEventSource(stateID: .privateState)!
        func move(_ dx: Int64) {
            let event = CGEvent(mouseEventSource: source, mouseType: .mouseMoved,
                                mouseCursorPosition: entry, mouseButton: .left)!
            event.flags = []
            event.setIntegerValueField(.mouseEventDeltaX, value: dx * sign)
            event.setDoubleValueField(.eventUnacceleratedPointerMovementX, value: Double(dx * sign) / 3)
            transfer.forward(NSEvent(cgEvent: event)!)
        }
        move(-10)
        precondition(capture.engaged && Device.position == entry)
        var expectedError: DesktopHandoff.Failure?
        var inset: CGFloat = side == .left ? 14 : 13
        switch scenario {
        case .intermittent, .covered:
            // Reproduce 1.0.8: even one missed hit used to send .leave and
            // leave the physical arrow in the middle of A. Keep forwarding.
            panel.ignoresMouseEvents = true
            waitFor(!panel.ownsPoint)
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.065))
            move(-10)
            precondition(capture.engaged && states == [true] && Device.position == entry)
            waitFor(session.receiverPosition?.x == (side == .left ? 1399 : 40))
            precondition(!session.frames.contains(.leave))
            if scenario == .intermittent {
                panel.ignoresMouseEvents = false
                waitFor(panel.ownsPoint)
            }
            move(38)
            waitFor(session.receiverPosition?.x == (side == .left ? 1437 : 2))
            move(10)
            precondition(session.receiverPosition?.x == (side == .left ? 1439 : 0))
            inset = 8
        case .escape: transfer.finish(.returnLocal)
        case .disabled: Device.enabled = false; expectedError = .disabled
        case .refusedPin:
            Device.position.x += CGFloat(sign * 20)
            Device.refusePin = true
            move(-4)
            expectedError = .cursor
            inset = 0
        case .secure: Device.secure = true; expectedError = .secureInput
        case .permission: Device.blocker = .permission; expectedError = .permission
        case .stop: capture.stop()
        }
        waitFor(!capture.engaged)
        precondition(errors == (expectedError.map { [$0] } ?? []))
        precondition(states == (scenario == .stop ? [true] : [true, false]))
        precondition(session.frames.filter { $0 == .leave }.count == (scenario == .stop ? 0 : 1))
        precondition(Device.pins.allSatisfy { $0 == entry })
        precondition(Device.returns.count == 1 && Device.position.x == entry.x + CGFloat(sign) * inset)
        let last = Device.position
        move(9)
        precondition(Device.position == last && !transfer.checkCursor())
        precondition(!panel.isVisible && !Device.quartzHide && !Device.temporaryHide)
        precondition(!NSApp.isActive && NSApp.isHidden == hidden)
        capture.stop()
        Device.currentPanel = nil
    }

    static func m240(_ side: DesktopSide, mode: String) {
        // A real helper, timer, lease, stream and return logic. Only the
        // physical sensor, event tap, cursor calls and USB output are faked.
        setenv("M240_FIXTURE", mode, 1)
        let suite = "local.twindesk.mock." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let controller = M240Controller(defaults: defaults)
        if mode == "adaptiveBurst" || mode == "linearBurst" || mode == "delayedEdge" {
            precondition(controller.adaptiveMotion)
            if mode == "linearBurst" { controller.adaptiveMotion = false }
            // Preserve the original fixed 12-pixel flush markers.
            controller.adaptiveWheel = false
            controller.reverseWheel = false
        } else if mode == "wheelBurst" {
            precondition(controller.adaptiveWheel && controller.wheelSpeed == .normal)
            controller.reverseWheel = side == .left
            if side == .left {
                controller.adaptiveMotion = false
                controller.wheelSpeed = .slow
            }
        }
        let stats = M240Metrics()
        controller.metrics = stats
        controller.enabled = true
        Device.pins = []
        Device.returns = []
        Device.currentPanel = nil
        Device.blocker = nil
        Device.enabled = true
        Device.allowHide = side == .right
        let session = Session()
        let capture = DesktopCapture(session: session, side: side, backgroundEnabled: true, m240: controller)
        var changes: [Bool] = []
        var failures = [DesktopHandoff.Failure]()
        capture.changed = { changes.append($0) }
        capture.activationFailed = { failures.append($0) }
        capture.start()
        waitFor(controller.isReady)
        let watcher = DesktopEdgeWatcher.current!
        let screen = watcher.outerScreen
        let isLeft = side == .left
        let frame = screen.frame
        let bounds = screen.bounds
        Device.mouseLocation = CGPoint(x: isLeft ? frame.minX : frame.maxX - 1, y: frame.midY)
        Device.position = CGPoint(x: isLeft ? bounds.minX : bounds.maxX - 1, y: bounds.midY)
        if mode == "corner" {
            Device.mouseLocation.y = frame.maxY - 8
            Device.position.y = bounds.minY + 8
        }
        let entry = Device.position
        if let (scenario, sign) = M240Hardware.reentry {
            precondition(Device.screens().count == 2 && screen.id == 124)
            if scenario == .localSeam {
                capture.changed = { active in
                    changes.append(active)
                    if !active {
                        let primary = Device.screens()[0].frame
                        Device.mouseLocation.x = isLeft ? primary.minX : primary.maxX - 1
                    }
                }
            }
            let now = ProcessInfo.processInfo.systemUptime
            let distance: CGFloat = scenario == .halfPoint ? 2.5 : 2
            let prior = CGPoint(x: Device.mouseLocation.x - CGFloat(sign) * distance, y: frame.midY)
            watcher.crossing.observe(prior, side: side, screens: Device.screens(), buttons: 0, time: now - 0.024)
            watcher.crossing.observe(Device.mouseLocation, side: side, screens: Device.screens(), buttons: 0, time: now)
            watcher.reached(watcher, screen)
            func firstFrame(depth: CGFloat) -> Frame {
                .desktop(.move(UInt16((isLeft ? 1439 - depth : depth).rounded()), 451))
            }
            precondition(session.frames.first == firstFrame(depth: 10 - distance))
            waitFor(changes.count >= 2 && controller.isReady)
            let inset: CGFloat
            switch scenario {
            case .orderedTail: inset = 2
            case .inside: inset = 1
            case .halfPoint: inset = 0.5
            default: inset = 0
            }
            let destination = CGPoint(x: entry.x - CGFloat(sign) * inset, y: entry.y)
            precondition(Device.returns == [destination] && Device.position == destination, mode)
            switch scenario {
            case .cancelled, .clipped, .halfPoint, .unstamped, .nudge:
                waitFor(changes.count >= 3)
                precondition(changes == [true, false, true] && controller.active && capture.engaged, mode)
                precondition(Device.temporaryHide && Device.position == destination)
                let depth = scenario == .unstamped || scenario == .nudge ? 0 : 10 - inset
                precondition(session.frames.suffix(2) == [.leave, firstFrame(depth: depth)], mode)
                capture.returnLocal()
                precondition(changes == [true, false, true, false])
                precondition(session.frames.filter { $0 == .leave }.count == 2)
            default:
                // The simulated listener dispatches at 6 ms. Keep polling
                // beyond the worker's second direction check too.
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.060))
                precondition(changes == [true, false] && controller.isReady, mode)
                precondition(session.frames.filter { $0 == .leave }.count == 1 && session.frames.last == .leave)
            }
            precondition(!controller.active && !capture.engaged && failures.isEmpty)
            precondition(stats.grants == changes.count / 2 && stats.starts == stats.grants)
            precondition(stats.returns[.edge] == 1 && stats.manualStarts == 0)
            if changes.count == 4 {
                precondition(stats.returns[.escape] == 1)
                let expected: M240Metrics.Estimate = scenario == .unstamped ? .noSamples : scenario == .nudge ? .reversed : .reentry
                precondition(stats.estimates[expected] == 1)
            }
            precondition(!Device.temporaryHide && !Device.quartzHide && Device.pins.isEmpty && Device.currentPanel == nil)
            capture.stop()
            return
        }
        if mode == "corner" {
            let now = ProcessInfo.processInfo.systemUptime
            watcher.crossing.observe(CGPoint(x: frame.minX + 2, y: frame.maxY - 2), side: side,
                                     screens: [screen], buttons: 0, time: now - 0.024)
            watcher.crossing.observe(Device.mouseLocation, side: side, screens: [screen], buttons: 0, time: now)
            watcher.reached(watcher, screen)
            precondition(session.frames.first == .desktop(.move(1431, 8)), "corner landing: \(session.frames)")
        } else if ["left", "right", "tail", "tailInputs", "ten", "tenLeft", "exactPush"].contains(mode) {
            // Two points left on A. Inject a real stamped shared packet
            // over the private socket, followed by exclusive reports.
            let now = ProcessInfo.processInfo.systemUptime
            let previous = CGPoint(x: Device.mouseLocation.x + (isLeft ? 2 : -2), y: frame.midY)
            watcher.crossing.observe(previous, side: side, screens: [screen], buttons: 0, time: now - 0.024)
            watcher.crossing.observe(Device.mouseLocation, side: side, screens: [screen], buttons: 0, time: now)
            watcher.reached(watcher, screen)
            let depth = mode.hasPrefix("ten") || mode == "exactPush" ? 8 : 20
            precondition(session.frames.first == .desktop(.move(UInt16(isLeft ? 1439 - depth : depth), 451)),
                         "unexpected first frame \(mode) \(session.frames)")
        } else {
            capture.enter()
        }
        precondition(controller.active && capture.engaged && changes == [true])
        precondition(Device.currentPanel == nil && Device.position == entry && Device.pins.isEmpty)
        precondition(!Device.quartzHide && Device.temporaryHide)
        switch mode {
        case "wheelBurst":
            waitFor(session.frames.count >= 7 || !capture.engaged)
            let deltas: [Int16] = isLeft ? [-24, -42, -60, -78, -90, 24] : [32, 56, 80, 104, 120, -32]
            precondition(session.frames == [.desktop(.move(isLeft ? 1419 : 20, 450))] +
                deltas.map { Frame.desktop(.scroll($0, 0)) })
            precondition(capture.engaged && Device.position == entry && Device.temporaryHide)
            precondition(stats.adaptiveReports == 0 && stats.fixedReports == 0)
            Device.tap?.finish(.returnLocal)
        case "corner":
            precondition(session.receiverPosition == CGPoint(x: 1431, y: 8))
            Device.tap?.finish(.returnLocal)
        case "delayedEdge":
            waitFor(session.frames.last == .desktop(.scroll(12, 0)) || !capture.engaged)
            precondition(capture.engaged && controller.active && Device.position == entry)
            precondition(session.receiverPosition == CGPoint(x: 0, y: 450))
            precondition(stats.adaptiveReports == 2 && stats.motionTimes[2] >= 1)
            Device.tap?.finish(.returnLocal)
        case "adaptiveBurst", "linearBurst":
            precondition(session.frames.first == .desktop(.move(20, 450)))
            waitFor(session.frames.last == .desktop(.scroll(12, 0)))
            guard let final = session.receiverPosition else { fatalError("no received motion") }
            let linearX: CGFloat = 20 + 14 * 16
            precondition(final.y == 450 && final.x < session.desktopSize.width - 1)
            precondition(mode == "adaptiveBurst" ? final.x > linearX : final.x == linearX,
                         "\(mode) receiver=\(final) expected linear X=\(linearX)")
            precondition(stats.adaptiveReports == (mode == "adaptiveBurst" ? 14 : 0))
            precondition(stats.fixedReports == (mode == "linearBurst" ? 14 : 0))
            precondition(stats.motionTimes.reduce(0, +) == 14 && stats.motionTimes[2] >= 13)
            precondition(Device.position == entry && Device.temporaryHide && Device.currentPanel == nil)
            precondition(capture.engaged && controller.active && Device.tap != nil)
            Device.tap?.finish(.returnLocal)
        case "left", "right", "ten", "tenLeft":
            waitFor(!capture.engaged)
            precondition(Device.returns.count == 1 && Device.position.x == entry.x + (isLeft ? 8 : -8),
                         "mode=\(mode) active=\(Device.stillValid(screen)) entry=\(entry) returns=\(Device.returns) frames=\(session.frames) fail=\(failures)")
            precondition(session.receiverPosition?.x == (isLeft ? 1439 : 0))
            precondition(abs(Device.position.y - entry.y - 20) < 0.0001)
        case "exactPush":
            waitFor(changes == [true, false, true])
            precondition(controller.active && capture.engaged && Device.temporaryHide)
            precondition(Device.position == entry && Device.returns == [entry])
            precondition(session.frames.suffix(2) == [.leave, .desktop(.move(10, 451))])
            capture.returnLocal()
            precondition(changes == [true, false, true, false] && !controller.active && !capture.engaged)
            precondition(session.frames.filter { $0 == .leave }.count == 2)
            precondition(failures.isEmpty && !Device.temporaryHide && Device.currentPanel == nil)
            capture.stop()
            return
        case "tail", "tailInputs":
            waitFor(!capture.engaged)
            precondition(Device.returns.count == 1 && Device.position.x == entry.x - 15)
            precondition(abs(Device.position.y - entry.y - 23) < 0.0001)
            precondition(controller.suppressedTail == (mode == "tailInputs" ? 2 : 0))
            for frame in session.frames {
                if case .desktop(.button) = frame { fatalError("late click sent to B") }
                if case .desktop(.scroll) = frame { fatalError("late scroll sent to B") }
            }
        case "drift":
            Device.position.y += 17
            waitFor(!capture.engaged)
            precondition(Device.returns.isEmpty && Device.position.y == entry.y + 17)
        case "escape":
            Device.tap?.finish(.returnLocal)
            capture.returnLocal()
            capture.returnLocal()
        case "trackpad":
            let move = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved,
                               mouseCursorPosition: entry, mouseButton: .left)!
            move.setIntegerValueField(.mouseEventDeltaY, value: 4)
            let tap = Device.tap!
            move.timestamp = 1
            precondition(!tap.passLocalPointer(move))
            move.timestamp = 0
            move.setIntegerValueField(.mouseEventDeltaY, value: 0)
            precondition(!tap.passLocalPointer(move))
            let inertia = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                  wheel1: 1, wheel2: 0, wheel3: 0)!
            inertia.timestamp = 0
            inertia.setIntegerValueField(.scrollWheelEventMomentumPhase, value: 1)
            precondition(!tap.passLocalPointer(inertia) && capture.engaged)
            move.setIntegerValueField(.mouseEventDeltaY, value: 4)
            precondition(tap.passLocalPointer(move))
            precondition(Device.returns.isEmpty && session.frames.count == 2)
        case "unplug":
            waitFor(!capture.engaged)
            precondition(Device.returns.isEmpty && failures == [.disabled])
        case "settings":
            capture.configuring = true
        default: fatalError()
        }
        precondition(!controller.active && !capture.engaged && changes == [true, false])
        precondition(session.frames.filter { $0 == .leave }.count == 1 && session.frames.last == .leave)
        precondition(Device.pins.isEmpty && !Device.temporaryHide && !Device.quartzHide)
        if mode != "unplug" { precondition(failures.isEmpty) }
        let expected: [String: M240Metrics.Return] = ["escape": .escape, "trackpad": .pointer,
            "adaptiveBurst": .escape, "linearBurst": .escape, "delayedEdge": .escape, "corner": .escape,
            "drift": .drift, "unplug": .worker, "settings": .configuration, "wheelBurst": .escape]
        precondition(stats.returns == [expected[mode] ?? .edge: 1])
        precondition(stats.grants == 1 && stats.starts == 1 && stats.grantTimes.reduce(0, +) == 1)
        precondition(stats.suppressed == (mode == "tailInputs" ? 2 : 0))
        if mode == "corner" {
            precondition(stats.firstReports == 0 && stats.estimates[.unit] == 1 && stats.manualStarts == 0)
        } else if mode == "adaptiveBurst" || mode == "linearBurst" || mode == "delayedEdge" || mode == "wheelBurst" {
            precondition(stats.firstReports == 1 && stats.manualGrants == 1 && stats.manualStarts == 1)
            precondition(stats.estimates.isEmpty && Device.tap == nil)
        } else if expected[mode] == nil {
            precondition(stats.firstReports == 1 && stats.estimates[.unit] == 1 && stats.manualStarts == 0)
            precondition(stats.gains == [0, 1, 0] && stats.overflow == (mode.hasPrefix("ten") ? [0, 1, 0] : [0, 0, 1]))
        } else {
            precondition(stats.firstReports == 0 && stats.manualGrants == 1 && stats.manualStarts == 1)
            precondition(stats.estimates.isEmpty)
        }
        capture.stop()
        precondition(!controller.isReady)
    }

    static func main() {
        if CommandLine.arguments.dropFirst().first == M240Worker.flag { M240Worker.run() }
        _ = NSApplication.shared
        if CommandLine.arguments.contains("--m240-only") {
            // This target links only a simulated device and event tap. No
            // NSWindow is created or presented for an exclusive session.
            NSApp.setActivationPolicy(.prohibited)
            let box = CGRect(x: 0, y: 0, width: 1440, height: 901)
            Device.simulated = [CaptureScreen(id: 123, frame: box, bounds: box)]
            precondition(!NSApp.isActive)
            for side: DesktopSide in [.left, .right] {
                for mode in [side.rawValue, "escape", "trackpad", "drift", "unplug", "settings"] {
                    m240(side, mode: mode)
                }
            }
            m240(.right, mode: "tail")
            m240(.right, mode: "tailInputs")
            m240(.right, mode: "ten")
            m240(.left, mode: "tenLeft")
            m240(.right, mode: "exactPush")
            print("PASS: exact seam return and immediate outward reentry from a stationary A cursor")
            print("PASS: 16 M240 sessions, real IPC, no overlay, temporary hide, 2+8 plus queued deltas, Esc, local takeover, unplug and settings")
            m240(.left, mode: "corner")
            m240(.right, mode: "delayedEdge")
            print("PASS: real IPC retains top-edge reversal and paused exact touch with batched delivery")
            m240(.right, mode: "adaptiveBurst")
            m240(.right, mode: "linearBurst")
            print("PASS: queued 125 Hz M240 reports over real IPC, adaptive and linear travel, wheel order and Esc return")
            for side in [DesktopSide.left, .right] { m240(side, mode: "wheelBurst") }
            print("PASS: worker wheel bursts use sample time, defaults, natural reversal and independent speed without moving A")
            for side: DesktopSide in [.left, .right] {
                let outer = box.offsetBy(dx: side == .left ? -box.width : box.width, dy: 0)
                Device.simulated = [CaptureScreen(id: 123, frame: box, bounds: box),
                                    CaptureScreen(id: 124, frame: outer, bounds: outer)]
                for scenario in M240Hardware.Reentry.allCases {
                    m240(side, mode: side.rawValue + "." + scenario.rawValue)
                }
            }
            print("PASS: opt-in grant vs stream, first report, return reasons, ignored inputs and reentry counters")
            print("PASS: 30 two-display returns, sub-poll reversals, ordered, cancelled and clipped tails, half-point and unstamped reentry, idle and stale guards")
            precondition(!NSApp.isActive)
            return
        }
        let info = CGSessionCopyCurrentDictionary() as? [String: Any]
        if info?["CGSSessionScreenIsLocked"] as? Bool == true {
            if CommandLine.arguments.contains("--allow-locked-skip") {
                print("SKIP: capture window integration requires an unlocked screen")
                return
            }
            fatalError("capture window integration requires an unlocked screen")
        }
        precondition(NSApp.setActivationPolicy(.accessory))
        let center = NotificationCenter.default
        let observers = [NSApplication.didBecomeActiveNotification, NSWindow.didBecomeKeyNotification,
                         NSWindow.didBecomeMainNotification].map { name in
            center.addObserver(forName: name, object: nil, queue: nil) { _ in
                preconditionFailure("background handoff changed focus")
            }
        }
        defer { observers.forEach { center.removeObserver($0) } }
        for hidden in [false, true] {
            if hidden { NSApp.hide(nil) }
            waitFor(NSApp.isHidden == hidden)
            for side: DesktopSide in [.left, .right] {
                for scenario in Scenario.allCases {
                    exercise(scenario, side: side, hidden: hidden)
                }
            }
            print("PASS: 16 sender handoffs, hidden=\(hidden), covered edge, 2+8, interruptions and final position")
        }
    }
}
