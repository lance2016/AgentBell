import Foundation

/// What one AgentBell sends another over the local network: a review report, or a test
/// that takes the same path without a real review. One message per connection, answered
/// by a `PeerReply` once the receiver has saved it.
public struct PeerMessage: Sendable, Equatable, Codable, Identifiable {
    public enum Kind: String, Sendable, Codable {
        case review
        case test
    }

    /// Bumped when an older AgentBell could no longer read what a newer one sends.
    public static let protocolVersion = 1
    static let maxSender = 100
    static let maxRepository = 200

    public let version: Int
    /// A UUID: it names the receiver's inbox file.
    public let id: String
    public let kind: Kind
    /// The sender's display name, as set in their Settings.
    public let sender: String
    public let sentAt: Date
    /// The repository's folder name on the sender's machine, such as robot-web. Its path
    /// there means nothing on the receiver's machine.
    public let repository: String?
    public let report: String

    public init(kind: Kind, sender: String, repository: String?, report: String,
                id: String = UUID().uuidString, sentAt: Date = Date()) {
        version = Self.protocolVersion
        self.id = id
        self.kind = kind
        self.sender = sender
        self.sentAt = sentAt
        self.repository = repository
        self.report = report
    }

    /// A message that runs the whole path, from sending to the receiver's inbox and
    /// notification, without a review. Its header names a branch no task is on.
    public static func test(sender: String, at date: Date = Date()) -> PeerMessage {
        let time = date.formatted(date: .omitted, time: .standard)
        let report = """
        ## Review
        - 审查范围 test/agentbell-peer → main
        - 源提交 0000000

        这是 \(sender) 在 \(time) 发出的测试消息。

        看到它，说明同事互传可以送达。可以直接删除；挂到任务也行，只是任务里会多一份测试报告。
        """
        return PeerMessage(kind: .test, sender: sender, repository: nil, report: report, sentAt: date)
    }

    public func encoded() throws -> Data { try PeerCoding.encoder.encode(self) }

    /// Only a message this version can read, from a sender with a name, whose id is a
    /// UUID and whose report is not empty.
    public static func decode(_ data: Data) throws -> PeerMessage {
        struct Versioned: Decodable { let version: Int }
        guard let versioned = try? PeerCoding.decoder.decode(Versioned.self, from: data) else {
            throw PeerError.invalid
        }
        guard versioned.version == protocolVersion else { throw PeerError.versionMismatch }
        guard let message = try? PeerCoding.decoder.decode(PeerMessage.self, from: data),
              UUID(uuidString: message.id) != nil,
              !message.sender.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              message.sender.count <= maxSender,
              (message.repository?.count ?? 0) <= maxRepository,
              !message.report.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw PeerError.invalid }
        return message
    }
}

/// The receiver's answer: saved, or why not.
public struct PeerReply: Sendable, Equatable, Codable {
    public let error: String?

    public static let ok = PeerReply(error: nil)

    public init(error: String?) {
        self.error = error
    }

    public func encoded() throws -> Data { try PeerCoding.encoder.encode(self) }

    public static func decode(_ data: Data) throws -> PeerReply {
        guard let reply = try? PeerCoding.decoder.decode(PeerReply.self, from: data) else { throw PeerError.invalid }
        return reply
    }
}

public enum PeerError: LocalizedError, Equatable {
    case invalid
    case versionMismatch
    case tooLarge
    case timeout
    case unreachable(String)
    case connection(String)
    /// The receiver read the message and turned it down, with its reason.
    case refused(String)

    public var errorDescription: String? {
        switch self {
        case .invalid: "消息格式不对"
        case .versionMismatch: "双方的版本不同，请都更新到最新版"
        case .tooLarge: "内容太大，超过 1 MB"
        case .timeout: "对方没有响应"
        case .unreachable(let reason): "连不上对方：\(reason)"
        case .connection(let reason): "连接中断：\(reason)"
        case .refused(let reason): "对方没有收下：\(reason)"
        }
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
