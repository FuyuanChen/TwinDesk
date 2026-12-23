import AppKit
import Carbon.HIToolbox

// Separate executable. Link the production DesktopCapture, DesktopHandoff,
// DesktopStream and real NSPanel. Replace the hardware, tap and transport,
// so a regression can neither take over the test host nor send it input.
enum DesktopCaptureSystem {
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
    let outerScreen: CaptureScreen
    let reached: (DesktopEdgeWatcher, CaptureScreen) -> Void
    init(side: DesktopSide, screens: [CaptureScreen], returnedAt: TimeInterval?,
         reached: @escaping (DesktopEdgeWatcher, CaptureScreen) -> Void) {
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
        let deadline = ProcessInfo.processInfo.systemUptime + 1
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

    static func main() {
        _ = NSApplication.shared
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
