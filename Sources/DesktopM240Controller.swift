import AppKit

enum M240Entry { case ordinary, exclusive, skip }

enum M240WheelSpeed: String {
    case slow, normal, fast

    var factor: CGFloat {
        switch self {
        case .slow: return 0.75
        case .normal: return 1
        case .fast: return 1.25
        }
    }
}

/// Shared by the paired sender links. The normal DesktopCaptureLease already
/// serializes crossings to either side. A new serial isolates queued reports
/// from a previous crossing or a different receiver.
final class M240Controller {
    static let shared = M240Controller()
    private let defaults: UserDefaults
    private let enableKey = "m240Experimental1"
    private let wheelKey = "m240NaturalScroll"
    private let adaptiveWheelKey = "m240AdaptiveWheel"
    private let wheelSpeedKey = "m240WheelSpeed"
    private let motionKey = "m240AdaptiveMotion"
    private var senders = Set<ObjectIdentifier>()
    private var child: Process?
    private var retiring: Process?
    private var waitingForExit: Bool {
        if retiring?.isRunning == true { return true }
        retiring = nil
        return false
    }
    private var link: M240Channel?
    private var timer: Timer?
    private var ready = false
    private var rearming = false
    private var retryDelay = 0.25
    private var requireExclusive = false
    private var lastButtons: UInt8 = 0
    private(set) var approach = [M240Packet]()
    // Uptime at the exclusive callback, valid inside the synchronous report handler.
    private(set) var motionTime: TimeInterval = 0
    private(set) var suppressedTail = 0
    private var clippedPush: (ready: (Double) -> Void, pushed: () -> Void)?
    var landingStatus: String?
    var metrics: M240Metrics?
    private(set) var expired = false
    static let preferenceChanged = Notification.Name("TwinDeskM240PreferenceChanged")
    var waitingLocally: Bool { requireExclusive && !isReady }
    private var lastResponse = 0.0
    private var retryAt = 0.0
    private var serial: UInt32 = 0
    private var receivedReport = false
    private var receive: ((M240Report) -> Void)?
    private var lost: (() -> Void)?
    private var now: Double { ProcessInfo.processInfo.systemUptime }
    private(set) var status = "普通模式 · 正在等待 A 端连接"
    // Volatile diagnostics only. Never store reports, timestamps or device IDs.
    private(set) var lastAttempt: String?
    var isReady: Bool { ready && link != nil }
    var active: Bool { receive != nil }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var enabled: Bool {
        get { defaults.bool(forKey: enableKey) }
        set {
            defaults.set(newValue, forKey: enableKey)
            if !newValue {
                lastAttempt = nil
                landingStatus = nil
                metrics = nil
                requireExclusive = false
                retryDelay = 0.25
            }
            retryAt = 0
            reconcile()
            NotificationCenter.default.post(name: Self.preferenceChanged, object: self)
        }
    }
    var adaptiveMotion: Bool {
        get { (defaults.object(forKey: motionKey) as? Bool) ?? true }
        set { defaults.set(newValue, forKey: motionKey) }
    }
    var adaptiveWheel: Bool {
        get { (defaults.object(forKey: adaptiveWheelKey) as? Bool) ?? true }
        set { defaults.set(newValue, forKey: adaptiveWheelKey) }
    }
    var wheelSpeed: M240WheelSpeed {
        get { defaults.string(forKey: wheelSpeedKey).flatMap(M240WheelSpeed.init(rawValue:)) ?? .normal }
        set { defaults.set(newValue.rawValue, forKey: wheelSpeedKey) }
    }
    var reverseWheel: Bool {
        get {
            (defaults.object(forKey: wheelKey) as? Bool)
                ?? (defaults.object(forKey: "com.apple.swipescrolldirection") as? Bool) ?? true
        }
        set { defaults.set(newValue, forKey: wheelKey) }
    }

    // Register only a paired sender that has enabled the global shortcut tap.
    func register(_ owner: AnyObject, eligible: Bool) {
        #if LAB_TESTING
        // Offline sessions must never consult or open a user's real device.
        return
        #else
        let key = ObjectIdentifier(owner)
        if eligible { senders.insert(key) } else { senders.remove(key) }
        reconcile()
        #endif
    }

