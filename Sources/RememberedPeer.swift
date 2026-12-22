import Foundation
import Security

struct RememberedPeer: Equatable {
    let role: Role
    let secret: Data

    init?(role: Role, secret: Data) {
        guard secret.count == 32 else { return nil }
        self.role = role
        self.secret = secret
    }

    // The version and local role live inside the same protected value as
    // the credential, so replacing a peer cannot mix two pairings.
    fileprivate var record: Data {
        Data([1, role == .sender ? 0 : 1]) + secret
    }

    fileprivate init?(record: Data) {
        guard record.count == 34, record.first == 1,
              let tag = record.dropFirst().first, tag <= 1 else { return nil }
        self.init(role: tag == 0 ? .sender : .receiver, secret: Data(record.suffix(32)))
    }
}

/// A single local desktop pairing, independent of which Mac is the sender.
/// The self-signed app uses the default file-based keychain and its normal
/// application access checks. Do not query this on every USB discovery tick.
class PeerStore {
    private let item: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecUseDataProtectionKeychain as String: false,
        kSecAttrSynchronizable as String: false,
        kSecAttrService as String: "local.twindesk.windowlab.usb.desktop",
        kSecAttrAccount as String: "remembered-peer"
    ]

    func load() throws -> RememberedPeer? {
        var query = item
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        try check(status)
        guard let data = result as? Data, let peer = RememberedPeer(record: data) else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(errSecDecode))
        }
        return peer
    }

    func save(_ peer: RememberedPeer) throws {
        var attributes = item
        attributes[kSecAttrLabel as String] = "TwinDesk Lab · USB 自动连接"
        attributes[kSecValueData as String] = peer.record
        let status = SecItemAdd(attributes as CFDictionary, nil)
        guard status == errSecDuplicateItem else { return try check(status) }
        // Update in place so a failed replacement preserves the old item.
        let changes = [kSecValueData as String: peer.record]
        try check(SecItemUpdate(item as CFDictionary, changes as CFDictionary))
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
}
