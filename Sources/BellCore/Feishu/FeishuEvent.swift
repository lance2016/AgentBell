import Foundation

/// A chat message from a remote channel, already stripped of the channel's own format.
/// It is what the rest of AgentBell sees of Feishu, so another channel can supply the same.
/// Its text is whatever someone typed: untrusted input, never an instruction to follow.
public struct RemoteMessage: Equatable, Sendable {
    public enum ChatKind: String, Equatable, Sendable, Codable {
        case direct, group
    }

    public let messageID: String
    public let chatID: String
    public let chatKind: ChatKind
    /// The sender's id inside this app (Feishu's open_id).
    public let senderID: String
    /// Feishu's message type, such as text or post.
    public let type: String
    /// The text with the mention of the bot removed; nil for a type that carries no text.
    public let text: String?
    /// The bot itself was mentioned. Always true in a direct chat.
    public let mentionsBot: Bool
    public let sentAt: Date
    /// The message this one answers, when it was sent as a reply.
    public let repliesTo: String?
    /// The App ID of the bot it came to: answers go out through that bot.
    public let bot: String

    public init(messageID: String, chatID: String, chatKind: ChatKind, senderID: String, type: String,
                text: String?, mentionsBot: Bool, sentAt: Date, repliesTo: String? = nil, bot: String = "") {
        self.bot = bot
        self.messageID = messageID
        self.chatID = chatID
        self.chatKind = chatKind
        self.senderID = senderID
        self.type = type
        self.text = text
        self.mentionsBot = mentionsBot
        self.sentAt = sentAt
        self.repliesTo = repliesTo
    }
}

/// An event pushed over the long connection, as far as AgentBell reads it.
public enum FeishuEvent: Equatable, Sendable {
    /// `im.message.receive_v1` from a person.
    case message(RemoteMessage, eventID: String)
    /// `card.action.trigger`: someone clicked a button on one of the bot's cards.
    case cardAction(CardAction, eventID: String)
    /// A message another app or bot sent, this one included.
    case fromApp(messageID: String)
    /// An event for a different app: a sign of crossed credentials, never acted on.
    case foreignApp(String)
    /// An event type AgentBell does not subscribe to.
    case other(type: String, eventID: String)

    public struct ParseError: Error, Equatable {
        public let reason: String
    }

    /// A button click. Whoever clicked, which card, and the value the button was sent with;
    /// for a button in a form, its name and the form's fields instead.
    public struct CardAction: Equatable, Sendable {
        public let operatorID: String
        public let messageID: String
        public let chatID: String
        public let value: [String: String]
        public let name: String
        /// Each field by name; a multiple choice joined with commas.
        public let formValue: [String: String]
        /// The App ID of the bot whose card it was.
        public let bot: String

        public init(operatorID: String, messageID: String, chatID: String, value: [String: String],
                    name: String = "", formValue: [String: String] = [:], bot: String = "") {
            self.bot = bot
            self.operatorID = operatorID
            self.messageID = messageID
            self.chatID = chatID
            self.value = value
            self.name = name
            self.formValue = formValue
        }
    }

    /// The event schema 2.0 envelope: `{"schema":"2.0","header":{…},"event":{…}}`.
    /// `botOpenID` decides whether a group message mentions the bot; without it any
    /// mention counts, which is what the group-@ permission delivers anyway.
    public static func parse(_ payload: Data, appID: String, botOpenID: String?) throws -> FeishuEvent {
        let envelope: Envelope
        do {
            envelope = try JSONDecoder().decode(Envelope.self, from: payload)
        } catch {
            throw ParseError(reason: "not an event envelope")
        }
        guard let header = envelope.header else { throw ParseError(reason: "no event header") }
        if let app = header.app_id, !app.isEmpty, app != appID { return .foreignApp(app) }
        if header.event_type == "card.action.trigger" {
            guard let event = envelope.event, let operatorID = event.operator?.open_id, !operatorID.isEmpty,
                  let messageID = event.context?.open_message_id else {
                throw ParseError(reason: "card action without an operator or a card")
            }
            return .cardAction(CardAction(operatorID: operatorID, messageID: messageID, chatID: event.context?.open_chat_id ?? "",
                                          value: event.action?.value ?? [:], name: event.action?.name ?? "",
                                          formValue: event.action?.formValue ?? [:], bot: appID),
                               eventID: header.event_id ?? messageID)
        }
        guard header.event_type == "im.message.receive_v1" else {
            return .other(type: header.event_type ?? "", eventID: header.event_id ?? "")
        }
        guard let event = envelope.event, let message = event.message, let messageID = message.message_id,
              let chatID = message.chat_id else {
            throw ParseError(reason: "message event without a message")
        }
        if event.sender?.sender_type != "user" { return .fromApp(messageID: messageID) }
        guard let senderID = event.sender?.sender_id?.open_id, !senderID.isEmpty else {
            throw ParseError(reason: "message event without a sender")
        }
        let kind: RemoteMessage.ChatKind = message.chat_type == "p2p" ? .direct : .group
        let mentions = message.mentions ?? []
        let botKeys = Set(mentions.filter { mention in
            guard let botOpenID else { return true }
            return mention.id?.open_id == botOpenID
        }.compactMap(\.key))
        let type = message.message_type ?? ""
        let text = message.content.flatMap { MessageContent.text(type: type, content: $0, mentions: mentions, dropping: botKeys) }
        let sentAt = message.create_time.flatMap(Double.init).map { Date(timeIntervalSince1970: $0 / 1000) } ?? Date()
        return .message(RemoteMessage(messageID: messageID, chatID: chatID, chatKind: kind, senderID: senderID,
                                      type: type, text: text, mentionsBot: kind == .direct || !botKeys.isEmpty,
                                      sentAt: sentAt, repliesTo: message.parent_id.flatMap { $0.isEmpty ? nil : $0 },
                                      bot: appID),
                        eventID: header.event_id ?? messageID)
    }