    private func reconcile() {
        guard enabled, !senders.isEmpty else {
            timer?.invalidate()
            timer = nil
            stop("普通模式 · 未启用或未连接")
            return
        }
        if timer == nil {
            let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.tick() }
            timer = t
            RunLoop.main.add(t, forMode: .common)
        }
        if child == nil { tick() }
    }

    private func tick() {
        guard enabled && !senders.isEmpty else { reconcile(); return }
        if let child, let link {
            if !child.isRunning || now - lastResponse > (ready ? 1.25 : 3) || !link.send(M240Packet(.ping)) {
                fail()
            }
            return
        }
        guard !waitingForExit, now >= retryAt else { return }
        retryAt = now + (requireExclusive ? 1 : 3)
        guard M240Hardware.access == "granted" else {
            status = requireExclusive ? "保留在 A · 等待输入监控权限" : "普通模式 · 等待输入监控权限"
            return
        }
        guard M240Hardware.targets().count == 1 else {
            status = requireExclusive ? "保留在 A · 等待唯一匹配的 M240 B" : "普通模式 · 需连接一只匹配的 M240 B"
            return
        }
        requireExclusive = true
        start()
    }

    private func start() {
        guard let url = Bundle.main.executableURL else { return fail() }
        var fds = [Int32](repeating: -1, count: 2)
        guard socketpair(AF_UNIX, SOCK_DGRAM, 0, &fds) == 0 else { return fail() }
        let socket = M240Channel(fd: fds[0])
        let handle = FileHandle(fileDescriptor: fds[1], closeOnDealloc: true)
        defer { try? handle.close() }
        let process = Process()
        process.executableURL = url
        process.arguments = [M240Worker.flag]
        process.qualityOfService = .userInteractive
        process.standardInput = handle
        process.standardOutput = FileHandle.nullDevice
        // Exit notification closes the tap without waiting for the next ping.
        // A late notification from a previous generation cannot stop its replacement.
        process.terminationHandler = { [weak self] finished in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.child === finished else { return }
                self.fail()
            }
        }
        do { try process.run() } catch { return fail() }
        child = process
        link = socket
        lastResponse = now
        status = "保留在 A · 正在准备 M240 B"
        socket.listen { [weak self, weak socket] packet in
            guard let self, let socket, self.link === socket else { return }
            guard let packet else { return self.fail() }
            self.handle(packet)
        }
        guard socket.send(M240Packet(.start)) else { return fail() }
    }

    func onClippedPush(ready: @escaping (Double) -> Void, _ callback: @escaping () -> Void) {
        // Never arm a failed release. The synchronous release has just
        // completed on this queue and the ready reply is still pending.
        if rearming { clippedPush = (ready, callback) }
    }

    private func handle(_ packet: M240Packet) {
        lastResponse = now
        switch packet.op {
        case .ready:
            guard !active, packet.serial == (rearming ? serial : 0) else { return fail() }
            if rearming { metrics?.ready(now: lastResponse) }
            rearming = false
            ready = true
            status = "M240 B 已就绪 · 等待跨屏"
            clippedPush?.ready(packet.stamp)
        case .push:
            guard packet.serial == serial else { return }
            let pending = clippedPush?.pushed
            clippedPush = nil
            if !active && isReady && lastResponse >= packet.stamp && lastResponse < packet.stamp + 0.1 {
                pending?()
            }
        case .quiet:
            if active && packet.serial == serial { status = "独占中 · 正在等待首次移动，可按 Esc 返回" }
        case .expired:
            guard active && packet.serial == serial else { return }
            let callback = lost
            receive = nil
            lost = nil
            ready = false
            rearming = true
            expired = true
            metrics?.released(now: lastResponse, ignored: 0)
            lastAttempt = "两分钟未收到首份鼠标数据，已释放"
            status = "保留在 A · 正在恢复监听"
            callback?()
        case .pong: break
        case .motion:
            guard packet.serial == serial, let receive else { return }
            guard (0..<0.25).contains(lastResponse - packet.stamp) else { return fail() }
            if !receivedReport {
                metrics?.receivedFirst(now: lastResponse)
                status = "正在使用 M240 B 独占模式"
                retryDelay = 0.25
                receivedReport = true
            }
            lastButtons = packet.report.buttons
            // Equal timestamps still represent distinct reports. Preserve their
            // order and never advance the movement clock to IPC delivery time.
            motionTime = max(motionTime, packet.stamp)
            receive(packet.report)
        default: fail()
        }
    }

    private func fail() {
        if active {
            lastAttempt = "上次独占中断，已停止转发"
        } else if !ready && child != nil {
            lastAttempt = "上次准备失败，请检查输入监控或鼠标连接"
        }
        retryAt = now + retryDelay
        retryDelay = min(4, retryDelay * 2)
        stop("保留在 A · 正在重新准备 M240 B")
    }

    private func stop(_ reason: String) {
        metrics?.workerStopped()
        let callback = lost
        receive = nil
        lost = nil
        ready = false
        rearming = false
        clippedPush = nil
        approach.removeAll(keepingCapacity: true)
        status = reason
        let socket = link
        link = nil
        socket?.send(M240Packet(.stop))
        socket?.close()
        if let task = child {
            child = nil
            // A stuck HID call must not hold the mouse indefinitely. Kill
            // only our own unreaped Process, never a PID from an IPC message.
            if task.isRunning {
                retiring = task
                // Give the normal stop packet a chance to close HID cleanly.
                #if !LAB_NO_FORCE
                let queue = DispatchQueue.global(qos: .userInitiated)
                queue.asyncAfter(deadline: .now() + 0.10) {
                    if task.isRunning { task.terminate() }
                }
                queue.asyncAfter(deadline: .now() + 0.25) {
                    if task.isRunning { _ = kill(task.processIdentifier, SIGKILL) }
                }
                #endif
            }
        }
        callback?()
    }

    private func exchange(_ command: M240Packet, timeout: Double,
                          tail: (M240Report) -> Void = { _ in }) -> M240Packet.Op? {
        guard let link, link.send(command) else { return nil }
        let deadline = now + timeout
        while let packet = link.next(until: deadline) {
            lastResponse = now
            if packet.op == .pong || packet.op == .push || packet.op == .quiet { continue }
            if packet.op == .sample && command.op == .acquire {
                guard packet.serial == command.serial, approach.count < 32 else { return nil }
                approach.append(packet)
                continue
            }
            // The worker may already have dispatched another HID report
            // before it receives release. Only its displacement belongs to A.
            if packet.op == .motion && command.op == .release {
                if packet.serial == command.serial && (0..<0.25).contains(lastResponse - packet.stamp) {
                    tail(packet.report)
                }
                continue
            }
            return packet.serial == command.serial ? packet.op : nil
        }
        return nil
    }

    // direction = -1 on the left, +1 on the right and 0 for the explicit
    // menu/button action. A trackpad crossing cannot claim the waiting mouse.
    func begin(direction: Int, report: @escaping (M240Report) -> Void, interrupted: @escaping () -> Void) -> M240Entry {
        guard !waitingForExit, !active else { return .skip }
        guard enabled else { return .ordinary }
        if rearming, let link {
            // A second crossing can beat the asynchronous ready callback.
            // Wait only on actual reentry, never on the return warp.
            let deadline = now + 0.035
            while rearming, let next = link.next(until: deadline) { handle(next) }
        }
        guard isReady else {
            // Once a matching device was found, never fall back to the
            // ordinary cursor path until the user explicitly opts out.
            if child != nil || requireExclusive { return .skip }
            lastAttempt = "上次跨屏使用了普通模式"
            return .ordinary
        }
        clippedPush = nil
        approach.removeAll(keepingCapacity: true)
        serial = serial == UInt32.max ? 1 : serial + 1
        let request = M240Packet(.acquire, serial, M240Report(dx: direction, dy: 0, buttons: 0, wheel: 0))
        switch exchange(request, timeout: 0.080) {
        case .granted:
            metrics?.granted(manual: direction == 0, requested: request.stamp, now: lastResponse)
            expired = false
            receivedReport = false
            motionTime = 0
            suppressedTail = 0
            lastButtons = 0
            landingStatus = nil
            receive = report
            lost = interrupted
            lastAttempt = nil
            status = "正在使用 M240 B 独占模式"
            return .exclusive
        case .unrelated:
            lastAttempt = "上次触边未匹配到 M240 B 移动"
            return .skip
        default:
            lastAttempt = "上次独占申请失败，已留在 A"
            // Do not enter a second capture while a late grant might exist.
            // Stay on A until a newly prepared worker acknowledges readiness.
            fail()
            return .skip
        }
    }

    @discardableResult
    func end(pushDirection: Int = 0, from start: CGPoint = .zero,
             gain: CGFloat = 1, bounds: CGRect? = nil) -> CGPoint {
        guard active else { return start }
        receive = nil
        lost = nil
        var point = start
        let request = M240Packet(.release, serial, M240Report(dx: pushDirection, dy: 0, buttons: 0, wheel: 0))
        let response = exchange(request, timeout: 0.060) { report in
            // A click that arrived after deciding to leave has no verified
            // target. Do not post it to an arbitrary A window or back to B.
            if report.buttons != lastButtons || report.wheel != 0 { suppressedTail += 1 }
            lastButtons = report.buttons
            point.x += CGFloat(report.dx) * gain
            point.y += CGFloat(report.dy) * gain
            // A clipped outward report cannot cancel the following inward
            // report. Respect report order even within the release handshake.
            if let bounds {
                point.x = min(bounds.maxX - 1, max(bounds.minX, point.x))
                point.y = min(bounds.maxY - 1, max(bounds.minY, point.y))
            }
        }
        guard response == .released || response == .expired else {
            lastAttempt = "上次释放未确认，已停止工作进程"
            fail()
            return start
        }
        metrics?.released(now: lastResponse, ignored: suppressedTail)
        lastAttempt = receivedReport ? "上次独占已释放" : "上次独占已释放，未收到鼠标数据"
        if suppressedTail > 0 { lastAttempt = "已释放 · 为避免误操作，已忽略交接中的 \(suppressedTail) 份按键或滚轮报告" }
        ready = false
        rearming = true
        status = "保留在 A · 正在恢复监听"
        return point
    }

    deinit {
        timer?.invalidate()
        link?.send(M240Packet(.stop))
        link?.close()
    }
}
