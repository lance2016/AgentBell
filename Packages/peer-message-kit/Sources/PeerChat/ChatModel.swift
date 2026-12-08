import CryptoKit
import Foundation
import PeerWire

/// A few lines of text. The kind every copy has read since protocol level 1, so text
/// reaches older colleagues too.
public struct ChatText: PeerPayload, Equatable {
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

/// A picture or a sticker: one attachment whose `role` says which. Level 2, so it goes
/// only to copies that take attachments.
public struct ChatMedia: PeerPayload, Equatable {
    public static let kind: PeerKindName = "media"
    public static let level = 2

    public init() {}
}

/// What one chat message holds.
public struct ChatContent: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case text
        case image
        case sticker
    }

    public let kind: Kind
    public let text: String?
    public let attachment: PeerAttachment?

    public static func text(_ text: String) -> ChatContent {
        ChatContent(kind: .text, text: text, attachment: nil)
    }

    public static func image(_ attachment: PeerAttachment) -> ChatContent {
        ChatContent(kind: .image, text: nil, attachment: attachment)
    }

    public static func sticker(_ attachment: PeerAttachment) -> ChatContent {
        ChatContent(kind: .sticker, text: nil, attachment: attachment)
    }

    /// One line for a list or a notification.
    public var preview: String {
        switch kind {
        case .text:
            let line = (text ?? "").split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            return line.trimmingCharacters(in: .whitespaces)
        case .image: return "[图片]"
        case .sticker: return "[表情]"
        }
    }
}

/// One message in a conversation, sent or received.
public struct ChatMessage: Codable, Equatable, Sendable, Identifiable {
    public enum Direction: String, Codable, Sendable {
        case incoming
        case outgoing
    }

    public enum Delivery: String, Codable, Sendable {
        case sending
        /// The colleague is away: it goes once they are back.
        case queued
        case sent
        case failed
        case received
    }

    /// The wire id: a message sent twice is kept once.
    public let id: String
    public let direction: Direction
    public let content: ChatContent
    /// On this Mac's clock: when it was written here, or arrived here.
    public let at: Date
    public var delivery: Delivery
    /// Why it was not delivered, in words.
    public var failure: String?
    /// Read on this Mac; a message of one's own is always read.
    public var read: Bool

    public init(id: String = UUID().uuidString, direction: Direction, content: ChatContent, at: Date = Date(),
                delivery: Delivery, failure: String? = nil, read: Bool) {
        self.id = id
        self.direction = direction
        self.content = content
        self.at = at
        self.delivery = delivery
        self.failure = failure
        self.read = read
    }

    public var isUnread: Bool { direction == .incoming && !read }
}

/// Everything said with one colleague, oldest first.
public struct Conversation: Codable, Equatable, Sendable, Identifiable {
    /// Their device id, or for a copy before device ids, a digest of their name and avatar.
    public let id: String
    /// As they last called themselves.
    public var name: String
    public var avatar: String?
    public var messages: [ChatMessage]
    /// Pictures from them show without asking.
    public var showsImages: Bool

    public init(id: String, name: String, avatar: String?, messages: [ChatMessage] = [], showsImages: Bool = false) {
        self.id = id
        self.name = name
        self.avatar = avatar
        self.messages = messages
        self.showsImages = showsImages
    }

    public var unreadCount: Int { messages.filter(\.isUnread).count }
    /// Their device, which messages can wait for while they are away; nil for a
    /// conversation from before device ids.
    public var deviceID: String? { UUID(uuidString: id) != nil ? id : nil }
    public var lastActivity: Date { messages.last?.at ?? .distantPast }
    public var last: ChatMessage? { messages.last }

    /// Pictures show at once from someone the user has written to, or chose to see:
    /// a stranger's start folded.
    public var trusted: Bool { showsImages || messages.contains { $0.direction == .outgoing } }

    /// The id of a sender's conversation: their device, else their name and avatar.
    public static func id(senderID: String?, sender: String, avatar: String?) -> String {
        if let senderID, let uuid = UUID(uuidString: senderID) { return uuid.uuidString }
        let digest = SHA256.hash(data: Data("\(sender)\u{1F}\(avatar ?? "")".utf8))
        return "legacy-" + digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// Ids that name a file: a UUID, or a legacy digest.
    static func isValidID(_ id: String) -> Bool {
        if UUID(uuidString: id) != nil { return true }
        guard id.hasPrefix("legacy-") else { return false }
        let digest = id.dropFirst("legacy-".count)
        return digest.count == 16 && digest.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

/// The conversations, one JSON file each.
public struct ConversationStore: Sendable {
    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    /// Files that do not read are skipped.
    public func load() -> [Conversation] {
        let files = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil,
                                                                   options: [.skipsHiddenFiles])) ?? []
        let decoder = PeerJSON.decoder
        return files.filter { $0.pathExtension == "json" }
            .compactMap { (try? Data(contentsOf: $0)).flatMap { try? decoder.decode(Conversation.self, from: $0) } }
    }

    public func save(_ conversation: Conversation) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try PeerJSON.encoder.encode(conversation).write(to: try url(for: conversation.id), options: .atomic)
    }

    public func delete(_ id: String) throws {
        let url = try url(for: id)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.removeItem(at: url)
    }

    private func url(for id: String) throws -> URL {
        guard Conversation.isValidID(id) else { throw PeerError.invalid }
        return root.appendingPathComponent(id.lowercased() + ".json")
    }
}
