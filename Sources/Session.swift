import Foundation
import Network
import Security
import CryptoKit

// Both discovery and TLS must use the one selected USB interface.
struct CableRoute {
    let link: USBLink
    let nic: NWInterface
    let local: IPv4Address
    let port: NWEndpoint.Port

    init?(_ link: USBLink) {
        guard USBLink.available().contains(link) else { return nil }
        self.init(checked: link, port: 41874)
    }

    private init?(checked link: USBLink, port: NWEndpoint.Port) {
        guard let local = IPv4Address(link.address + "%" + link.name),
              let nic = local.interface, nic.name == link.name,
              nic.index == Int(link.index) else { return nil }
        self.link = link
        self.nic = nic
        self.local = local
        self.port = port
    }
    var current: Bool {
        #if LAB_TESTING
        if nic.type == .loopback { return link.name == "lo0" && link.address == "127.0.0.1" }
        #endif
        return USBLink.available().contains(link)
    }
    func destination(for remote: IPv4Address) -> IPv4Address? {
        guard remote.interface?.index == nic.index else { return nil }
        #if LAB_TESTING
        if nic.type == .loopback { return remote.rawValue == local.rawValue ? local : nil }
        #endif
        guard Self.usableAddress(remote, local: local) else { return nil }
        return remote
    }
    static func usableAddress(_ remote: IPv4Address, local: IPv4Address) -> Bool {
        guard remote.isLinkLocal, remote.rawValue != local.rawValue else { return false }
        let third = Array(remote.rawValue)[2]
        return third > 0 && third < 255
    }
    #if LAB_TESTING
    static func loopback(_ port: UInt16) -> CableRoute {
        CableRoute(checked: USBLink(name: "lo0", index: if_nametoindex("lo0"), address: "127.0.0.1"),
                   port: NWEndpoint.Port(rawValue:port)!)!
    }
    #endif

    func permits(_ path: NWPath?, peer: IPv4Address?) -> Bool {
        guard let path, path.status == .satisfied, let peer, destination(for: peer) != nil,
              path.availableInterfaces.contains(where: { $0.index == nic.index && $0.name == nic.name }),
              case .hostPort(.ipv4(let src),_)? = path.localEndpoint,
              case .hostPort(.ipv4(let dst),_)? = path.remoteEndpoint,
              src.rawValue == local.rawValue,
              src.interface == nil || src.interface?.index == nic.index,
              dst.interface == nil || dst.interface?.index == nic.index,
              dst.rawValue == peer.rawValue else { return false }
        #if LAB_TESTING
        if nic.type == .loopback { return src.rawValue == IPv4Address.loopback.rawValue && dst.rawValue == src.rawValue }
        #endif
        return !path.usesInterfaceType(.wifi) && !path.usesInterfaceType(.cellular) &&
            !path.usesInterfaceType(.loopback)
    }

    func parameters(_ psk: Data, role: Role) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        let key = psk.withUnsafeBytes { DispatchData(bytes: $0) }
        let id = Data("twindesk-usb-v2".utf8).withUnsafeBytes { DispatchData(bytes: $0) }
        sec_protocol_options_add_pre_shared_key(options, key as __DispatchData, id as __DispatchData)
        // Network.framework's external PSK suite uses the TLS 1.2 PSK profile.
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)
        let cipher = tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))!
        sec_protocol_options_append_tls_ciphersuite(options, cipher)
        sec_protocol_options_set_tls_resumption_enabled(options, false)
        sec_protocol_options_set_tls_tickets_enabled(options, false)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 12
        let p = NWParameters(tls: tls, tcp: tcp)
        p.includePeerToPeer = false
        p.preferNoProxies = true
        p.acceptLocalOnly = true
        p.requiredInterface = nic
        p.requiredLocalEndpoint = .hostPort(host: .ipv4(local), port: role == .receiver ? port : .any)
        p.prohibitedInterfaceTypes = [.wifi,.cellular]
        return p
    }
}

enum SessionUpdate {
    case listening, pairing, prompt, active, display(Frame), closed(String)
}

