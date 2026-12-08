import CryptoKit
import Foundation
import PeerWire

/// A few lines of text, perhaps in reply to an earlier message.
public struct ChatText: PeerPayload, Equatable {
    public static let kind: PeerKindName = "message"
    public static let maxText = 2000
    public let text: String
    public let replyTo: ChatQuote?

    public init(text: String, replyTo: ChatQuote? = nil) {
        self.text = text
        self.replyTo = replyTo
    }

    public func validate() throws {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.count <= Self.maxText,
              replyTo?.isValid ?? true else {
            throw PeerError.invalid
        }
    }
}

/// The message a reply answers: its id, and a line of it as it read, so the reply makes
/// sense even where the original is gone.
public struct ChatQuote: Codable, Equatable, Sendable {
    public static let maxPreview = 120
    public let id: String
    public let preview: String

    public init(id: String, preview: String) {
        self.id = id
        self.preview = String(preview.prefix(Self.maxPreview))
    }

    var isValid: Bool { UUID(uuidString: id) != nil && !preview.isEmpty && preview.count <= Self.maxPreview }
}

/// A small gesture between colleagues, such as a poke. `action` is open, like
/// `PeerRefusal`: an app adds its own, and shows `fallback` for one it does not know. Worth
/// nothing later, so it goes once and only while the colleague is on the network; what it
/// looks like is up to each app.
public struct ChatInteraction: PeerPayload, Equatable {
    public static let kind: PeerKindName = "interaction"
    public static let level = 2
    public static let delivery = PeerDelivery.once
    public static let maxAction = 32
    public static let maxFallback = 40
    /// Least time between two of one's own to the same colleague.
    public static let cooldown: TimeInterval = 10
    /// The most taken from one colleague in a minute.
    public static let perMinute = 5

    public static let poke = "poke"

    public let action: String
    /// For the receiver, after the sender's name, such as 戳了戳你.
    public let fallback: String

    public init(action: String, fallback: String) {
        self.action = action
        self.fallback = fallback
    }

    public func validate() throws {
        guard !action.isEmpty, action.count <= Self.maxAction,
              action.unicodeScalars.allSatisfy({ $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-") }),
              !fallback.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, fallback.count <= Self.maxFallback
        else { throw PeerError.invalid }
    }
}

/// Tells the colleague how far their messages were read: up to and including `upTo`.
/// Sent only while they are on the network; one that does not get through is dropped.
public struct ChatRead: PeerPayload, Equatable {
    public static let kind: PeerKindName = "read"
    public static let level = 2
    public static let delivery = PeerDelivery.once
    public let upTo: String

    public init(upTo: String) {
        self.upTo = upTo
    }

    public func validate() throws {
        guard UUID(uuidString: upTo) != nil else { throw PeerError.invalid }
    }
}

/// Takes back a message of one's own: the receiver drops what it said. Waits for a
/// colleague who is away, like the message did.
public struct ChatRevoke: PeerPayload, Equatable {
    public static let kind: PeerKindName = "revoke"
    public static let level = 2
    /// How long after it was written a message can be taken back.
    public static let window: TimeInterval = 120
    /// The id of the message taken back.
    public let target: String

    public init(target: String) {
        self.target = target
    }

    public func validate() throws {
        guard UUID(uuidString: target) != nil else { throw PeerError.invalid }
    }
}

/// A picture, a sticker or a file: one attachment whose `role` says which. A file
/// carries its name.
public struct ChatMedia: PeerPayload, Equatable {
    public static let kind: PeerKindName = "media"
    public static let level = 2
    public let name: String?

    public init(name: String? = nil) {
        self.name = name
    }

    public func validate() throws {
        guard name.map({ ChatFiles.safeName($0) == $0 }) ?? true else { throw PeerError.invalid }
    }
}

/// What one chat message holds.
public struct ChatContent: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case text
        case image
        case sticker
        case file
        /// A gesture such as a poke: `action`, with `text` for one this app does not know.
        case interaction
        /// Taken back by its sender: nothing of what it said is kept.
        case revoked

        /// The roles a `media` attachment may have.
        public static let media: Set<Kind> = [.image, .sticker, .file]
    }

    public let kind: Kind
    public let text: String?
    public let attachment: PeerAttachment?
    /// The message a text answers.
    public let replyTo: ChatQuote?
    /// A file's name, safe to save under.
    public let fileName: String?
    /// An interaction's action.
    public let action: String?

