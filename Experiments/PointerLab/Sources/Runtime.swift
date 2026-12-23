import AppKit
import Carbon.HIToolbox

enum VisualMode: String { case none, until, quartz }

/// No movement, activation, transparent overlay or synthetic events on A.
/// Compare the two public hide requests separately. Counted requests are
/// balanced only on success. The temporary flag has its own inverse.
final class CursorRequest {
    private var counted = false
    private var temporary = false
    private let quartz: (Bool) -> Bool
    private let until: (Bool) -> Void

    init(quartz: @escaping (Bool) -> Bool = {
        ($0 ? CGDisplayHideCursor(CGMainDisplayID()) : CGDisplayShowCursor(CGMainDisplayID())) == .success
    }, until: @escaping (Bool) -> Void = NSCursor.setHiddenUntilMouseMoves) {
        self.quartz = quartz
        self.until = until
    }

    func start(_ mode: VisualMode) -> String {
        guard !counted, !temporary else { return "alreadyRequested" }
        switch mode {
        case .none: return "none"
        case .until:
            until(true)
            temporary = true
            return "untilRequested"
        case .quartz:
            counted = quartz(true)
            return counted ? "quartzAccepted" : "quartzDenied"
        }
    }

    @discardableResult
    func restore() -> Bool {
        if temporary { until(false); temporary = false }
        if counted && quartz(false) { counted = false }
        return !counted
    }

    deinit { restore() }
}

final class Observer {
    let original = NSWorkspace.shared.frontmostApplication?.processIdentifier
    private var local: [NSObjectProtocol] = []
    private var workspace: [NSObjectProtocol] = []
    private var signals: [DispatchSourceSignal] = []
    private(set) var focusChanged = false
    private(set) var interrupted = false
    private(set) var cancelled = false

    init() {
        let wc = NSWorkspace.shared.notificationCenter
        let nc = NotificationCenter.default
        for name in [NSApplication.didBecomeActiveNotification, NSWindow.didBecomeKeyNotification,
                     NSWindow.didBecomeMainNotification] {
            local.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.focusChanged = true
            })
        }
        workspace.append(wc.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                       object: nil, queue: .main) { [weak self] notification in
            guard let self, let target = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                else { return }
            if target.processIdentifier != self.original { self.focusChanged = true }
        })
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification,
                     NSWorkspace.screensDidSleepNotification, NSWorkspace.willPowerOffNotification] {
            workspace.append(wc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.interrupted = true
            })
        }
        local.append(nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                    object: nil, queue: .main) { [weak self] _ in self?.interrupted = true })
        for sig in [SIGINT, SIGTERM, SIGHUP] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { [weak self] in self?.cancelled = true }
            source.resume()
            signals.append(source)
        }
    }

    func sample() -> Sample {
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        if NSApp.isActive || NSApp.keyWindow != nil || front != original { focusChanged = true }
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        let unsafe = session == nil || session?["CGSSessionScreenIsLocked"] as? Bool == true ||
            session?["kCGSSessionOnConsoleKey"] as? Bool == false
        return Sample(point: CGEvent(source: nil)?.location, front: front, activated: focusChanged,
                      interrupted: interrupted || unsafe || IsSecureEventInputEnabled())
    }

    deinit {
        for token in local { NotificationCenter.default.removeObserver(token) }
        for token in workspace { NSWorkspace.shared.notificationCenter.removeObserver(token) }
        for source in signals { source.cancel() }
    }
}

enum Runtime {
    static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    static func pump() {
        autoreleasepool {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.004))
        }
    }

    static func draw(_ panel: ReceiverPanel, trial: Trial, preview: Bool = false) {
        panel.update(x: trial.receiver.x / (VirtualReceiver.width - 1),
                     y: trial.receiver.y / (VirtualReceiver.height - 1),
                     drift: preview ? .nan : trial.maxDrift, focusChanged: trial.focusChanged)
        panel.displayIfNeeded()
    }

    // A source process can hang before the main run loop gets to a timer.
    // Supervise only the child created by this invocation; never select
    // another process by name or a PID supplied by the user.
    private static let marker = "PROBE_GUARD_START\n"

    static func beginTimedSection() {
        // Use the worker's own stdout, connected to a private pipe by its parent.
        FileHandle.standardOutput.write(Data(marker.utf8))
    }

    static func supervise(_ args: [String], limit: TimeInterval, holdLimit: TimeInterval) throws -> Int32 {
        guard let url = Bundle.main.executableURL else { throw Failure("no executable") }
        let task = Process()
        task.executableURL = url
        task.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["HID_PROBE_SUPERVISOR"] = String(getpid())
        task.environment = env
        let pipe = Pipe()
        task.standardOutput = pipe
        let fd = pipe.fileHandleForReading.fileDescriptor
        guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { throw Failure("guard pipe unavailable") }
        var cancelled = false
        let signals = [SIGINT, SIGTERM, SIGHUP].map { sig -> DispatchSourceSignal in
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { cancelled = true }
            source.resume()
            return source
        }
        defer { for source in signals { source.cancel() } }
        var deadline = now + limit
        var received = Data()
        var started = false
        func readWorker() {
            var buffer = [UInt8](repeating: 0, count: 1024)
            while true {
                let count = read(fd, &buffer, 1024)
                guard count > 0 else { return }
                let chunk = Data(buffer.prefix(count))
                if !started {
                    received.append(chunk)
                    if received.range(of: Data(marker.utf8)) != nil {
                        started = true
                        deadline = min(deadline, now + holdLimit)
                    }
                }
                FileHandle.standardOutput.write(chunk)
            }
        }
        try task.run()
        while task.isRunning && now < deadline && !cancelled {
            readWorker()
            pump()
        }
        if task.isRunning {
            task.terminate()
            Thread.sleep(forTimeInterval: 0.15)
            if task.isRunning { _ = kill(task.processIdentifier, SIGKILL) }
            task.waitUntilExit()
            readWorker()
            if args.first == "watchdog-test" {
                print("guard_start=\(started) cancelled=\(cancelled) exit_signal=\(task.terminationStatus)")
                guard started, !cancelled, task.terminationReason == .uncaughtSignal,
                      task.terminationStatus == SIGKILL else { return 1 }
            }
            return cancelled ? 130 : 124
        }
        task.waitUntilExit()
        readWorker()
        return task.terminationReason == .exit ? task.terminationStatus : 125
    }

    static var supervised: Bool {
        ProcessInfo.processInfo.environment["HID_PROBE_SUPERVISOR"] == String(getppid()) && getppid() > 1
    }
}
