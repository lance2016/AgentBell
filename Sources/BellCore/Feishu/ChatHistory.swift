import Foundation

/// A chat's past messages, read for the model: the range it asked for, Feishu's list
/// replies, and the transcript it gets back.
public enum ChatHistory {
    public static let defaultLimit = 200
    public static let maxLimit = 300
    /// Longest text kept of one message.
    static let messageLimit = 500

    /// Which messages to read: those sent from `start` to `end`, at most `limit`, the latest.
    public struct Query: Equatable, Sendable {
        public let start: Date
        public let end: Date
        public let limit: Int

        public init(start: Date, end: Date, limit: Int) {
            self.start = start
            self.end = end
            self.limit = limit
        }
    }

    /// One message as the list gives it. Kinds without text, such as images, have a
    /// placeholder like `[图片]`.
    public struct Entry: Equatable, Sendable {
        public let id: String
        /// An open_id, or an app id for a bot.
        public let senderID: String
        public let fromApp: Bool
        public let text: String
        public let at: Date

        public init(id: String, senderID: String, fromApp: Bool, text: String, at: Date) {
            self.id = id
            self.senderID = senderID
            self.fromApp = fromApp
            self.text = text
            self.at = at
        }
    }

    /// The model's arguments as a query. A failure's message goes back to the model, so
    /// it can try again or say why it could not read.
    public static func query(arguments: String, now: Date = Date(), timeZone: TimeZone = .current) throws -> Query {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) as? [String: Any] else {
            throw ChatFailure("参数不是 JSON 对象")
        }
        guard let startText = object["start_time"] as? String, let start = date(startText, timeZone: timeZone) else {
            throw ChatFailure("start_time 缺少或看不懂，要 ISO 8601 格式，例如 2026-12-09T00:00:00+08:00")
        }
        var end = now
        if let endText = object["end_time"] as? String, !endText.isEmpty {
            guard let parsed = date(endText, timeZone: timeZone) else { throw ChatFailure("end_time 看不懂，格式同 start_time") }
            end = min(parsed, now)
        }
        guard start < end else { throw ChatFailure("start_time 要早于 end_time 和现在") }
        let limit = (object["limit"] as? Int).map { min(max($0, 1), maxLimit) } ?? defaultLimit
        return Query(start: start, end: end, limit: limit)
    }

    /// ISO 8601 with or without a zone, or `yyyy-MM-dd HH:mm(:ss)`, or a bare day; a time
    /// without a zone is in `timeZone`.
    static func date(_ text: String, timeZone: TimeZone) -> Date? {
        let text = text.trimmingCharacters(in: .whitespaces)
        let iso = ISO8601DateFormatter()
        if let date = iso.date(from: text) { return date }
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: text) { return date }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        for format in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: text) { return date }
        }
        return nil
    }

    /// What the model reads: the range, how many, then one line per message in time order.
    /// `names` maps open_ids and app ids to names; an unknown person shows their id's end.
    public static func transcript(_ entries: [Entry], query: Query, truncated: Bool, names: [String: String],
                                  timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "MM-dd HH:mm"
        let range = "\(formatter.string(from: query.start)) 到 \(formatter.string(from: query.end))"
        guard !entries.isEmpty else { return "这个聊天 \(range) 没有消息。" }
        let header = "这个聊天 \(range) 的消息，共 \(entries.count) 条"
            + (truncated ? "（超过上限，只有最近的 \(entries.count) 条）" : "") + "，按时间顺序："
        let lines = entries.sorted { $0.at < $1.at }.map { entry in
            let name = names[entry.senderID].flatMap { $0.isEmpty ? nil : $0 }
                ?? (entry.fromApp ? "机器人" : "成员…\(entry.senderID.suffix(4))")
            let text = entry.text.count > messageLimit ? String(entry.text.prefix(messageLimit)) + "…" : entry.text
            return "[\(formatter.string(from: entry.at))] \(name)：\(text.replacingOccurrences(of: "\n", with: "\n  "))"
        }
        return ([header] + lines).joined(separator: "\n")
    }
}