    // The JSON as Feishu writes it; field names are Feishu's.
    // swiftlint:disable identifier_name
    private struct Envelope: Decodable {
        let header: Header?
        let event: Event?
    }

    private struct Header: Decodable {
        let event_id: String?
        let event_type: String?
        let app_id: String?
    }

    private struct Event: Decodable {
        let sender: Sender?
        let message: Message?
        // card.action.trigger
        let `operator`: UserID?
        let action: Action?
        let context: Context?
    }

    private struct Action: Decodable {
        let value: [String: String]?
        let name: String?
        let formValue: [String: String]

        /// A value that is not all strings was not sent by AgentBell: read as empty.
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            value = try? container.decodeIfPresent([String: String].self, forKey: .value)
            name = try? container.decodeIfPresent(String.self, forKey: .name)
            let fields = (try? container.decodeIfPresent([String: FormField].self, forKey: .form_value)) ?? [:]
            formValue = fields.compactMapValues(\.text)
        }

        enum CodingKeys: String, CodingKey { case value, name, form_value }
    }

    /// A text, a choice, or several choices.
    private struct FormField: Decodable {
        let text: String?

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let text = try? container.decode(String.self) {
                self.text = text
            } else if let list = try? container.decode([String].self) {
                text = list.joined(separator: ",")
            } else {
                text = nil
            }
        }
    }

    private struct Context: Decodable {
        let open_message_id: String?
        let open_chat_id: String?
    }

    private struct Sender: Decodable {
        let sender_id: UserID?
        let sender_type: String?
    }

    struct UserID: Decodable {
        let open_id: String?
    }

    private struct Message: Decodable {
        let message_id: String?
        let parent_id: String?
        let chat_id: String?
        let chat_type: String?
        let message_type: String?
        let content: String?
        let create_time: String?
        let mentions: [Mention]?
    }

    struct Mention: Decodable {
        let key: String?
        let id: UserID?
        let name: String?
    }
    // swiftlint:enable identifier_name
}

/// The text inside a message's `content`, which is itself a JSON string.
enum MessageContent {
    /// text: `{"text":"@_user_1 hello"}`. post: `{"title":"…","content":[[{"tag":"text","text":"…"}]]}`,
    /// sometimes wrapped in a language key such as `zh_cn`. Mentions of the bot go; other
    /// mentions become `@name`. Nil for types without text, such as images and files.
    static func text(type: String, content: String, mentions: [FeishuEvent.Mention], dropping botKeys: Set<String>) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(content.utf8)) as? [String: Any] else { return nil }
        let raw: String
        switch type {
        case "text":
            guard let text = object["text"] as? String else { return nil }
            raw = text
        case "post":
            guard let post = postBody(object) else { return nil }
            raw = postText(post)
        default:
            return nil
        }
        var text = raw
        // Longest keys first, so @_user_1 does not eat the start of @_user_10.
        for mention in mentions.sorted(by: { ($0.key?.count ?? 0) > ($1.key?.count ?? 0) }) {
            guard let key = mention.key, !key.isEmpty else { continue }
            text = text.replacingOccurrences(of: key, with: botKeys.contains(key) ? "" : "@" + (mention.name ?? ""))
        }
        // Each line with its spaces collapsed: a removed mention leaves none behind.
        return text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.split(separator: " ").joined(separator: " ") }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A message read back from a chat's history: its text, a card's title and text, or
    /// a placeholder such as `[图片]`. Every mention stays, as `@name`.
    static func historyText(type: String, content: String, mentions: [FeishuEvent.Mention]) -> String {
        if let text = text(type: type, content: content, mentions: mentions, dropping: []), !text.isEmpty { return text }
        if type == "interactive", let object = try? JSONSerialization.jsonObject(with: Data(content.utf8)) as? [String: Any],
           let elements = object["elements"] as? [[[String: Any]]] {
            let text = postText(["title": object["title"] ?? "", "content": elements])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { return "[卡片] " + text }
        }
        return placeholder(type)
    }

    static func placeholder(_ type: String) -> String {
        switch type {
        case "image": "[图片]"
        case "file": "[文件]"
        case "audio": "[语音]"
        case "media": "[视频]"
        case "sticker": "[表情]"
        case "interactive": "[卡片]"
        case "share_chat": "[群名片]"
        case "share_user": "[个人名片]"
        case "merge_forward": "[合并转发的聊天记录]"
        case "location": "[位置]"
        default: "[\(type)]"
        }
    }

    private static func postBody(_ object: [String: Any]) -> [String: Any]? {
        if object["content"] != nil { return object }
        // `{"zh_cn":{"title":…,"content":…}}`: take the first language that has content.
        return object.values.lazy.compactMap { $0 as? [String: Any] }.first { $0["content"] != nil }
    }

    /// Paragraphs one a line; inside one, text, links and mentions in order.
    private static func postText(_ post: [String: Any]) -> String {
        var lines: [String] = []
        if let title = post["title"] as? String, !title.isEmpty { lines.append(title) }
        for paragraph in post["content"] as? [[[String: Any]]] ?? [] {
            let line = paragraph.map { element -> String in
                switch element["tag"] as? String {
                case "text", "code_block": return element["text"] as? String ?? ""
                case "a":
                    // Spaced off, so the address does not run into the words around it.
                    let text = element["text"] as? String ?? ""
                    let href = element["href"] as? String ?? ""
                    return " " + (href.isEmpty || text.contains(href) ? text : "\(text) \(href)") + " "
                case "at": return element["user_id"] as? String ?? ""
                default: return ""
                }
            }.joined()
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }
}
