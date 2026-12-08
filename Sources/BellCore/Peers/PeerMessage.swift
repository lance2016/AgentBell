import Foundation

/// What one AgentBell sends another over the local network: a review report, a test
/// that takes the same path without a real review, a nudge to review an MR, or a few
/// lines of text. One message per connection, answered by a `PeerReply` once the
/// receiver has kept it.
///
/// A new kind or field does not bump `protocolVersion`: a receiver that does not know a
/// kind refuses it with `PeerRefusal.unsupportedKind`, and unknown fields are ignored.
public struct PeerMessage: Sendable, Equatable, Codable, Identifiable {
    public enum Kind: String, Sendable, Codable {
        case review
        case test
        /// 戳一戳: please review `mergeRequest`. Carries no report.
        case nudge
        /// A few lines in `text`. Carries no report.
        case message
    }

    /// Bumped when an older AgentBell could no longer read what a newer one sends.
    public static let protocolVersion = 1
    static let maxSender = 100
    static let maxRepository = 200
    static let maxTitle = 500
    public static let maxText = 2000

    public let version: Int
    /// A UUID: it names the receiver's inbox file.
    public let id: String
    public let kind: Kind
    /// The sender's display name and avatar emoji, as set in their Settings.
    public let sender: String
    public let avatar: String?
    /// The sender's device, a UUID: the `id` its Bonjour record advertises. Nil from
    /// copies before 2.27.2, which match the sender by name instead.
    public let senderID: String?
    public let sentAt: Date
    /// The repository's folder name on the sender's machine, such as robot-web. Its path
    /// there means nothing on the receiver's machine.
    public let repository: String?
    public let report: String
    /// A nudge's MR: its link, title and the commit it is at.
    public let mergeRequest: String?
    public let title: String?
    public let head: String?
    /// A plain message's words.
    public let text: String?

    public init(kind: Kind, sender: String, repository: String?, report: String, senderID: String? = nil,
                id: String = UUID().uuidString, sentAt: Date = Date(), avatar: String? = nil,
                mergeRequest: String? = nil, title: String? = nil, head: String? = nil, text: String? = nil) {
        version = Self.protocolVersion
        self.id = id
        self.kind = kind
        self.sender = sender
        self.avatar = avatar
        self.senderID = senderID
        self.sentAt = sentAt
        self.repository = repository
        self.report = report
        self.mergeRequest = mergeRequest
        self.title = title
        self.head = head
        self.text = text
    }

    public static func message(sender: String, avatar: String? = nil, senderID: String? = nil, text: String,
                               at date: Date = Date()) -> PeerMessage {
        PeerMessage(kind: .message, sender: sender, repository: nil, report: "", senderID: senderID, sentAt: date,
                    avatar: avatar, text: text)
    }

    public static func nudge(sender: String, avatar: String? = nil, senderID: String? = nil, mergeRequest: String,
                             title: String, head: String, at date: Date = Date()) -> PeerMessage {
        PeerMessage(kind: .nudge, sender: sender, repository: nil, report: "", senderID: senderID, sentAt: date, avatar: avatar,
                    mergeRequest: mergeRequest, title: title, head: head)
    }

    /// A message that runs the whole path, from sending to the receiver's inbox and
    /// notification, without a review. Its header names a branch no task is on.
    public static func test(sender: String, avatar: String? = nil, senderID: String? = nil, at date: Date = Date()) -> PeerMessage {
        let time = date.formatted(date: .omitted, time: .standard)
        let report = """
        ## Review
        - 审查范围 test/agentbell-peer → main
        - 源提交 0000000

        这是 \(sender) 在 \(time) 发出的测试消息。

        看到它，说明同事互传可以送达。可以直接删除；挂到任务也行，只是任务里会多一份测试报告。
        """
        return PeerMessage(kind: .test, sender: sender, repository: nil, report: report, senderID: senderID, sentAt: date,
                           avatar: avatar)
    }

    /// The sender's avatar, then their name.
    public var from: String { [avatar, sender].compactMap { $0 }.joined(separator: " ") }

    /// The colleague on the network who sent it: by device when the message names one,
    /// else, from an older copy, by name and avatar.
    public func sender(among peers: [PeerEndpoint]) -> PeerEndpoint? {
        if let senderID { return peers.first { $0.deviceID == senderID } }
        let named = peers.filter { $0.name == sender }
        return named.first { $0.avatar == avatar } ?? named.first
    }

    public func encoded() throws -> Data { try PeerCoding.encoder.encode(self) }

