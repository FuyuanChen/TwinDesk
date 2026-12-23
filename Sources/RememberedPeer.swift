import Foundation
import Security
import CryptoKit

struct RememberedPeer: Equatable {
    // Bounds both the protected record and the fixed-size discovery packet.
    static let limit = 32
    let role: Role
    let secret: Data
    // A local preference key only. Re-pairing gives a new identity. Cache
    // this once: UI and reconnect polling compare ids on the main queue.
    let id: String

    init?(role: Role, secret: Data) {
        guard secret.count == 32 else { return nil }
        self.role = role
        self.secret = secret
        let record = Self.encoded(role, secret)
        id = SHA256.hash(data: Data("TwinDesk local pairing id v1".utf8) + record)
            .prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    private static func encoded(_ role: Role, _ secret: Data) -> Data {
        Data([1, role == .sender ? 0 : 1]) + secret
    }
    fileprivate var record: Data { Self.encoded(role, secret) }

    fileprivate init?(record: Data) {
        guard record.count == 34, record.first == 1,
              let tag = record.dropFirst().first, tag <= 1 else { return nil }
        self.init(role: tag == 0 ? .sender : .receiver, secret: Data(record.suffix(32)))
    }
}

enum PeerStoreError: Error { case full, invalidRecord }

/// All trust lives in one local, non-synchronizing keychain item. Read it once
/// at startup and on explicit edits, never on each background discovery tick.
class PeerStore {
    func load() throws -> RememberedPeer? { try loadAll().first }

    func loadAll() throws -> [RememberedPeer] {
        guard let value = try readValue() else { return [] }
        // Original, single-peer v1 records are read without any rewrite.
        if let original = RememberedPeer(record: value) { return [original] }
        guard value.first == 2, let n = value.dropFirst().first,
              (2...RememberedPeer.limit).contains(Int(n)),
              value.count == 2 + Int(n) * 34 else { throw PeerStoreError.invalidRecord }
        var peers = [RememberedPeer]()
        for offset in stride(from: 2, to: value.count, by: 34) {
            let bytes = value.dropFirst(offset).prefix(34)
            guard let peer = RememberedPeer(record: bytes), !peers.contains(peer) else {
                throw PeerStoreError.invalidRecord
            }
            peers.append(peer)
        }
        return peers
    }

    func save(_ peer: RememberedPeer) throws {
        var peers = try loadAll()
        let existing = !peers.isEmpty
        peers.removeAll { $0 == peer }
        guard peers.count < RememberedPeer.limit else { throw PeerStoreError.full }
        peers.insert(peer, at: 0)
        try store(peers, existing: existing)
    }

    func forget(id: String) throws {
        var peers = try loadAll()
        guard let index = peers.firstIndex(where: { $0.id == id }) else { return }
        peers.remove(at: index)
        if peers.isEmpty { try forget() }
        else { try store(peers, existing: true) }
    }

    private func store(_ peers: [RememberedPeer], existing: Bool) throws {
        // Return to the old format if there is only one trust relationship.
        var value = peers.count == 1 ? Data() : Data([2, UInt8(peers.count)])
        for peer in peers { value.append(peer.record) }
        try writeValue(value, existing: existing)
    }

    #if LAB_TESTING
    // Test executables must never read or change the person's login keychain.
    var testValue: Data?
    private func readValue() throws -> Data? { testValue }
    private func writeValue(_ value: Data, existing: Bool) throws { testValue = value }
    func forget() throws { testValue = nil }
    #else
    private let item: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecUseDataProtectionKeychain as String: false,
        kSecAttrSynchronizable as String: false,
        kSecAttrService as String: "local.twindesk.windowlab.usb.desktop",
        kSecAttrAccount as String: "remembered-peer"
    ]

    private func readValue() throws -> Data? {
        var query = item
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        try check(status)
        guard let data = result as? Data else { throw PeerStoreError.invalidRecord }
        return data
    }

    private func writeValue(_ value: Data, existing: Bool) throws {
        // Update in place: a failed edit must leave the previous list intact.
        if existing {
            let changes = [kSecValueData as String: value]
            try check(SecItemUpdate(item as CFDictionary, changes as CFDictionary))
        } else {
            var attributes = item
            attributes[kSecAttrLabel as String] = "TwinDesk Lab · USB 自动连接"
            attributes[kSecValueData as String] = value
            try check(SecItemAdd(attributes as CFDictionary, nil))
        }
    }

    func forget() throws {
        let status = SecItemDelete(item as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }

    private func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }
    #endif
}
