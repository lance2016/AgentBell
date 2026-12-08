import Foundation

/// Why a receiver turned a message down, for the sender's code to act on. Open: an app
/// adds codes of its own beside these, and a code from a newer copy still reads.
public struct PeerRefusal: RawRepresentable, Hashable, Sendable, CustomStringConvertible {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    public var description: String { rawValue }

    /// Not a message, or without what its kind needs.
    public static let invalid = PeerRefusal("invalid")
    /// A kind this copy does not know, from a newer one.
    public static let unsupportedKind = PeerRefusal("unsupported_kind")
    public static let versionMismatch = PeerRefusal("version_mismatch")
    /// Over the frame limit, or an attachment over the receiver's limit.
    public static let tooLarge = PeerRefusal("too_large")
    /// The receiver could not write it to disk.
    public static let notSaved = PeerRefusal("not_saved")
    /// The receiver is quitting, or cannot take it right now.
    public static let unavailable = PeerRefusal("unavailable")
    /// The receiver does not take messages from this sender.
    public static let blocked = PeerRefusal("blocked")
    /// The sender sent more today than the receiver takes.
    public static let limited = PeerRefusal("limited")
    /// Unsigned, signed wrongly, or signed with another key than the device's before.
    public static let unverified = PeerRefusal("unverified")
}

/// What a copy reading `hello` says it takes, so a sender checks before it sends.
public struct PeerCapabilities: Sendable, Equatable, Codable {
    /// The protocol level, as its Bonjour record advertises it.
    public let level: Int
    /// The kinds it takes.
    public let kinds: [PeerKindName]
    /// The largest attachment it takes, in bytes; 0 when it takes none.
    public let maxAttachment: Int

    public init(level: Int, kinds: [PeerKindName], maxAttachment: Int) {
        self.level = level
        self.kinds = kinds
        self.maxAttachment = maxAttachment
    }

    /// What a copy from before `hello` takes: the four kinds of protocol level 1.
    public static let legacy = PeerCapabilities(level: 1, kinds: ["review", "test", "nudge", "message"], maxAttachment: 0)
}

/// The receiver's answer. Kept: no error. Not kept: why, in words and as a code. Before
/// it keeps a message with attachments it may first ask for the ones it lacks (`need`);
/// to `hello` it answers with what it takes.
public struct PeerReply: Sendable, Equatable, Codable {
    /// The reason, for people. Nil when the message was kept.
    public let error: String?
    /// A `PeerRefusal`; text, so a code from a newer copy still reads.
    public let code: String?
    /// The SHA-256 of each attachment to send now, in this order.
    public let need: [String]?
    public let capabilities: PeerCapabilities?

    public static let ok = PeerReply(error: nil, code: nil)

    public init(error: String?, code: String?, need: [String]? = nil, capabilities: PeerCapabilities? = nil) {
        self.error = error
        self.code = code
        self.need = need
        self.capabilities = capabilities
    }

    public init(_ failure: PeerError) {
        if case .refused(let reason, _) = failure {
            error = reason
        } else {
            error = failure.localizedDescription
        }
        code = failure.refusal?.rawValue
        need = nil
        capabilities = nil
    }

    public var refusal: PeerRefusal? { code.map(PeerRefusal.init(rawValue:)) }

    public func encoded() throws -> Data { try PeerJSON.encoder.encode(self) }

    public static func decode(_ data: Data) throws -> PeerReply {
        guard let reply = try? PeerJSON.decoder.decode(PeerReply.self, from: data) else { throw PeerError.invalid }
        return reply
    }
}

public enum PeerError: LocalizedError, Equatable {
    case invalid
    case versionMismatch
    /// A kind of message this copy does not know, from a newer one.
    case unsupportedKind
    case tooLarge
    case timeout
    case unreachable(String)
    case connection(String)
    /// The receiver read the message and turned it down, with its reason.
    case refused(String, code: PeerRefusal? = nil)
    /// The receiver advertises a protocol level, or kinds, that do not cover this message:
    /// found before sending, so nothing went out.
    case outdatedReceiver

    public var errorDescription: String? {
        switch self {
        case .invalid: "消息格式不对"
        case .versionMismatch: "双方的版本不同，请都更新到最新版"
        case .unsupportedKind: "这个版本还收不了这种消息，请更新到最新版"
        case .tooLarge: "内容太大"
        case .timeout: "对方没有响应"
        case .unreachable(let reason): "连不上对方：\(reason)"
        case .connection(let reason): "连接中断：\(reason)"
        case .refused(let reason, _): "对方没有收下：\(reason)"
        case .outdatedReceiver: "对方的版本太旧，还收不了这种消息，请对方更新到最新版"
        }
    }

    /// The code a receiver replies with for it.
    public var refusal: PeerRefusal? {
        switch self {
        case .invalid: .invalid
        case .versionMismatch: .versionMismatch
        case .unsupportedKind: .unsupportedKind
        case .tooLarge: .tooLarge
        case .refused(_, let code): code
        case .timeout, .unreachable, .connection, .outdatedReceiver: nil
        }
    }

    /// The receiver is too old for this kind of message: a newer copy says so, an older
    /// one only that it could not read it.
    public var isFromOlderReceiver: Bool {
        if case .outdatedReceiver = self { return true }
        guard case .refused(let reason, let code) = self else { return false }
        return code == .unsupportedKind || (code == nil && reason == PeerError.invalid.localizedDescription)
    }

    /// Something on the way went wrong, not the receiver: worth another try.
    public var isTransient: Bool {
        switch self {
        case .timeout, .unreachable, .connection: true
        case .refused(_, let code): code == .unavailable
        default: false
        }
    }
}