// Each cable has its own discovery, listener, deadlines and input gate.
// All state transitions occur on the main queue.
final class Session {
    let route: CableRoute
    let role: Role
    private var gate: Gate
    private var discovery: Discovery?
    private var listener: NWListener?
    private var connection: NWConnection?
    private var peer: IPv4Address?
    private var timer: DispatchSourceTimer?
    private var deadline: Double = 0
    private var pending = 0
    private var incoming = 0
    private var connected = false
    private var ended = false
    private(set) var userStopped = false
    private var reconnecting = false
    private var pendingPeer: RememberedPeer?
    private var reconnectPeer: RememberedPeer?
    private var now: Double { ProcessInfo.processInfo.systemUptime }
    var update: (SessionUpdate) -> Void = { _ in }
    var desktopSize: CGSize { CGSize(width: CGFloat(gate.width), height: CGFloat(gate.height)) }
    // Only the approved, live manual desktop session may enroll a peer.
    // A reconnect never replaces the credential used to authenticate it.
    var rememberedPeer: RememberedPeer? {
        guard !ended, connected, gate.stage == .live else { return nil }
        return pendingPeer
    }
    // Never trust a discovery match until TLS authenticates it on this path.
    var authenticatedPeer: RememberedPeer? {
        guard !ended, connected else { return nil }
        return reconnectPeer
    }
    init(route: CableRoute, role: Role, mode: Mode = .window) {
        self.route = route
        self.role = role
        gate = Gate(role: role, mode: mode)
    }
    func start(_ invite: Invitation) {
        let ephemeral = PairingKey()
        begin(publicKey: ephemeral.publicKey) { [role] key, _ in
            try ephemeral.sessionKey(peer: key, invitation: invite, role: role)
        }
    }

    func reconnect(_ peer: RememberedPeer) {
        reconnect([peer], legacy: false)
    }

    #if LAB_TESTING
    var testWithholdHeartbeat = false
    func expireForTesting() { deadline = 0 }

    func reconnectLegacy(_ peer: RememberedPeer) {
        reconnect([peer], legacy: true)
    }
    #endif

    func reconnect(_ candidates: [RememberedPeer]) {
        reconnect(candidates.filter { $0.role == role }, legacy: false)
    }

