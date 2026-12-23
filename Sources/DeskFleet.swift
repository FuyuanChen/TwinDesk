import Foundation

extension DesktopSide {
    var opposite: DesktopSide { self == .left ? .right : .left }
    var title: String { self == .left ? "左侧" : "右侧" }
}

extension CableRoute {
    // Physical ports are scoped by interface. Test endpoints on lo0 have distinct ports.
    var slot: String {
        #if LAB_TESTING
        if link.name == "lo0" { return "\(link.index):\(port.rawValue)" }
        #endif
        return String(link.index)
    }
}

/// A non-secret projection for display and layout. Never select a trusted peer by USB port.
struct DeviceCard {
    let id: String
    let role: Role
    let name: String
    let side: DesktopSide
}

/// Keychain stores trust. UserDefaults can influence labels and placement, never authentication.
final class DeviceBook {
    private let store: PeerStore
    private let defaults: UserDefaults
    private static let automatic = "usbRememberedPeer"
    private static let roleKey = "automaticRole"
    private var peers = [RememberedPeer]()
    private var loaded = false
    private(set) var cards = [DeviceCard]()

    init(store: PeerStore, defaults: UserDefaults) {
        self.store = store
        self.defaults = defaults
    }

    var enabled: Bool { defaults.bool(forKey: Self.automatic) }
    var role: Role? {
        if let saved = defaults.string(forKey: Self.roleKey) {
            let preference: Role = saved == "receiver" ? .receiver : .sender
            if peers.contains(where: { $0.role == preference }) { return preference }
        }
        return peers.first?.role
    }

    func select(_ role: Role) {
        defaults.set(role == .sender ? "sender" : "receiver", forKey: Self.roleKey)
    }

    func candidates(_ role: Role, excluding active: Set<String>) -> [RememberedPeer] {
        peers.filter { $0.role == role && !active.contains($0.id) }
    }

    func contains(_ peer: RememberedPeer) -> Bool { peers.contains(peer) }

    func restore() throws {
        guard enabled, !loaded else { return }
        peers = try store.loadAll()
        loaded = true
        reload()
    }

    func save(_ peer: RememberedPeer, side: DesktopSide) throws {
        // When transitioning from 0.3.4, pin the previous layout before adding a new peer.
        if !loaded {
            peers = try store.loadAll()
            loaded = true
            reload()
        }
        try store.save(peer)
        peers.removeAll { $0 == peer }
        peers.insert(peer, at: 0)
        select(peer.role)
        defaults.set(side.rawValue, forKey: "side." + peer.id)
        reload()
    }

    func forget(_ id: String) throws {
        guard cards.contains(where: { $0.id == id }) else { return }
        try store.forget(id: id)
        peers.removeAll { $0.id == id }
        defaults.removeObject(forKey: "label." + id)
        defaults.removeObject(forKey: "side." + id)
        reload()
    }

    func forgetAll() throws {
        try store.forget()
        for card in cards {
            defaults.removeObject(forKey: "label." + card.id)
            defaults.removeObject(forKey: "side." + card.id)
        }
        peers = []
        loaded = true
        reload()
    }

    @discardableResult func rename(_ id: String, to text: String) -> Bool {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cards.contains(where: { $0.id == id }), (1...20).contains(name.count),
              name.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil,
              !cards.contains(where: { $0.id != id && $0.name.caseInsensitiveCompare(name) == .orderedSame })
        else { return false }
        defaults.set(name, forKey: "label." + id)
        reload()
        return true
    }

    func place(_ id: String, at side: DesktopSide) {
        guard cards.contains(where: { $0.id == id && $0.role == .sender }) else { return }
        defaults.set(side.rawValue, forKey: "side." + id)
        reload()
    }

    private func reload() {
        defaults.set(!peers.isEmpty, forKey: Self.automatic)
        if peers.isEmpty { defaults.removeObject(forKey: Self.roleKey) }
        let fallback = defaults.string(forKey: "desktopSide").flatMap(DesktopSide.init) ?? .right
        var used = Set(peers.compactMap { defaults.string(forKey: "label." + $0.id)?.lowercased() })
        cards = peers.map { peer in
            let id = peer.id
            let side = defaults.string(forKey: "side." + id).flatMap(DesktopSide.init) ?? fallback
            let base = peer.role == .sender ? "Mac B" : "Mac A"
            var name = defaults.string(forKey: "label." + id) ?? ""
            if name.isEmpty {
                name = base
                var number = 1
                while used.contains(name.lowercased()) {
                    number += 1
                    name = peer.role == .sender && number == 2 ? "Mac C" : "\(base) · \(number)"
                }
                used.insert(name.lowercased())
                defaults.set(name, forKey: "label." + id)
            }
            if defaults.object(forKey: "side." + id) == nil {
                defaults.set(side.rawValue, forKey: "side." + id)
            }
            return DeviceCard(id: id, role: peer.role, name: name, side: side)
        }
    }
}

/// A session owns its own stream, but a single Mac can only give its input to one target.
final class DeskLink {
    let session: Session
    let control: DesktopControl
    let id: String?
    var side: DesktopSide
    var name: String

    init(session: Session, card: DeviceCard?, side: DesktopSide, background: Bool, temporaryName: String) {
        self.session = session
        self.id = card?.id
        self.name = card?.name ?? temporaryName
        self.side = side
        control = DesktopControl(session: session, side: side, backgroundEnabled: background)
    }

    func move(to side: DesktopSide) {
        self.side = side
        control.setSide(side)
    }

    func stop() {
        session.update = { _ in }
        control.stop()
        session.stop()
    }
}

/// A failed peer cannot slow down the other cable. Replug or explicit resume resets retries.
struct ReconnectSchedule {
    private var attempts = [String: (retry: TimeInterval, delay: TimeInterval)]()

    func ready(_ slot: String, now: TimeInterval) -> Bool { now >= (attempts[slot]?.retry ?? 0) }

    mutating func failed(_ slot: String, now: TimeInterval, wasLive: Bool = false) {
        let delay = wasLive ? 1 : min(30, 2 * (attempts[slot]?.delay ?? 1))
        attempts[slot] = (now + delay, delay)
    }

    mutating func clear(_ slot: String) { attempts.removeValue(forKey: slot) }
    mutating func retain(_ slots: Set<String>) { attempts = attempts.filter { slots.contains($0.key) } }
}
