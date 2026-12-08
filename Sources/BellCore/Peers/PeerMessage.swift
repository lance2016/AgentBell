import Foundation
import PeerTransport
import PeerWire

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
    public static let protocolVersion = PeerHeader.protocolVersion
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
    /// copies before 2.28.0, which match the sender by name instead.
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

    /// The kind's own fields, flat beside the header on the wire.
    private struct Fields: Codable {
        let repository: String?
        let report: String
        let mergeRequest: String?
        let title: String?
        let head: String?
        let text: String?
    }

    public var header: PeerHeader {
        PeerHeader(kind: PeerKindName(rawValue: kind.rawValue), sender: sender, avatar: avatar, senderID: senderID,
                   id: id, sentAt: sentAt)
    }

    public func envelope() throws -> PeerEnvelope {
        try PeerEnvelope.make(fields: Fields(repository: repository, report: report, mergeRequest: mergeRequest,
                                             title: title, head: head, text: text), header: header)
    }

    public func encoded() throws -> Data { try envelope().data }

    /// Only a message this version can read, from a sender with a name, whose id (and
    /// senderID, when present) is a UUID, and with what its kind needs: a report, a GitLab MR link, or text.
    public static func decode(_ data: Data) throws -> PeerMessage {
        try PeerMessage(PeerEnvelope.read(data) { Kind(rawValue: $0.rawValue) != nil })
    }

    public init(_ envelope: PeerEnvelope) throws {
        let header = envelope.header
        guard let kind = Kind(rawValue: header.kind.rawValue) else { throw PeerError.unsupportedKind }
        let fields = try envelope.fields(Fields.self)
        self.init(kind: kind, sender: header.sender, repository: fields.repository, report: fields.report,
                  senderID: header.senderID, id: header.id, sentAt: header.sentAt, avatar: header.avatar,
                  mergeRequest: fields.mergeRequest, title: fields.title, head: fields.head, text: fields.text)
        guard (repository?.count ?? 0) <= Self.maxRepository,
              (title?.count ?? 0) <= Self.maxTitle,
              carriesWhatItsKindNeeds
        else { throw PeerError.invalid }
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

/// The reasons only AgentBell's own kinds turn a message down.
extension PeerRefusal {
    public static let nudgesOff = PeerRefusal("nudges_off")
    public static let muted = PeerRefusal("muted")
    public static let alreadyReviewed = PeerRefusal("already_reviewed")
}

/// JSON as the wire writes it, for the files beside the inbox.
typealias PeerCoding = PeerJSON
