import CryptoKit
import Foundation

/// One saved key. `value` is the secret; everything else describes it.
public struct SecretEntry: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: UUID
    /// What the user calls it, e.g. "Anthropic personal".
    public var name: String
    /// The environment variable it is exported as, e.g. ANTHROPIC_API_KEY.
    public var envName: String
    public var value: String
    /// A `SecretProvider.id`, detected or picked.
    public var provider: String?
    /// For proxies and self-hosted gateways.
    public var baseURL: String?
    public var tags: [String]
    public var note: String
    public var createdAt: Date
    public var updatedAt: Date

    public init(id: UUID = UUID(), name: String, envName: String, value: String, provider: String? = nil,
                baseURL: String? = nil, tags: [String] = [], note: String = "",
                createdAt: Date = Date(), updatedAt: Date? = nil) {
        self.id = id
        self.name = name
        self.envName = envName
        self.value = value
        self.provider = provider
        self.baseURL = baseURL
        self.tags = tags
        self.note = note
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
    }

    /// Shows the shape of the key without giving it away: `sk-ant-…a1B2`.
    public var masked: String { SecretDetector.mask(value) }

    /// Identifies a value without keeping it, for duplicate checks.
    public var fingerprint: String { Self.fingerprint(of: value) }

    public static func fingerprint(of value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Trimmed, with an environment name filled in; nil when name or value is missing
    /// or the environment name is not a shell identifier.
    public var validated: SecretEntry? {
        var entry = self
        entry.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        entry.value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        entry.envName = envName.trimmingCharacters(in: .whitespacesAndNewlines)
        entry.tags = tags.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let base = baseURL?.trimmingCharacters(in: .whitespacesAndNewlines)
        entry.baseURL = base?.isEmpty == false ? base : nil
        if entry.provider == nil { entry.provider = SecretProvider.detect(value: entry.value)?.id }
        if entry.envName.isEmpty {
            entry.envName = SecretProvider.find(entry.provider)?.envName ?? "API_KEY"
        }
        guard !entry.name.isEmpty, !entry.value.isEmpty, SecretDetector.isEnvName(entry.envName) else { return nil }
        return entry
    }
}
