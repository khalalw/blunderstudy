import Foundation
import Security

protocol LichessCredentialStore: Sendable {
    func load(_ id: UUID) async throws -> LichessGrant?
    func save(_ grant: LichessGrant, id: UUID) async throws
    func remove(_ id: UUID) async throws
}

/// Use the default macOS login Keychain and its creator-only access list.
/// Each sign-in gets a fresh account ID so stale cleanup cannot delete a later grant.
actor LichessKeychain: LichessCredentialStore {
    private struct Failure: Error { let status: OSStatus }
    nonisolated let service: String
    nonisolated let label: String

    init(service: String = Bundle.main.object(forInfoDictionaryKey: "PreviousLoginService") as? String
         ?? (LichessAuthorization.scheme + ".lichess"), label: String = "Blunderstudy · Lichess Play") {
        self.service = service
        self.label = label
    }

    // A private build's PreviousLoginService belongs exclusively to Play.
    static func explorer() -> LichessKeychain {
        LichessKeychain(service: LichessAuthorization.Client.explorer.rawValue + ".lichess",
                        label: "Blunderstudy · Lichess Explorer")
    }

    private func query(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: id.uuidString]
    }

    func load(_ id: UUID) throws -> LichessGrant? {
        var request = query(id)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw Failure(status: status) }
        guard let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(LichessGrant.self, from: data)
    }

    func save(_ grant: LichessGrant, id: UUID) throws {
        var item = query(id)
        item[kSecAttrLabel as String] = label
        item[kSecValueData as String] = try JSONEncoder().encode(grant)
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw Failure(status: status) }
    }

    func remove(_ id: UUID) throws {
        let status = SecItemDelete(query(id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
    }
}
