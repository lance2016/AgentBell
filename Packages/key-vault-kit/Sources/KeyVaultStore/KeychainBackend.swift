import Foundation
import Security

/// Where the vault's bytes live. The Keychain in the apps, memory in tests.
public protocol VaultBackend: Sendable {
    /// nil when nothing is saved yet.
    func load() throws -> Data?
    func save(_ data: Data) throws
}

/// The whole vault as one generic-password item in the login Keychain. Only apps signed
/// like the one that created it can read it without the system asking the user.
public struct KeychainBackend: VaultBackend {
    public let service: String
    /// Shown in Keychain Access.
    public let label: String
    static let account = "vault"

    public init(service: String, label: String) {
        self.service = service
        self.label = label
    }

    public struct Failure: LocalizedError {
        public let status: OSStatus
        public var errorDescription: String? {
            "钥匙串返回错误：\(SecCopyErrorMessageString(status, nil) as String? ?? "\(status)")"
        }
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: Self.account,
         kSecAttrSynchronizable as String: false]
    }

    public func load() throws -> Data? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw Failure(status: status) }
        return data
    }

    /// Removes the item; nothing to remove is fine.
    public func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
    }

    public func save(_ data: Data) throws {
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrLabel as String] = label
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure(status: status) }
    }
}
