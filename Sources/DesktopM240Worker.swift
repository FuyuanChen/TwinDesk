import Foundation
import Carbon.HIToolbox

// A private, inherited Unix socket connects exactly two copies of this binary.
// Each datagram represents one command or one complete report. This protocol
// is local to A, never sent over the USB link and never carries key events.
struct M240Packet {
    enum Op: UInt8 { case start = 1, ready, acquire, granted, unrelated, motion, release, released, ping, pong, stop, failed }
    let op: Op
    let serial: UInt32
    let stamp: Double
    let report: M240Report

    init(_ op: Op, _ serial: UInt32 = 0, _ report: M240Report = M240Report(dx: 0, dy: 0, buttons: 0, wheel: 0)) {
        self.op = op
        self.serial = serial
        self.report = report
        stamp = ProcessInfo.processInfo.systemUptime
    }
    var bytes: [UInt8] {
        var data: [UInt8] = [op.rawValue, report.buttons, UInt8(truncatingIfNeeded: report.wheel), 0]
        for v in [report.dx, report.dy] {
            data += [UInt8(truncatingIfNeeded: v), UInt8(truncatingIfNeeded: v >> 8)]
        }
        for i in 0..<4 { data.append(UInt8(truncatingIfNeeded: serial >> (i * 8))) }
        for i in 0..<8 { data.append(UInt8(truncatingIfNeeded: stamp.bitPattern >> (i * 8))) }
        return data
    }
    init?(_ bytes: [UInt8]) {
        guard bytes.count == 20, let op = Op(rawValue: bytes[0]), bytes[1] < 8, bytes[3] == 0 else { return nil }
        func axis(_ i: Int) -> Int { Int(Int16(bitPattern: UInt16(bytes[i]) | UInt16(bytes[i + 1]) << 8)) }
        let x = axis(4), y = axis(6)
        guard (-2048...2047).contains(x), (-2048...2047).contains(y) else { return nil }
        var seq: UInt32 = 0, time: UInt64 = 0
        for i in 0..<4 { seq |= UInt32(bytes[8 + i]) << (i * 8) }
        for i in 0..<8 { time |= UInt64(bytes[12 + i]) << (i * 8) }
        self.op = op
        serial = seq
        stamp = Double(bitPattern: time)
        guard stamp.isFinite && stamp >= 0 else { return nil }
        report = M240Report(dx: x, dy: y, buttons: bytes[1], wheel: Int(Int8(bitPattern: bytes[2])))
    }
}

final class M240Channel {
    let fd: Int32
    private var source: DispatchSourceRead?
    private(set) var broken = false
    private var closeOnCancel = false
    init(fd: Int32) {
        self.fd = fd
        var size: Int32 = 65536
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &size, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(fd, F_SETNOSIGPIPE, 1)
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
    }

    func listen(_ receive: @escaping (M240Packet?) -> Void) {
        let read = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        read.setEventHandler { [weak self] in
            guard let self else { return }
            for _ in 0..<64 {
                guard self.source != nil else { return }
                guard let packet = self.next() else {
                    if self.broken { receive(nil) }
                    return
                }
                receive(packet)
            }
        }
        // The descriptor cannot be reused until Dispatch has stopped
        // monitoring it, even during a rapid disconnect/reconnect.
        closeOnCancel = true
        read.setCancelHandler { [fd] in Darwin.close(fd) }
        source = read
        read.resume()
    }
    func close() {
        guard let read = source else { return }
        source = nil
        read.cancel()
    }
    deinit { close(); if !closeOnCancel { Darwin.close(fd) } }

    @discardableResult
    func send(_ packet: M240Packet) -> Bool {
        guard !broken else { return false }
        let data = packet.bytes
        if data.withUnsafeBytes({ Darwin.send(fd, $0.baseAddress, $0.count, MSG_DONTWAIT) }) != data.count {
            broken = true
        }
        return !broken
    }

    // Only the transition handshake can wait. Never wait for a packet while
    // delivering keyboard or mouse movement in an established session.
    func next(until deadline: Double? = nil) -> M240Packet? {
        guard !broken else { return nil }
        if let deadline {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else { return nil }
            var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&descriptor, 1, Int32(ceil(remaining * 1000))) > 0 else { return nil }
        }
        var bytes = [UInt8](repeating: 0, count: 21)
        let n = Darwin.recv(fd, &bytes, 21, MSG_DONTWAIT)
        if n < 0 && (errno == EAGAIN || errno == EINTR) { return nil }
        guard n == 20, let packet = M240Packet(Array(bytes.prefix(n))) else { broken = true; return nil }
        return packet
    }
}

struct M240Approach {
    private var horizontal = 0
    private var time = -Double.infinity
    mutating func observe(dx: Int, now: Double) {
        if dx != 0 { horizontal = dx; time = now }
    }
    func accepts(_ direction: Int, at now: Double) -> Bool {
        if direction == 0 { return true } // Explicit "control" button on A.
        return now >= time && now - time <= 0.10 &&
            ((direction == -1 && horizontal < 0) || (direction == 1 && horizontal > 0))
    }
}

