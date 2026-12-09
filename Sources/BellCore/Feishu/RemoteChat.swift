import Foundation

/// The wire format of an OpenAI-style model endpoint: which path a request goes to and how
/// its body and answer look.
public enum ChatAPI: String, CaseIterable, Identifiable, Sendable {
    case chatCompletions = "chat-completions"
    /// OpenAI's Responses API. Listed so the setting has a place for it; not sent yet.
    case responses

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .chatCompletions: "Chat Completions"
        case .responses: "Responses"
        }
    }

    /// Appended to the base address the user typed.
    public var path: String {
        switch self {
        case .chatCompletions: "chat/completions"
        case .responses: "responses"
        }
    }

    public var isSupported: Bool { self == .chatCompletions }
}

/// Where small talk goes: the API, the base address up to the version, and the model.
public struct ChatEndpoint: Equatable, Sendable {
    public let api: ChatAPI
    public let baseURL: URL
    public let model: String

    /// Nil when the address is not an http(s) URL with a host, or the model is empty.
    public init?(api: ChatAPI, address: String, model: String) {
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty, let base = Self.base(from: address) else { return nil }
        self.api = api
        self.baseURL = base
        self.model = model
    }

    public var url: URL { baseURL.appending(path: api.path) }

    /// The base the user meant: spaces, trailing slashes and a pasted endpoint path removed,
    /// so `…/v1/` and `…/v1/chat/completions` both give `…/v1`.
    static func base(from address: String) -> URL? {
        var text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        for api in ChatAPI.allCases where text.lowercased().hasSuffix("/" + api.path) {
            text.removeLast(api.path.count + 1)
        }
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty, url.query == nil else { return nil }
        return url
    }
}

/// One side of an exchange, kept for the next question's context.
public struct ChatTurn: Equatable, Sendable {
    public enum Role: String, Sendable {
        case user, assistant
    }

    public let role: Role
    public let text: String

    public init(_ role: Role, _ text: String) {
        self.role = role
        self.text = text
    }
}

/// Why a model request gave no answer, in words for 最近通信 and the reply card.
public struct ChatFailure: Error, Equatable, Sendable {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }
}

/// Builds requests for a `ChatEndpoint` and reads their answers.
public enum ChatRequest {
    public static let timeout: TimeInterval = 60

