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
    public static let maxText = TextPayload.maxText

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

    public var header: PeerHeader {
        PeerHeader(kind: PeerKindName(rawValue: kind.rawValue), sender: sender, avatar: avatar, senderID: senderID,
                   id: id, sentAt: sentAt)
    }

    /// Every message carries an empty `report`: copies before 2.29 cannot read one without it.
    public static let compatibility = ["report": ""]

    public func envelope() throws -> PeerEnvelope {
        let header = header
        switch kind {
        case .review:
            return try PeerEnvelope.make(ReviewPayload(report: report, repository: repository), header: header,
                                         compatibility: Self.compatibility)
        case .test:
            return try PeerEnvelope.make(TestPayload(report: report), header: header, compatibility: Self.compatibility)
        case .nudge:
            return try PeerEnvelope.make(NudgePayload(mergeRequest: mergeRequest ?? "", title: title, head: head),
                                         header: header, compatibility: Self.compatibility)
        case .message:
            return try PeerEnvelope.make(TextPayload(text: text ?? ""), header: header, compatibility: Self.compatibility)
        }
    }

    public func encoded() throws -> Data { try envelope().data }

    /// Only a message this version can read, from a sender with a name, whose id (and
    /// senderID, when present) is a UUID, and with what its kind needs: a report, a GitLab MR link, or text.
    public static func decode(_ data: Data) throws -> PeerMessage {
        try PeerMessage(PeerEnvelope.read(data) { Kind(rawValue: $0.rawValue) != nil })
    }

    public init(_ envelope: PeerEnvelope) throws {
        switch envelope.header.kind {
        case ReviewPayload.kind: self.init(envelope.header, try envelope.payload(ReviewPayload.self))
        case TestPayload.kind: self.init(envelope.header, try envelope.payload(TestPayload.self))
        case NudgePayload.kind: self.init(envelope.header, try envelope.payload(NudgePayload.self))
        case TextPayload.kind: self.init(envelope.header, try envelope.payload(TextPayload.self))
        default: throw PeerError.unsupportedKind
        }
    }

    public init(_ header: PeerHeader, _ payload: ReviewPayload) {
        self.init(kind: .review, sender: header.sender, repository: payload.repository, report: payload.report,
                  senderID: header.senderID, id: header.id, sentAt: header.sentAt, avatar: header.avatar)
    }

    public init(_ header: PeerHeader, _ payload: TestPayload) {
        self.init(kind: .test, sender: header.sender, repository: nil, report: payload.report,
                  senderID: header.senderID, id: header.id, sentAt: header.sentAt, avatar: header.avatar)
    }

    public init(_ header: PeerHeader, _ payload: NudgePayload) {
        self.init(kind: .nudge, sender: header.sender, repository: nil, report: "", senderID: header.senderID,
                  id: header.id, sentAt: header.sentAt, avatar: header.avatar, mergeRequest: payload.mergeRequest,
                  title: payload.title, head: payload.head)
    }

    public init(_ header: PeerHeader, _ payload: TextPayload) {
        self.init(kind: .message, sender: header.sender, repository: nil, report: "", senderID: header.senderID,
                  id: header.id, sentAt: header.sentAt, avatar: header.avatar, text: payload.text)
    }
}

/// A review report for a colleague.
public struct ReviewPayload: PeerPayload {
    public static let kind: PeerKindName = "review"
    public let report: String
    /// The repository's folder name on the sender's machine.
    public let repository: String?

    public init(report: String, repository: String?) {
        self.report = report
        self.repository = repository
    }

    public func validate() throws {
        guard !report.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              (repository?.count ?? 0) <= PeerMessage.maxRepository else { throw PeerError.invalid }
    }
}

/// A report that runs the whole path without a review.
public struct TestPayload: PeerPayload {
    public static let kind: PeerKindName = "test"
    public let report: String

    public init(report: String) {
        self.report = report
    }

    public func validate() throws {
        guard !report.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw PeerError.invalid }
    }
}

/// 戳一戳: please review this MR. Late is worthless, so it is tried once.
public struct NudgePayload: PeerPayload {
    public static let kind: PeerKindName = "nudge"
    public static let delivery = PeerDelivery.once
    public let mergeRequest: String
    public let title: String?
    public let head: String?

    public init(mergeRequest: String, title: String?, head: String?) {
        self.mergeRequest = mergeRequest
        self.title = title
        self.head = head
    }

    public func validate() throws {
        guard case .mergeRequest(_?, _) = try? ReviewRequest.parse(mergeRequest),
              (title?.count ?? 0) <= PeerMessage.maxTitle else { throw PeerError.invalid }
    }
}

/// A few lines of text, as every copy since 2.26 reads them.
public struct TextPayload: PeerPayload {
    public static let kind: PeerKindName = "message"
    public static let maxText = 2000
    public let text: String

    public init(text: String) {
        self.text = text
    }

    public func validate() throws {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.count <= Self.maxText else {
            throw PeerError.invalid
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