    /// Only a message this version can read, from a sender with a name, whose id (and
    /// senderID, when present) is a UUID, and with what its kind needs: a report, a GitLab MR link, or text.
    public static func decode(_ data: Data) throws -> PeerMessage {
        struct Envelope: Decodable {
            let version: Int
            let kind: String
        }
        guard let envelope = try? PeerCoding.decoder.decode(Envelope.self, from: data) else {
            throw PeerError.invalid
        }
        guard envelope.version == protocolVersion else { throw PeerError.versionMismatch }
        guard Kind(rawValue: envelope.kind) != nil else { throw PeerError.unsupportedKind }
        guard let message = try? PeerCoding.decoder.decode(PeerMessage.self, from: data),
              UUID(uuidString: message.id) != nil,
              message.senderID.map({ UUID(uuidString: $0) != nil }) ?? true,
              !message.sender.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              message.sender.count <= maxSender,
              (message.repository?.count ?? 0) <= maxRepository,
              (message.title?.count ?? 0) <= maxTitle,
              message.avatar.map({ PeerProfile.avatar($0) != nil }) ?? true,
              message.carriesWhatItsKindNeeds
        else { throw PeerError.invalid }
        return message
    }

    private var carriesWhatItsKindNeeds: Bool {
        switch kind {
        case .review, .test:
            return !report.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .nudge:
            guard let mergeRequest, case .mergeRequest(_?, _) = try? ReviewRequest.parse(mergeRequest) else { return false }
            return true
        case .message:
            guard let text else { return false }
            return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text.count <= Self.maxText
        }
    }
}

/// Why a receiver turned a message down, for the sender to act on. It goes beside the
/// reason in words, which is what copies before 2.26 send alone.
public enum PeerRefusal: String, Sendable {
    case invalid
    case unsupportedKind = "unsupported_kind"
    case versionMismatch = "version_mismatch"
    case tooLarge = "too_large"
    case nudgesOff = "nudges_off"
    case muted
    case alreadyReviewed = "already_reviewed"
    case notSaved = "not_saved"
    case unavailable
}

/// The receiver's answer: saved, or why not, in words and as a code.
public struct PeerReply: Sendable, Equatable, Codable {
    /// The reason, for people. Nil when the message was kept.
    public let error: String?
    /// A `PeerRefusal`; kept as text so a code from a newer copy still reads.
    public let code: String?

    public static let ok = PeerReply(error: nil, code: nil)

    public init(error: String?, code: String?) {
        self.error = error
        self.code = code
    }

    public init(_ failure: PeerError) {
        if case .refused(let reason, _) = failure {
            error = reason
        } else {
            error = failure.localizedDescription
        }
        code = failure.refusal?.rawValue
    }

    public var refusal: PeerRefusal? { code.flatMap(PeerRefusal.init) }

    public func encoded() throws -> Data { try PeerCoding.encoder.encode(self) }

    public static func decode(_ data: Data) throws -> PeerReply {
        guard let reply = try? PeerCoding.decoder.decode(PeerReply.self, from: data) else { throw PeerError.invalid }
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

    public var errorDescription: String? {
        switch self {
        case .invalid: "消息格式不对"
        case .versionMismatch: "双方的版本不同，请都更新到最新版"
        case .unsupportedKind: "这个版本还收不了这种消息，请更新到最新版"
        case .tooLarge: "内容太大，超过 1 MB"
        case .timeout: "对方没有响应"
        case .unreachable(let reason): "连不上对方：\(reason)"
        case .connection(let reason): "连接中断：\(reason)"
        case .refused(let reason, _): "对方没有收下：\(reason)"
        }
    }

    /// The code a receiver replies with for it.
    var refusal: PeerRefusal? {
        switch self {
        case .invalid: .invalid
        case .versionMismatch: .versionMismatch
        case .unsupportedKind: .unsupportedKind
        case .tooLarge: .tooLarge
        case .refused(_, let code): code
        case .timeout, .unreachable, .connection: nil
        }
    }

    /// The receiver is too old for this kind of message: a newer copy says so, an older
    /// one only that it could not read it.
    public var isFromOlderReceiver: Bool {
        guard case .refused(let reason, let code) = self else { return false }
        return code == .unsupportedKind || (code == nil && reason == PeerError.invalid.localizedDescription)
    }
}

/// A frame is a 4-byte big-endian length, then that many bytes of JSON.
public enum PeerFrame {
    public static let headerSize = 4
    public static let maxBody = 1 << 20

    public static func encode(_ body: Data) throws -> Data {
        guard !body.isEmpty, body.count <= maxBody else { throw PeerError.tooLarge }
        var length = UInt32(body.count).bigEndian
        return Data(bytes: &length, count: headerSize) + body
    }

    /// The length the header announces, or nil when it is empty or over the limit.
    public static func bodyLength(_ header: Data) -> Int? {
        guard header.count == headerSize else { return nil }
        let length = header.reduce(0) { $0 << 8 | Int($1) }
        return length > 0 && length <= maxBody ? length : nil
    }
}

enum PeerCoding {
    static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
