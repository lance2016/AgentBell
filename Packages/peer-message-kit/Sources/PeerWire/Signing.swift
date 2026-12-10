import CryptoKit
import Foundation

/// A device's signing key. Every message is signed with it, and its public half travels
/// in the header (`key`), so a receiver can tell a colleague's device from someone using
/// that device's id.
///
/// Unchecked: older SDKs (Xcode 16.1) do not mark CryptoKit's private key Sendable. The
/// key is an immutable value, set once in `init`.
public struct PeerSigner: @unchecked Sendable {
    private let key: Curve25519.Signing.PrivateKey

    public init() {
        key = Curve25519.Signing.PrivateKey()
    }

    public init(rawRepresentation: Data) throws {
        do {
            key = try Curve25519.Signing.PrivateKey(rawRepresentation: rawRepresentation)
        } catch {
            throw PeerError.invalid
        }
    }

    public var rawRepresentation: Data { key.rawRepresentation }

    /// Base64 of the public key, as `PeerHeader.key` carries it.
    public var publicKey: String { key.publicKey.rawRepresentation.base64EncodedString() }

    public func signature(for data: Data) throws -> String {
        try key.signature(for: data).base64EncodedString()
    }

    /// Whether `signature` signs `data` under `publicKey`, both base64.
    public static func isValid(_ signature: String, of data: Data, by publicKey: String) -> Bool {
        guard let raw = Data(base64Encoded: publicKey), let signature = Data(base64Encoded: signature),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw) else { return false }
        return key.isValidSignature(signature, for: data)
    }

    /// Base64 of 32 bytes.
    public static func isPublicKey(_ text: String) -> Bool {
        text.count <= 64 && Data(base64Encoded: text)?.count == 32
    }
}