// Only this child opens the mouse. It has no UI, no USB session and no event
// tap. The parent watches its replies, and a dead or frozen parent loses the
// exclusive connection independently of AppKit and its timers.
final class M240Worker {
    static let flag = "--twindesk-m240-worker"
    private let link: M240Channel
    private var activity: M240Activity?
    private var mouse: M240Device?
    private var approach = M240Approach()
    private var serial: UInt32?
    private var awaitingFirstReportUntil: Double?
    private let parent = getppid()
    private var lastPing = ProcessInfo.processInfo.systemUptime
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    private init() { link = M240Channel(fd: STDIN_FILENO) }

    private func sameExecutable() -> Bool {
        func path(_ pid: pid_t) -> String? {
            var path = [CChar](repeating: 0, count: 4096)
            guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return nil }
            return String(cString: path)
        }
        guard parent > 1, let own = path(getpid()), path(parent) == own else { return false }
        var kind: Int32 = 0
        var length = socklen_t(MemoryLayout<Int32>.size)
        return getsockopt(link.fd, SOL_SOCKET, SO_TYPE, &kind, &length) == 0 && kind == SOCK_DGRAM
    }
    static func run() -> Never {
        let worker = M240Worker()
        guard worker.sameExecutable(), worker.link.next(until: worker.now + 1)?.op == .start else { exit(64) }
        signal(SIGALRM, SIG_DFL)
        alarm(4)
        let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                             reason: "TwinDesk M240 B")
        worker.listen()
        return withExtendedLifetime((worker, activity)) { () -> Never in
            while true { CFRunLoopRunInMode(CFRunLoopMode.defaultMode, 0.1, false) }
        }
    }
    private func finish(_ code: Int32) -> Never {
        if code != 0 { link.send(M240Packet(.failed)) }
        // Process exit is also the last resort for a hung driver close.
        alarm(1)
        activity?.close()
        if serial != nil { _ = mouse?.close() }
        exit(code)
    }
    private func prepare() {
        guard M240Hardware.access == "granted" else { finish(77) }
        let targets = M240Hardware.targets()
        guard targets.count == 1, let id = targets.first, let m = M240Device(id: id) else { finish(77) }
        mouse = m
        approach = M240Approach()
        activity = M240Activity(id: id, moved: { [weak self] dx, _ in
            guard let self, self.serial == nil else { return }
            self.approach.observe(dx: dx, now: ProcessInfo.processInfo.systemUptime)
        }, lost: { [weak self] in self?.lost() })
        guard activity != nil else { finish(77) }
    }
    // Do not unschedule a callback while the HID stack is still executing it.
    private var stopping = false
    private func lost() {
        guard !stopping else { return }
        stopping = true
        DispatchQueue.main.async { [weak self] in self?.finish(1) }
    }
    private func listen() {
        link.listen { [weak self] packet in
            guard let self, !self.stopping else { return }
            guard let packet, self.parent == getppid() else { self.finish(1) }
            self.handle(packet)
        }
        let timer = Timer(timeInterval: 0.20, repeats: true) { [weak self] _ in
            guard let self else { return }
            if self.parent != getppid() || self.now - self.lastPing > 1.25 ||
                self.mouse?.valid != true || (self.serial != nil && IsSecureEventInputEnabled()) ||
                self.now > (self.awaitingFirstReportUntil ?? .infinity) {
                self.finish(1)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        prepare()
        guard link.send(M240Packet(.ready)) else { finish(1) }
    }
    private func acquire(_ packet: M240Packet, recheck: Bool) {
        guard !stopping, parent == getppid(), serial == nil, packet.serial != 0,
              let mouse, now - packet.stamp < 0.075, !IsSecureEventInputEnabled() else { finish(1) }
        guard approach.accepts(packet.report.dx, at: now) else {
            // The edge observer and IOHID do not share a queue. On a fast
            // sweep the first report can land just after the edge request.
            // Yield once, without delaying an already matched crossing.
            if recheck {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.012) { [weak self] in
                    self?.acquire(packet, recheck: false)
                }
            } else if !link.send(M240Packet(.unrelated, packet.serial)) { finish(1) }
            return
        }
        guard activity?.close() == true else { finish(1) }
        activity = nil
        guard mouse.seize(onReport: { [weak self] report in
            guard let self, !self.stopping, let serial = self.serial else { return }
            self.awaitingFirstReportUntil = nil
            if !self.link.send(M240Packet(.motion, serial, report)) { self.lost() }
        }, onLost: { [weak self] in self?.lost() }) else { finish(1) }
        serial = packet.serial
        // An open with no callbacks must not leave a dead pointer indefinitely.
        awaitingFirstReportUntil = now + 5
        guard link.send(M240Packet(.granted, packet.serial)) else { finish(1) }
    }
    private func handle(_ packet: M240Packet) {
        switch packet.op {
        case .ping:
            guard now - packet.stamp < 1.25 else { finish(1) }
            lastPing = now
            alarm(3)
            link.send(M240Packet(.pong))
        case .acquire: acquire(packet, recheck: true)
        case .release:
            guard serial == packet.serial, let device = mouse else { finish(1) }
            serial = nil
            awaitingFirstReportUntil = nil
            guard device.close() else { finish(1) }
            mouse = nil
            guard link.send(M240Packet(.released, packet.serial)) else { finish(1) }
            prepare()
        case .stop: finish(0)
        default: finish(1)
        }
        if link.broken { finish(1) }
    }
}