extension FeishuAPI {
    /// Messages per page of the list; Feishu's most.
    static let messagePage = 50

    /// `GET /open-apis/im/v1/messages`: one page of a chat's messages sent between two
    /// times, newest first. The bot must be in the group; needs `im:message:readonly` and,
    /// for a group, 获取群组中所有消息 (`im:message.group_msg`).
    public static func messagesRequest(chatID: String, start: Date, end: Date, pageToken: String?, token: String) -> URLRequest {
        var query = ["container_id_type": "chat", "container_id": chatID,
                     "start_time": String(Int(start.timeIntervalSince1970)), "end_time": String(Int(end.timeIntervalSince1970)),
                     "sort_type": "ByCreateTimeDesc", "page_size": String(messagePage)]
        if let pageToken { query["page_token"] = pageToken }
        return request("GET", "open-apis/im/v1/messages", query: query, token: token)
    }

    /// `GET /open-apis/im/v1/messages/{message_id}`: one message, such as the one a
    /// question quotes. Its reply holds `items` like the list's, read by `parseMessages`.
    public static func messageRequest(_ messageID: String, token: String) -> URLRequest {
        request("GET", "open-apis/im/v1/messages/\(escapeID(messageID))", token: token)
    }

    /// One page of messages, and the token of the next when there is more. Deleted and
    /// system messages are left out.
    public static func parseMessages(_ data: Data, status: Int) throws -> (entries: [ChatHistory.Entry], next: String?) {
        let reply = try parseReply(data, status: status)
        let entries = (reply["items"] as? [[String: Any]] ?? []).compactMap { item -> ChatHistory.Entry? in
            let type = item["msg_type"] as? String ?? ""
            guard item["deleted"] as? Bool != true, type != "system", let id = item["message_id"] as? String else { return nil }
            let sender = item["sender"] as? [String: Any]
            let mentions = (item["mentions"] as? [[String: Any]] ?? []).map { mention in
                FeishuEvent.Mention(key: mention["key"] as? String, id: FeishuEvent.UserID(open_id: mention["id"] as? String),
                                    name: mention["name"] as? String)
            }
            let content = (item["body"] as? [String: Any])?["content"] as? String ?? ""
            let milliseconds = Double(item["create_time"] as? String ?? "") ?? 0
            return ChatHistory.Entry(id: id, senderID: sender?["id"] as? String ?? "",
                                     fromApp: sender?["sender_type"] as? String == "app",
                                     text: MessageContent.historyText(type: type, content: content, mentions: mentions),
                                     at: Date(timeIntervalSince1970: milliseconds / 1000))
        }
        return (entries, nextPage(reply))
    }

    /// `GET /open-apis/im/v1/chats/{chat_id}/members`: names of a group's people, so the
    /// transcript says who spoke. Needs `im:chat.members:read`.
    public static func membersRequest(chatID: String, pageToken: String?, token: String) -> URLRequest {
        var query = ["member_id_type": "open_id", "page_size": "100"]
        if let pageToken { query["page_token"] = pageToken }
        return request("GET", "open-apis/im/v1/chats/\(escapeID(chatID))/members", query: query, token: token)
    }

    public static func parseMembers(_ data: Data, status: Int) throws -> (names: [String: String], next: String?) {
        let reply = try parseReply(data, status: status)
        var names: [String: String] = [:]
        for item in reply["items"] as? [[String: Any]] ?? [] {
            if let id = item["member_id"] as? String, let name = item["name"] as? String, !name.isEmpty { names[id] = name }
        }
        return (names, nextPage(reply))
    }

    private static func nextPage(_ reply: [String: Any]) -> String? {
        guard reply["has_more"] as? Bool == true, let token = reply["page_token"] as? String, !token.isEmpty else { return nil }
        return token
    }

    private static func escapeID(_ id: String) -> String {
        id.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "_-"))) ?? id
    }
}