    public static func text(_ text: String, replyTo: ChatQuote? = nil) -> ChatContent {
        ChatContent(kind: .text, text: text, attachment: nil, replyTo: replyTo, fileName: nil, action: nil)
    }

    public static func image(_ attachment: PeerAttachment) -> ChatContent {
        ChatContent(kind: .image, text: nil, attachment: attachment, replyTo: nil, fileName: nil, action: nil)
    }

    public static func sticker(_ attachment: PeerAttachment) -> ChatContent {
        ChatContent(kind: .sticker, text: nil, attachment: attachment, replyTo: nil, fileName: nil, action: nil)
    }

    public static func file(_ attachment: PeerAttachment, name: String) -> ChatContent {
        ChatContent(kind: .file, text: nil, attachment: attachment, replyTo: nil, fileName: name, action: nil)
    }

    public static func interaction(_ action: String, fallback: String) -> ChatContent {
        ChatContent(kind: .interaction, text: fallback, attachment: nil, replyTo: nil, fileName: nil, action: action)
    }

    public static let revoked = ChatContent(kind: .revoked, text: nil, attachment: nil, replyTo: nil, fileName: nil,
                                            action: nil)

    /// One line for a list or a notification.
    public var preview: String {
        switch kind {
        case .text:
            let line = (text ?? "").split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            return line.trimmingCharacters(in: .whitespaces)
        case .image: return "[图片]"
        case .sticker: return "[表情]"
        case .file: return "[文件] " + (fileName ?? "")
        case .interaction: return "[" + (text ?? "互动") + "]"
        case .revoked: return "撤回了一条消息"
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
    public var content: ChatContent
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

    /// One's own message, still within `ChatRevoke.window` of being written, that went or
    /// waits to go.
    public func canRevoke(now: Date = Date()) -> Bool {
        direction == .outgoing && content.kind != .revoked && content.kind != .interaction
            && (delivery == .sent || delivery == .queued)
            && now.timeIntervalSince(at) <= ChatRevoke.window
    }

    /// What a reply to it quotes.
    public var quote: ChatQuote { ChatQuote(id: id, preview: content.preview) }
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
    /// What arrives does not ring, nor count toward the total unread.
    public var muted: Bool
    /// Kept at the top of the list.
    public var pinned: Bool
    /// The last of the user's messages the colleague said they read.
    public var seenUpTo: String?

    public init(id: String, name: String, avatar: String?, messages: [ChatMessage] = [], showsImages: Bool = false,
                muted: Bool = false, pinned: Bool = false, seenUpTo: String? = nil) {
        self.id = id
        self.name = name
        self.avatar = avatar
        self.messages = messages
        self.showsImages = showsImages
        self.muted = muted
        self.pinned = pinned
        self.seenUpTo = seenUpTo
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, avatar, messages, showsImages, muted, pinned, seenUpTo
    }

    /// Files written before a field existed read with its default.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(id: container.decode(String.self, forKey: .id), name: container.decode(String.self, forKey: .name),
                      avatar: container.decodeIfPresent(String.self, forKey: .avatar),
                      messages: container.decode([ChatMessage].self, forKey: .messages),
                      showsImages: container.decodeIfPresent(Bool.self, forKey: .showsImages) ?? false,
                      muted: container.decodeIfPresent(Bool.self, forKey: .muted) ?? false,
                      pinned: container.decodeIfPresent(Bool.self, forKey: .pinned) ?? false,
                      seenUpTo: container.decodeIfPresent(String.self, forKey: .seenUpTo))
    }

    /// The user's last message the colleague has read, if any.
    public var lastSeen: ChatMessage? {
        guard let seenUpTo, let index = messages.firstIndex(where: { $0.id == seenUpTo }) else { return nil }
        return messages[...index].last { $0.direction == .outgoing && $0.content.kind != .revoked }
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
        try Self.encoder.encode(conversation).write(to: try url(for: conversation.id), options: .atomic)
    }

    /// Compact: a long conversation is rewritten on every change, so no indentation.
    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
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

extension PeerRefusal {
    /// The receiver takes no interactions such as pokes.
    public static let interactionsOff = PeerRefusal("interactions_off")
}
