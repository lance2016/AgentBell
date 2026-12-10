import BellSupport
import Foundation

/// A pasted JWT, decoded on this Mac: its header and payload as indented JSON, and the
/// time claims as dates. The signature is not checked, as that needs the issuer's key.
public enum JWTDecoder {
    public struct Decoded: Sendable, Equatable {
        public let header: String
        public let payload: String
        public let algorithm: String?
        public let issuedAt: Date?
        public let notBefore: Date?
        public let expires: Date?
        public let hasSignature: Bool
    }

    public enum Failure: Error, Sendable, Equatable {
        case notAToken
        /// Five parts: an encrypted JWE, whose payload needs the key.
        case encrypted
        case badPart(String)

        public var message: String {
            switch self {
            case .notAToken: "不是 JWT：应该是用点隔开的三段"
            case .encrypted: "这是加密的 JWE，没有密钥解不开"
            case .badPart(let part): "\(part)不是有效的 Base64URL 编码的 JSON"
            }
        }
    }

    public enum Validity: Sendable, Equatable {
        case valid, expired, notYetValid
    }

    /// Takes the token alone or after `Bearer `, as copied from a request header.
    public static func decode(_ input: String) -> Result<Decoded, Failure> {
        var token = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if token.lowercased().hasPrefix("bearer ") { token = String(token.dropFirst(7)).trimmingCharacters(in: .whitespaces) }
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        if parts.count == 5 { return .failure(.encrypted) }
        guard parts.count == 3, !parts[0].isEmpty, !parts[1].isEmpty else { return .failure(.notAToken) }
        guard let header = json(parts[0]) else { return .failure(.badPart("头部")) }
        guard let payload = json(parts[1]) else { return .failure(.badPart("载荷")) }
        return .success(Decoded(
            header: header.printed(),
            payload: payload.printed(),
            algorithm: header["alg"]?.stringValue,
            issuedAt: date(payload["iat"]),
            notBefore: date(payload["nbf"]),
            expires: date(payload["exp"]),
            hasSignature: !parts[2].isEmpty
        ))
    }

    public static func validity(of token: Decoded, at now: Date) -> Validity {
        if let expires = token.expires, expires <= now { return .expired }
        if let notBefore = token.notBefore, notBefore > now { return .notYetValid }
        return .valid
    }

    static func json(_ part: Substring) -> OrderedJSON? {
        guard let data = base64URL(part), let text = String(data: data, encoding: .utf8),
              let value = try? OrderedJSON.parse(text), value.objectValue != nil else { return nil }
        return value
    }

    static func base64URL(_ part: Substring) -> Data? {
        var text = part.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        text += String(repeating: "=", count: (4 - text.count % 4) % 4)
        return Data(base64Encoded: text)
    }

    /// A NumericDate claim: seconds since 1970, possibly with a fraction.
    private static func date(_ value: OrderedJSON?) -> Date? {
        guard case .number(let text) = value, let seconds = Double(text), Timestamp.isWithinRange(seconds) else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }
}