    private func reconnect(_ candidates: [RememberedPeer], legacy: Bool) {
        guard !ended, timer == nil else { return }
        guard gate.mode == .desktop, (1...RememberedPeer.limit).contains(candidates.count),
              candidates.allSatisfy({ $0.role == role && $0.secret.count == 32 }) else {
            return stop("已保存的设备与当前角色或模式不匹配，请重新配对")
        }
        // TLS authenticates a fresh X25519 exchange bound to the enrolled
        // secret and both public keys in A/B order. Never reuse a TLS PSK.
        let local = Curve25519.KeyAgreement.PrivateKey()
        let publicKey = local.publicKey.rawRepresentation
        begin(publicKey: publicKey, peers: candidates, legacy: legacy) { [role] key, selected in
            guard let peer = selected else { throw PeerStoreError.invalidRecord }
            let remote = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: key)
            let shared = try local.sharedSecretFromKeyAgreement(with: remote)
            let ordered = role == .sender ? publicKey + key : key + publicKey
            let psk = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: peer.secret,
                sharedInfo: Data("TwinDesk USB desktop reconnect TLS v1".utf8) + ordered, outputByteCount: 32)
            return psk.withUnsafeBytes { Data($0) }
        }
    }

    private func begin(publicKey: Data, peers: [RememberedPeer] = [], legacy: Bool = false,
                       sessionKey: @escaping (Data, RememberedPeer?) throws -> Data) {
        guard !ended, timer == nil else { return }
        guard route.current else { return stop("USB 接口不可用") }
        let reconnecting = !peers.isEmpty
        self.reconnecting = reconnecting
        let timer = DispatchSource.makeTimerSource(queue:.main)
        self.timer = timer
        timer.schedule(deadline:.now() + 1, repeating:1)
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        let probe = Discovery(route: route, role: role, publicKey: publicKey,
                              reconnecting: reconnecting, candidates: legacy ? [] : peers)
        discovery = probe
        deadline = now + (role == .receiver ? 180 : 15)
        probe.start(found: { [weak self] address, key in
            guard let self, !self.ended, self.peer == nil else { return }
            let selected = legacy ? peers.first : self.discovery?.matchedPeer
            guard self.now <= self.deadline, self.route.current,
                  let dst = self.route.destination(for: address), key != publicKey,
                  let psk = try? sessionKey(key, selected)
            else { return self.stop(reconnecting ? "USB 重连请求无效或已过期" : "USB 配对请求无效或已过期，请重新生成配对码") }
            if !reconnecting && self.gate.mode == .desktop {
                let secret = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: psk),
                    salt: Data("TwinDesk USB desktop enrollment v1".utf8),
                    info: Data("remembered peer".utf8), outputByteCount: 32)
                self.pendingPeer = RememberedPeer(role: self.role, secret: secret.withUnsafeBytes { Data($0) })
            }
            self.reconnectPeer = selected
            self.peer = dst
            self.connect(dst, using: self.route.parameters(psk, role: self.role))
        }, failed: { [weak self] reason in self?.stop(reason) },
           listening: { [weak self] in self?.update(.listening) })
    }

    private func connect(_ dst: IPv4Address, using p: NWParameters) {
        deadline = now + 20
        if role == .sender {
            attach(NWConnection(host:.ipv4(dst),port:route.port,using:p))
            return
        }
        do {
            let l = try NWListener(using:p)
            listener = l
            l.stateUpdateHandler = { [weak self,weak l] state in
                guard let self, let l, self.listener === l, !self.ended else { return }
                #if LAB_TESTING
                print("loopback listener", state)
                #endif
                switch state {
                case .ready:
                    guard l.port == self.route.port else { return self.stop("端口绑定失败") }
                    self.discovery?.readyToReply()
                case .failed: self.stop("无法在 USB 接口等待连接，请检查网络权限或端口占用")
                default: break
                }
            }
            l.newConnectionHandler = { [weak self, weak l] c in
                // A different endpoint must not consume the pending listener.
                guard let self, let l, self.listener === l, !self.ended, self.connection == nil,
                      case .hostPort(.ipv4(let incoming), _) = c.endpoint,
                      incoming.rawValue == dst.rawValue,
                      incoming.interface == nil || incoming.interface?.index == self.route.nic.index,
                      !self.expired() else { c.cancel(); return }
                self.discovery?.stop()
                self.discovery = nil
                self.listener?.cancel()
                self.listener = nil
                self.attach(c)
            }
            l.start(queue:.main)
        } catch { stop("无法开始配对，请检查 USB 接口") }
    }
    private func attach(_ c: NWConnection) {
        connection = c
        deadline = now + 20
        c.stateUpdateHandler = { [weak self,weak c] state in
            guard let self, let c, self.connection === c, !self.ended else { return }
            if c.currentPath?.unsatisfiedReason == .localNetworkDenied {
                return self.stop("请在系统设置的「隐私与安全性 → 本地网络」中允许 TwinDesk，再重新配对")
            }
            switch state {
            case .ready:
                guard self.route.current, self.route.permits(c.currentPath, peer:self.peer)
                else { return self.stop("接口或地址不匹配，已停止") }
                guard !self.connected, !self.expired() else { return }
                self.connected = true
                if self.role == .sender {
                    self.write(self.gate.mode == .desktop ? .requestDesktop : .request)
                    if !self.ended { self.deadline = self.now + 50; self.update(.pairing) }
                }
                self.read()
            case .failed(let err):
                #if LAB_TESTING
                print("Loopback connection error:",err)
                #endif
                switch err {
                case .tls: self.stop(self.reconnecting ? "已保存的设备验证失败，请重新配对" : "配对验证失败，请在 B 端重新生成 6 位配对码")
                default: self.stop("无法连接，请检查 USB、网络授权和对端窗口")
                }
            case .waiting where self.connected, .cancelled:
                self.stop("连接已断开")
            default: break
            }
        }
        c.pathUpdateHandler = { [weak self] path in
            guard let self, self.connected, !self.ended else { return }
            if !self.route.permits(path,peer:self.peer) { self.stop("网络路径已改变，配对结束") }
        }
        c.start(queue:.main)
    }
    func approve() {
        guard !ended, role == .receiver, gate.stage == .waiting, gate.mode == .window else { return }
        write(.allow)
        if !ended { deadline = now + 4; update(.active) }
    }
    func approveDesktop(width: UInt16, height: UInt16) {
        guard !ended, role == .receiver, gate.stage == .waiting, gate.mode == .desktop else { return }
        write(.allowDesktop(width, height))
        if !ended { deadline = now + 4; update(.active) }
    }
    func send(_ f: Frame) {
        guard !ended, role == .sender, gate.stage == .live else { return }
        switch f {
        case .point, .symbol, .leave, .tap, .desktop: write(f)
        default: break
        }
    }
    private func write(_ f: Frame) {
        guard !ended, let connection, !expired() else { return }
        guard pending < 80, gate.accept(f,from:role) else {
            return stop("发送队列已满或会话状态异常，已断开")
        }
        pending += 1
        connection.send(content:f.data,completion:.contentProcessed { [weak self] error in
            guard let self, !self.ended else { return }
            self.pending -= 1
            if error != nil { self.stop("发送失败，已断开") }
        })
    }
    private func read() {
        guard !ended, let connection else { return }
        connection.receive(minimumIncompleteLength:Frame.size,maximumLength:Frame.size) { [weak self] data,_,eof,error in
            guard let self, !self.ended, !self.expired() else { return }
            guard error == nil, !eof, let data else { return self.stop("对端已断开") }
            self.incoming += 1
            let budget = self.gate.mode == .desktop ? 1200 : 300
            guard self.incoming <= budget, let f = Frame(data) else {
                return self.stop("输入过快或数据异常，已断开")
            }
            guard self.gate.accept(f,from:self.role == .receiver ? .sender : .receiver) else {
                return self.stop("会话不匹配，请确认两端使用相同版本和模式")
            }
            switch f {
            case .request, .requestDesktop: self.deadline = self.now + 45; self.update(.prompt)
            case .allow, .allowDesktop: self.deadline = self.now + 4; self.update(.active)
            case .heartbeat: self.deadline = self.now + 4
            default: self.update(.display(f))
            }
            self.read()
        }
    }
    // The main queue may have been asleep past a deadline. Do not let an
    // already queued heartbeat, approval or input revive an expired session
    // before its timer handler gets a turn.
    private func expired() -> Bool {
        guard now > deadline else { return false }
        if peer == nil && role == .sender {
            stop("未发现 B 端，请核对版本、USB 连接和两端的本地网络权限")
        } else {
            stop(gate.stage == .live ? "对端无响应，已断开" : "配对超时，请重新开始")
        }
        return true
    }
    private func tick() {
        guard !ended else { return }
        guard route.current else { return stop("USB 接口已断开或改变") }
        guard !expired() else { return }
        incoming = 0
        #if LAB_TESTING
        if testWithholdHeartbeat { return }
        #endif
        if gate.stage == .live { write(.heartbeat) }
    }
    func disconnect() {
        guard !ended else { return }
        userStopped = true
        stop("已断开桌面控制")
    }
    func stop(_ reason: String = "会话已结束") {
        guard !ended else { return }
        ended = true
        pendingPeer = nil
        reconnectPeer = nil
        discovery?.stop(); discovery = nil
        timer?.cancel(); timer = nil
        listener?.cancel(); listener = nil
        connection?.forceCancel(); connection = nil
        update(.closed(reason))
        update = { _ in }
    }
    deinit { timer?.cancel(); listener?.cancel(); connection?.forceCancel() }
}