    /// `stream` asks for server-sent events, read with `ChatStream`.
    public static func make(_ endpoint: ChatEndpoint, key: String, system: String?, turns: [ChatTurn],
                            stream: Bool = false) throws -> URLRequest {
        var body: [String: Any]
        switch endpoint.api {
        case .chatCompletions:
            let messages = (system.map { [["role": "system", "content": $0]] } ?? [])
                + turns.map { ["role": $0.role.rawValue, "content": $0.text] }
            body = ["model": endpoint.model, "messages": messages]
            if stream { body["stream"] = true }
        case .responses:
            throw ChatFailure("还不支持 Responses 接口")
        }
        var request = URLRequest(url: endpoint.url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if stream { request.setValue("text/event-stream", forHTTPHeaderField: "Accept") }
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    /// The answer's text, or a failure that says what went wrong. Reads OpenAI's
    /// `{"error":{"message":…}}` and gateways' `{"code":…,"message":…}` alike.
    public static func parseReply(_ data: Data, status: Int, api: ChatAPI) throws -> String {
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard (200..<300).contains(status) else {
            let reason = object.flatMap(serverMessage).map { "：\($0.prefix(200))" } ?? ""
            throw ChatFailure(describe(status: status) + reason)
        }
        guard let object else { throw ChatFailure("返回的不是 JSON，检查接口地址") }
        if let message = serverMessage(object), object["choices"] == nil {
            throw ChatFailure(message)
        }
        let message = (object["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any]
        let text = content(message?["content"]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw ChatFailure("模型没有返回内容") }
        return text
    }

    /// A string, or a list of parts like `[{"type":"text","text":…}]`.
    private static func content(_ value: Any?) -> String {
        if let text = value as? String { return text }
        let parts = value as? [[String: Any]] ?? []
        return parts.compactMap { $0["text"] as? String }.joined()
    }

    static func serverMessage(_ object: [String: Any]) -> String? {
        if let error = object["error"] as? [String: Any], let message = error["message"] as? String { return message }
        if let error = object["error"] as? String { return error }
        guard let message = object["message"] as? String else { return nil }
        return object["code"].map { "\(message)（\($0)）" } ?? message
    }

    static func describe(status: Int) -> String {
        switch status {
        case 401: "API Key 无效"
        case 403: "没有权限"
        case 404: "接口地址或模型不对"
        case 429: "请求太频繁或额度用完"
        case 500...: "服务端出错（HTTP \(status)）"
        default: "HTTP \(status)"
        }
    }
}

/// A streamed Chat Completions answer, one server-sent event line at a time.
public enum ChatStream {
    public enum Piece: Equatable, Sendable {
        case text(String)
        case done
    }

    /// What one line carries: a piece of the answer, the end, or nil for anything else
    /// (comments, empty lines, role-only deltas). An error the server streams throws.
    public static func piece(_ line: String) throws -> Piece? {
        guard line.hasPrefix("data:") else { return nil }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]" { return .done }
        guard let object = (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) as? [String: Any] else { return nil }
        if object["choices"] == nil, let message = ChatRequest.serverMessage(object) { throw ChatFailure(message) }
        let delta = (object["choices"] as? [[String: Any]])?.first?["delta"] as? [String: Any]
        guard let text = delta?["content"] as? String, !text.isEmpty else { return nil }
        return .text(text)
    }
}

/// Recent exchanges of each chat, so a follow-up question keeps its context. Only in
/// memory: a restart or a long silence starts over.
public struct ChatMemory: Sendable {
    /// Question-and-answer pairs kept per chat; 0 keeps none. A smaller number applies to
    /// what is already kept.
    public var rounds: Int
    /// A chat silent this long is forgotten.
    public var idle: TimeInterval
    private var chats: [String: Entry] = [:]

    private struct Entry: Sendable {
        var turns: [ChatTurn]
        var at: Date
        var label: String
    }

    /// One chat's context, as Settings shows it.
    public struct Remembered: Equatable, Sendable, Identifiable {
        /// The chat's id.
        public let id: String
        /// Where and who, such as `群聊 · 测试群 · 张三`.
        public let label: String
        public let turns: [ChatTurn]
        public let at: Date
    }

    public init(rounds: Int = 10, idle: TimeInterval = 30 * 60) {
        self.rounds = rounds
        self.idle = idle
    }

    public mutating func history(for chat: String, at now: Date = Date()) -> [ChatTurn] {
        forgetIdle(at: now)
        return kept(chats[chat]?.turns ?? [])
    }

    public mutating func record(question: String, answer: String, in chat: String, label: String = "", at now: Date = Date()) {
        forgetIdle(at: now)
        let turns = kept((chats[chat]?.turns ?? []) + [ChatTurn(.user, question), ChatTurn(.assistant, answer)])
        chats[chat] = turns.isEmpty ? nil : Entry(turns: turns, at: now, label: label)
    }

    /// The chats still remembered, the latest first.
    public func snapshot(at now: Date = Date()) -> [Remembered] {
        chats.filter { now.timeIntervalSince($0.value.at) < idle }
            .map { Remembered(id: $0.key, label: $0.value.label, turns: kept($0.value.turns), at: $0.value.at) }
            .filter { !$0.turns.isEmpty }
            .sorted { $0.at > $1.at }
    }

    public mutating func forget(_ chat: String) {
        chats[chat] = nil
    }

    public mutating func forgetAll() {
        chats = [:]
    }

    private func kept(_ turns: [ChatTurn]) -> [ChatTurn] {
        Array(turns.suffix(max(rounds, 0) * 2))
    }

    private mutating func forgetIdle(at now: Date) {
        chats = chats.filter { now.timeIntervalSince($0.value.at) < idle }
    }
}

/// What small talk says to the model and how the answer looks in Feishu.
public enum RemoteChat {
    /// Who the bot is and how it talks: the part of the prompt Settings lets the user rewrite.
    public static func defaultPersona(name: String) -> String {
        "你是\(name)的飞书机器人，在私聊和工作群里陪同事闲聊、回答一般问题。用简体中文，回答简短直接，一般不超过五句。"
    }

    /// What the model can and cannot do, always sent after the persona: a persona must not
    /// lead it to promise what the bot cannot do.
    public static let rules = """
        你没有任何工具，看不到这台 Mac 上的会话、代码和文件，也不能执行任何操作，不要答应去做这些事。\
        这台 Mac 上有哪些会话、在做什么，你不知道，也不透露、不猜测，有人问就说这是私密信息。\
        要审查代码时，请他直接发 GitLab MR 链接；想提需求时，请他发「提需求 」加上需求内容。
        """

    /// The persona, or the default one when it is blank, then the rules.
    public static func systemPrompt(persona: String? = nil, name: String) -> String {
        let trimmed = persona?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return (trimmed.isEmpty ? defaultPersona(name: name) : trimmed) + "\n\n" + rules
    }

    /// What 测试连接 asks.
    public static let testQuestion = "用一句话回复：连通测试"

    /// Feishu card markdown has no headings: they become bold lines. Very long answers are cut.
    public static func cardText(_ text: String, limit: Int = 6000) -> String {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            let trimmed = line.drop(while: { $0 == " " })
            let hashes = trimmed.prefix(while: { $0 == "#" })
            guard (1...6).contains(hashes.count), trimmed.dropFirst(hashes.count).first == " " else { return String(line) }
            let title = trimmed.dropFirst(hashes.count).trimmingCharacters(in: .whitespaces)
            return title.isEmpty ? "" : "**\(title)**"
        }
        let joined = lines.joined(separator: "\n")
        guard joined.count > limit else { return joined }
        return String(joined.prefix(limit)) + "\n\n……太长，后面的省略了"
    }

    public static func card(_ answer: String) -> FeishuCard {
        FeishuCard(title: "", tone: .grey, blocks: [cardText(answer)])
    }

    public static func failureCard(_ reason: String) -> FeishuCard {
        FeishuCard(title: "", tone: .grey, blocks: ["没能回答：\(reason)"],
                   note: "指令照常可用，发 /agent help 查看")
    }

    /// The same, as the text of a streaming card, which has a single block.
    public static func failureText(_ reason: String) -> String {
        "没能回答：\(reason)\n\n<font color='grey'>指令照常可用，发 /agent help 查看</font>"
    }
}
