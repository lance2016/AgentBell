import Foundation

/// The prefixed short IDs robot hands out, like `scope-6NXVe8QwQs6knf0G5PO1oS`: a UUID as a
/// 128-bit number written in base 62, most significant digit first, left-padded with `0` to
/// 22 characters (robot's `uuid_base62`, built on shortuuid).
public enum Base62ID {
    /// shortuuid sorts its alphabet, so robot's `digits + lowercase + uppercase` ends up in
    /// ASCII order: digits, then uppercase, then lowercase.
    static let alphabet = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")
    static let length = 22
    static let separator: Character = "-"

    /// robot's `IdentifierPrefix` values, for picking one; any other prefix works too.
    public static let knownPrefixes = [
        "scope", "scopemember", "session", "message", "user", "tenant", "agent", "task", "step",
        "action", "event", "trace", "chatcmpl", "toolcall", "toolresponse", "tool", "ak",
        "memory", "person", "identity", "identity_event", "evidence", "evidence_merge_log",
        "story", "joke", "brain_data_item", "device_map_partition", "strategy", "script",
        "advstory", "reward", "skill", "workflow", "workflowrev", "creation",
    ]

    public struct Decoded: Equatable, Sendable {
        public let prefix: String?
        public let uuid: UUID

        public init(prefix: String?, uuid: UUID) {
            self.prefix = prefix
            self.uuid = uuid
        }
    }

    public enum Conversion: Equatable, Sendable {
        case encoded(String)
        case decoded(Decoded)
    }

    /// `prefix-code`, or the bare code when the prefix is empty.
    public static func encode(_ uuid: UUID, prefix: String) -> String {
        var number = withUnsafeBytes(of: uuid.uuid) { Array($0) }
        var digits: [Character] = []
        for _ in 0..<length {
            var remainder = 0
            for index in number.indices {
                let value = remainder << 8 | Int(number[index])
                number[index] = UInt8(value / alphabet.count)
                remainder = value % alphabet.count
            }
            digits.append(alphabet[remainder])
        }
        let code = String(digits.reversed())
        return prefix.isEmpty ? code : "\(prefix)\(separator)\(code)"
    }

    /// Takes `prefix-code` or a bare code; nil when the code is not base 62 or overflows a UUID.
    public static func decode(_ id: String) -> Decoded? {
        let parts = id.split(separator: separator, omittingEmptySubsequences: false)
        let code = parts.last ?? ""
        let prefix = parts.count > 1 ? parts.dropLast().joined(separator: String(separator)) : nil
        guard (1...length).contains(code.count) else { return nil }
        var number = [UInt8](repeating: 0, count: 16)
        for character in code {
            guard let digit = alphabet.firstIndex(of: character) else { return nil }
            var carry = digit
            for index in number.indices.reversed() {
                let value = Int(number[index]) * alphabet.count + carry
                number[index] = UInt8(value & 0xFF)
                carry = value >> 8
            }
            guard carry == 0 else { return nil }
        }
        let uuid = number.withUnsafeBytes { UUID(uuid: $0.load(as: uuid_t.self)) }
        return Decoded(prefix: prefix, uuid: uuid)
    }

    /// A UUID is encoded with `prefix`; anything else is read as an ID to decode.
    public static func convert(_ input: String, prefix: String) -> Conversion? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let uuid = UUID(uuidString: text) {
            return .encoded(encode(uuid, prefix: prefix.trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        return decode(text).map(Conversion.decoded)
    }
}
