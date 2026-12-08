import Foundation

/// Every saved key, as stored in the single Keychain item.
public struct SecretVault: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    public var version = SecretVault.currentVersion
    public var entries: [SecretEntry]

    public init(entries: [SecretEntry] = []) {
        self.entries = entries
    }

    public enum Failure: LocalizedError, Equatable {
        case invalidEntry
        case duplicateValue(existing: String)
        case unsupportedVersion

        public var errorDescription: String? {
            switch self {
            case .invalidEntry: "名称和值不能为空，环境变量名只能用字母、数字和下划线，且不能以数字开头"
            case .duplicateValue(let existing): "这个值已经保存过，名称是「\(existing)」"
            case .unsupportedVersion: "密钥库的版本太新，请先升级应用"
            }
        }
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    public static func decode(_ data: Data) throws -> SecretVault {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let vault = try decoder.decode(SecretVault.self, from: data)
        guard vault.version <= currentVersion else { throw Failure.unsupportedVersion }
        return vault
    }

    public func entry(withFingerprint fingerprint: String) -> SecretEntry? {
        entries.first { $0.fingerprint == fingerprint }
    }

    /// A new vault with `entry` added, or replacing the one with its id.
    public func saving(_ entry: SecretEntry, now: Date = Date()) throws -> SecretVault {
        guard var entry = entry.validated else { throw Failure.invalidEntry }
        if let other = entries.first(where: { $0.value == entry.value && $0.id != entry.id }) {
            throw Failure.duplicateValue(existing: other.name)
        }
        var copy = self
        if let index = copy.entries.firstIndex(where: { $0.id == entry.id }) {
            entry.createdAt = copy.entries[index].createdAt
            entry.updatedAt = now
            copy.entries[index] = entry
        } else {
            copy.entries.append(entry)
        }
        return copy
    }

    /// A new vault with the entries whose values are not saved yet; the rest are skipped.
    public func adding(_ new: [SecretEntry]) -> (vault: SecretVault, added: Int, skipped: Int) {
        var copy = self
        var added = 0
        for entry in new {
            guard let next = try? copy.saving(entry) else { continue }
            copy = next
            added += 1
        }
        return (copy, added, new.count - added)
    }

    public func removing(_ ids: Set<UUID>) -> SecretVault {
        var copy = self
        copy.entries.removeAll { ids.contains($0.id) }
        return copy
    }
}
