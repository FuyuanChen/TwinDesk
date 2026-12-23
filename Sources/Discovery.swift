import Darwin
import Foundation
import Network
import CryptoKit

// TDR2 identifies a common pairing in one exchange. Each offer contains
// shuffled, per-attempt proofs padded to a fixed size. The reply names the
// selected pairing with a proof over both fresh keys. Neither proof grants
// access: the original authenticated TLS handshake still has to succeed.
struct ReconnectDiscovery {
    static let request = Data("TDR2?".utf8)
    static let reply = Data("TDR2!".utf8)
    static let requestSize = request.count + 32 + 32 * RememberedPeer.limit

    private static func proof(_ peer: RememberedPeer, _ data: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: peer.secret)))
    }

    static func offer(key: Data, peers: [RememberedPeer]) -> Data {
        let header = request + key
        var tags = peers.map { proof($0, header) }
        while tags.count < RememberedPeer.limit {
            tags.append(SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
        }
        tags.shuffle()
        return tags.reduce(into: header) { $0.append($1) }
    }

    static func match(_ packet: Data, peers: [RememberedPeer]) -> RememberedPeer? {
        guard packet.count == requestSize, packet.starts(with: request) else { return nil }
        let header = packet.prefix(request.count + 32)
        var tags = Set<Data>()
        for i in stride(from: header.count, to: packet.count, by: 32) {
            tags.insert(packet.dropFirst(i).prefix(32))
        }
        return peers.first { tags.contains(proof($0, header)) }
    }

    static func response(sender: Data, receiver: Data, peer: RememberedPeer) -> Data {
        let header = reply + sender + receiver
        return header + proof(peer, header)
    }

    static func verify(_ packet: Data, sender: Data, peers: [RememberedPeer]) -> RememberedPeer? {
        guard packet.count == reply.count + 96, packet.starts(with: reply + sender) else { return nil }
        return peers.first {
            HMAC<SHA256>.isValidAuthenticationCode(packet.suffix(32), authenticating: packet.dropLast(32),
                                                   using: SymmetricKey(data: $0.secret))
        }
    }
}

// The response echoes A's key so an old answer cannot be mistaken for
// a new connection. Manual pairing retains the original TDS1 format.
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
    private let candidates: [RememberedPeer]
    private let offer: Data?
    private var attempts = 0
    private var selected: (peer: sockaddr_in, packet: Data, reply: Data)?
    private(set) var matchedPeer: RememberedPeer?
    private var ready = false
    private var found: ((IPv4Address, Data) -> Void)?
    private var failed: ((String) -> Void)?
    private var listening: (() -> Void)?
    private var started = false

    init(route: CableRoute, role: Role, publicKey: Data, reconnecting: Bool = false,
         candidates: [RememberedPeer] = []) {
        // Keep manual pairing (including 0.3.x) isolated from remembered
        // peers. Discovery reveals no long-lived identifier or credential.
        requestPrefix = reconnecting ? Data("TDR1?".utf8) : Self.request
        replyPrefix = reconnecting ? Data("TDR1!".utf8) : Self.reply
        self.route = route
        self.role = role
        self.key = publicKey
        self.candidates = candidates
        offer = role == .sender && !candidates.isEmpty
            ? ReconnectDiscovery.offer(key: publicKey, peers: candidates) : nil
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

    func start(found: @escaping (IPv4Address, Data) -> Void, failed: @escaping (String) -> Void,
               listening: (() -> Void)? = nil) {
        guard !started else { return }
        started = true
        self.found = found
        self.failed = failed
        self.listening = listening
        bindSocket(attempt: 0)
    }

    private func bindSocket(attempt: Int) {
        guard found != nil else { return } // a delayed retry was cancelled
        guard route.current, key.count == 32 else { return fail("USB 接口不可用，请重新配对") }
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return fail("无法打开 USB 发现端口") }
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
            let busy = errno == EADDRINUSE
            close(fd)
            // A cancelled DispatchSource closes its descriptor asynchronously.
            // Give that close two short turns, without allowing a second reader
            // to take over a live port via SO_REUSEPORT.
            if busy && role == .receiver && attempt < 2 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.025) { [weak self] in
                    self?.bindSocket(attempt: attempt + 1)
                }
                return
            }
            return fail("无法绑定 USB 发现端口，请检查网络权限或端口占用")
        }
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
        } else {
            let callback = listening
            listening = nil
            callback?()
        }
    }

    private func requestPeer() {
        guard reader != nil else { return }
        var broadcast = INADDR_BROADCAST
        #if LAB_TESTING
        if route.nic.type == .loopback { broadcast = local.s_addr }
        #endif
        attempts += 1
        // A legacy peer has no way to select among multiple secrets. Offer
        // TDR1 on retries only when there is exactly one possible credential.
        let legacy = candidates.count == 1 && attempts % 3 == 0
        let packet = legacy ? requestPrefix + key : (offer ?? requestPrefix + key)
        send(packet, to: address(broadcast, port: route.port.rawValue))
    }

    private func read() {
        guard reader != nil else { return }
        var remote = sockaddr_in()
        var data = Data(count: ReconnectDiscovery.requestSize)
        let length = exchange(&data, &remote, sending: false)
        let ip = remote.sin_addr.s_addr
        guard length > 0, length <= data.count,
              remote.sin_family == AF_INET, remote.sin_port != 0,
              role == .receiver || remote.sin_port == route.port.rawValue.bigEndian,
              let address = IPv4Address(withUnsafeBytes(of: ip) { Data($0) }, route.nic),
              let peer = route.destination(for: address) else { return }
        data.count = length
        if let selected {
            guard ready, selected.peer.sin_addr.s_addr == ip,
                  selected.peer.sin_port == remote.sin_port, selected.packet == data else { return }
            return send(selected.reply, to: remote)
        }
        let peerKey: Data
        if !candidates.isEmpty, role == .receiver,
           let match = ReconnectDiscovery.match(data, peers: candidates) {
            peerKey = data.subdata(in: ReconnectDiscovery.request.count..<(ReconnectDiscovery.request.count + 32))
            matchedPeer = match
            let reply = ReconnectDiscovery.response(sender: peerKey, receiver: key, peer: match)
            selected = (remote, data, reply)
        } else if !candidates.isEmpty, role == .sender,
                  let match = ReconnectDiscovery.verify(data, sender: key, peers: candidates) {
            peerKey = Data(data.dropLast(32).suffix(32))
            matchedPeer = match
        } else {
            let prefix = role == .receiver ? requestPrefix : replyPrefix + key
            guard candidates.count <= 1, length == prefix.count + 32, data.starts(with: prefix) else { return }
            peerKey = Data(data.suffix(32))
            matchedPeer = candidates.first
            selected = (remote, data, replyPrefix + peerKey + key)
        }
        guard route.current else { return fail("USB 接口已改变，请重新配对") }
        let callback = found
        found = nil
        if role == .sender { stop() }
        callback?(peer, peerKey)
    }

    // B sends the first answer only when its TCP listener is ready.
    func readyToReply() {
        guard role == .receiver, reader != nil, !ready, let selected else { return }
        ready = true
        send(selected.reply, to: selected.peer)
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
        found = nil; failed = nil; listening = nil
    }

    deinit { stop() }
}
