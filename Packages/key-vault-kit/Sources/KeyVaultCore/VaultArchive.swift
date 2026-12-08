import CommonCrypto
import CryptoKit
import Foundation

/// A password-protected export, for moving keys to another Mac or another app.
/// The password goes through PBKDF2-SHA256; the entries are sealed with AES-GCM.
public enum VaultArchive {
    public static let fileExtension = "keyvault"
    static let kind = "key-vault-kit.archive"
    static let defaultIterations = 600_000

    public enum Failure: LocalizedError, Equatable {
        case notAnArchive
        case unsupportedVersion
        case wrongPassword
        case emptyPassword

        public var errorDescription: String? {
            switch self {
            case .notAnArchive: "这不是密钥导出文件"
            case .unsupportedVersion: "导出文件的版本太新，请先升级应用"
            case .wrongPassword: "密码不对，或者文件已损坏"
            case .emptyPassword: "请设置导出密码"
            }
        }
    }

    struct Envelope: Codable {
        var kind = VaultArchive.kind
        var version = 1
        var iterations: Int
        var salt: Data
        /// AES-GCM combined form: nonce, ciphertext and tag.
        var sealed: Data
    }

    public static func seal(_ entries: [SecretEntry], password: String) throws -> Data {
        try seal(entries, password: password, iterations: defaultIterations)
    }

    static func seal(_ entries: [SecretEntry], password: String, iterations: Int) throws -> Data {
        guard !password.isEmpty else { throw Failure.emptyPassword }
        var salt = Data(count: 16)
        _ = salt.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
        let key = try deriveKey(password, salt: salt, iterations: iterations)
        let plain = try SecretVault(entries: entries).encoded()
        guard let sealed = try AES.GCM.seal(plain, using: key).combined else { throw Failure.notAnArchive }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(Envelope(iterations: iterations, salt: salt, sealed: sealed))
    }

    public static func open(_ data: Data, password: String) throws -> [SecretEntry] {
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data), envelope.kind == kind else {
            throw Failure.notAnArchive
        }
        guard envelope.version == 1 else { throw Failure.unsupportedVersion }
        let key = try deriveKey(password, salt: envelope.salt, iterations: envelope.iterations)
        guard let box = try? AES.GCM.SealedBox(combined: envelope.sealed),
              let plain = try? AES.GCM.open(box, using: key) else { throw Failure.wrongPassword }
        return try SecretVault.decode(plain).entries
    }

    /// Whether the data is one of our exports, so an import can ask for the password.
    public static func isArchive(_ data: Data) -> Bool {
        (try? JSONDecoder().decode(Envelope.self, from: data))?.kind == kind
    }

    private static func deriveKey(_ password: String, salt: Data, iterations: Int) throws -> SymmetricKey {
        guard (1...10_000_000).contains(iterations) else { throw Failure.notAnArchive }
        var derived = Data(count: 32)
        let passwordBytes = Array(password.utf8)
        let status = derived.withUnsafeMutableBytes { out in
            salt.withUnsafeBytes { saltBytes in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                                     passwordBytes.map { CChar(bitPattern: $0) }, passwordBytes.count,
                                     saltBytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                     CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(iterations),
                                     out.bindMemory(to: UInt8.self).baseAddress, 32)
            }
        }
        guard status == kCCSuccess else { throw Failure.notAnArchive }
        return SymmetricKey(data: derived)
    }
}

/// Plain `.env` text for the chosen entries.
public enum DotenvExport {
    public static func text(for entries: [SecretEntry]) -> String {
        entries.map { "# \($0.name.replacingOccurrences(of: "\n", with: " "))\n\($0.envName)=\(quoted($0.value))" }
            .joined(separator: "\n") + "\n"
    }

    /// One line for a shell: `export NAME='value'`.
    public static func exportLine(for entry: SecretEntry) -> String {
        "export \(entry.envName)=\(quoted(entry.value))"
    }

    /// Single quotes keep `$`, backticks and spaces literal in shells and dotenv loaders.
    static func quoted(_ value: String) -> String {
        if value.range(of: #"^[A-Za-z0-9_\-./+=:@]*$"#, options: .regularExpression) != nil { return value }
        return "'" + value.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }
}
