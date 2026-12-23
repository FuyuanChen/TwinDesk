import AppKit

enum M240Entry { case ordinary, exclusive, skip }

/// Shared by the paired sender links. The normal DesktopCaptureLease already
/// serializes crossings to either side. A new serial isolates queued reports
/// from a previous crossing or a different receiver.
final class M240Controller {
    static let shared = M240Controller()
    private let defaults: UserDefaults
    private let enableKey = "m240Experimental1"
    private let wheelKey = "m240NaturalScroll"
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
            if !newValue { lastAttempt = nil }
            retryAt = 0
            reconcile()
        }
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
        retryAt = now + 3
        guard M240Hardware.access == "granted" else {
            status = "普通模式 · 等待输入监控权限"
            return
        }
        guard M240Hardware.targets().count == 1 else {
            status = "普通模式 · 需连接一只匹配的 M240 B"
            return
        }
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
        do { try process.run() } catch { return fail() }
        child = process
        link = socket
        lastResponse = now
        status = "普通模式 · 正在准备 M240 B"
        socket.listen { [weak self, weak socket] packet in
            guard let self, let socket, self.link === socket else { return }
            guard let packet else { return self.fail() }
            self.handle(packet)
        }
        guard socket.send(M240Packet(.start)) else { return fail() }
    }

    private func handle(_ packet: M240Packet) {
        lastResponse = now
        switch packet.op {
        case .ready:
            ready = true
            status = "M240 B 已就绪 · 等待跨屏"
        case .pong: break
        case .motion:
            guard packet.serial == serial, let receive else { return }
            guard now - packet.stamp < 0.25 else { return fail() }
            receivedReport = true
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
        retryAt = now + 5
        stop("普通模式 · M240 B 暂不可用")
    }

    private func stop(_ reason: String) {
        let callback = lost
        receive = nil
        lost = nil
        ready = false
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
                task.terminate()
                DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.15) {
                    if task.isRunning { _ = kill(task.processIdentifier, SIGKILL) }
                }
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
            if packet.op == .pong { continue }
            // The worker may already have dispatched another HID report
            // before it receives release. Only its displacement belongs to A.
            if packet.op == .motion && command.op == .release {
                if packet.serial == command.serial && now - packet.stamp < 0.25 { tail(packet.report) }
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
        guard isReady else {
            // Never start ordinary capture during the short worker handshake.
            if child != nil { return .skip }
            lastAttempt = "上次跨屏使用了普通模式"
            return .ordinary
        }
        serial = serial == UInt32.max ? 1 : serial + 1
        let request = M240Packet(.acquire, serial, M240Report(dx: direction, dy: 0, buttons: 0, wheel: 0))
        switch exchange(request, timeout: 0.080) {
        case .granted:
            receivedReport = false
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
            // Subsequent crossings use the compatibility path during retry.
            fail()
            return .skip
        }
    }

    @discardableResult
    func end() -> CGPoint {
        guard active else { return .zero }
        receive = nil
        lost = nil
        var delta = CGPoint.zero
        let response = exchange(M240Packet(.release, serial), timeout: 0.060) { report in
            delta.x += CGFloat(report.dx)
            delta.y += CGFloat(report.dy)
        }
        guard response == .released else {
            lastAttempt = "上次释放未确认，已停止工作进程"
            fail()
            return .zero
        }
        lastAttempt = receivedReport ? "上次独占已释放" : "上次独占已释放，未收到鼠标数据"
        status = "M240 B 已就绪 · 等待跨屏"
        return delta
    }

    deinit {
        timer?.invalidate()
        if let child, child.isRunning { child.terminate() }
    }
}
