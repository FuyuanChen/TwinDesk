import Darwin
import Foundation
import Network

// Only ephemeral public keys travel over UDP. The response echoes A's key
// so an old answer cannot be mistaken for a new connection.
final class Discovery {
    static let request = Data("TDS1?".utf8)
    static let reply = Data("TDS1!".utf8)
    private let requestPrefix: Data
    private let replyPrefix: Data
    private let route: CableRoute
    private let role: Role
    private let key: Data
    private let local: in_addr
    private var reader: DispatchSourceRead?
    private var timer: DispatchSourceTimer?
    private var selected: (peer: sockaddr_in, key: Data)?
    private var ready = false
    private var found: ((IPv4Address, Data) -> Void)?
    private var failed: ((String) -> Void)?
    private var started = false

    init(route: CableRoute, role: Role, publicKey: Data, reconnecting: Bool = false) {
        // Keep manual pairing (including 0.3.x) isolated from remembered
        // peers. Discovery reveals no long-lived identifier or credential.
        requestPrefix = reconnecting ? Data("TDR1?".utf8) : Self.request
        replyPrefix = reconnecting ? Data("TDR1!".utf8) : Self.reply
        self.route = route
        self.role = role
        self.key = publicKey
        self.local = in_addr(s_addr: inet_addr(route.link.address))
    }

    private func address(_ ip: in_addr_t, port: UInt16) -> sockaddr_in {
        var a = sockaddr_in()
        a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        a.sin_family = sa_family_t(AF_INET)
        a.sin_addr.s_addr = ip
        a.sin_port = port.bigEndian
        return a
    }

    func start(found: @escaping (IPv4Address, Data) -> Void, failed: @escaping (String) -> Void) {
        guard !started else { return }
        started = true
        guard route.current, key.count == 32 else { return failed("USB 接口不可用，请重新配对") }
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return failed("无法打开 USB 发现端口") }
        func option(_ level: Int32, _ name: Int32, _ value: UInt32 = 1) -> Bool {
            var v = value
            return setsockopt(fd, level, name, &v, socklen_t(MemoryLayout.size(ofValue: v))) == 0
        }
        // B needs a wildcard address to receive broadcasts. Bind the socket
        // to the USB interface first and verify the incoming index separately.
        var bindAddress = role == .receiver ? address(INADDR_ANY, port: route.port.rawValue)
                                             : address(local.s_addr, port: 0)
        guard option(IPPROTO_IP, IP_BOUND_IF, route.link.index),
              option(IPPROTO_IP, IP_PKTINFO), option(SOL_SOCKET, SO_BROADCAST),
              fcntl(fd, F_SETFL, O_NONBLOCK) == 0,
              withUnsafePointer(to: &bindAddress, { ptr in
                  ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                      Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                  }
              }) == 0 else {
            close(fd)
            return failed("无法绑定 USB 发现端口，请检查网络权限或端口占用")
        }
        self.found = found
        self.failed = failed
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        source.setCancelHandler { close(fd) }
        source.setEventHandler { [weak self] in self?.read() }
        reader = source
        source.resume()
        if role == .sender {
            let t = DispatchSource.makeTimerSource(queue: .main)
            t.schedule(deadline: .now(), repeating: .milliseconds(500))
            t.setEventHandler { [weak self] in self?.requestPeer() }
            timer = t
            t.resume()
        }
    }

    private func requestPeer() {
        guard reader != nil else { return }
        var broadcast = INADDR_BROADCAST
        #if LAB_TESTING
        if route.nic.type == .loopback { broadcast = local.s_addr }
        #endif
        send(requestPrefix + key, to: address(broadcast, port: route.port.rawValue))
    }

    private func read() {
        guard reader != nil else { return }
        var remote = sockaddr_in()
        var data = Data(count: replyPrefix.count + 64)
        let length = exchange(&data, &remote, sending: false)
        let prefix = role == .receiver ? requestPrefix : replyPrefix + key
        let ip = remote.sin_addr.s_addr
        guard length == prefix.count + 32, data.starts(with: prefix),
              remote.sin_family == AF_INET, remote.sin_port != 0,
              role == .receiver || remote.sin_port == route.port.rawValue.bigEndian,
              let address = IPv4Address(withUnsafeBytes(of: ip) { Data($0) }, route.nic),
              let peer = route.destination(for: address) else { return }
        let peerKey = data.subdata(in: prefix.count..<length)
        if let selected {
            guard ready, selected.peer.sin_addr.s_addr == ip,
                  selected.peer.sin_port == remote.sin_port, selected.key == peerKey else { return }
            return send(replyPrefix + peerKey + key, to: remote)
        }
        guard route.current else { return fail("USB 接口已改变，请重新配对") }
        selected = (remote, peerKey)
        let callback = found
        found = nil
        if role == .sender { stop() }
        callback?(peer, peerKey)
    }

    // B sends the first answer only when its TCP listener is ready.
    func readyToReply() {
        guard role == .receiver, reader != nil, !ready, let selected else { return }
        ready = true
        send(replyPrefix + selected.key + key, to: selected.peer)
    }

    private func send(_ packet: Data, to target: sockaddr_in) {
        guard route.current else { return fail("USB 接口已改变，请重新配对") }
        var data = packet, remote = target
        if exchange(&data, &remote, sending: true) < 0 {
            switch errno {
            case EINTR, EAGAIN, ENOBUFS, EHOSTUNREACH, EHOSTDOWN: break // retry with the next request
            default: fail("USB 发现失败，请检查两端的本地网络权限")
            }
        }
    }

    // Darwin IP_PKTINFO gives the receiving interface. For sends, leave its
    // interface field zero to preserve IP_BOUND_IF and pin the local source.
    private func exchange(_ data: inout Data, _ endpoint: inout sockaddr_in, sending: Bool) -> Int {
        guard let reader else { return -1 }
        let fd = Int32(reader.handle)
        typealias Control = (cmsghdr, in_pktinfo)
        let size = socklen_t(MemoryLayout<Control>.size)
        var control = (cmsghdr(cmsg_len: size, cmsg_level: IPPROTO_IP, cmsg_type: IP_PKTINFO), in_pktinfo())
        control.1.ipi_spec_dst = local
        var message = msghdr()
        let count = withUnsafeMutableBytes(of: &endpoint) { addr in
            withUnsafeMutableBytes(of: &control) { info in
                data.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
                    var iov = iovec(iov_base: bytes.baseAddress, iov_len: bytes.count)
                    return withUnsafeMutablePointer(to: &iov) { vector in
                        message.msg_name = addr.baseAddress
                        message.msg_namelen = socklen_t(addr.count)
                        message.msg_iov = vector
                        message.msg_iovlen = 1
                        message.msg_control = info.baseAddress
                        message.msg_controllen = size
                        return sending ? sendmsg(fd, &message, 0) : recvmsg(fd, &message, 0)
                    }
                }
            }
        }
        if sending || count < 0 { return count }
        guard message.msg_flags & (MSG_TRUNC | MSG_CTRUNC) == 0, message.msg_controllen == size,
              control.0.cmsg_len == size, control.0.cmsg_level == IPPROTO_IP,
              control.0.cmsg_type == IP_PKTINFO, control.1.ipi_ifindex == route.link.index else { return 0 }
        return count
    }

    private func fail(_ reason: String) {
        let callback = failed
        stop()
        callback?(reason)
    }

    func stop() {
        timer?.cancel(); timer = nil
        reader?.cancel(); reader = nil
        found = nil; failed = nil
    }

    deinit { stop() }
}
