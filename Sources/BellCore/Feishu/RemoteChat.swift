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

/// One side of an exchange, kept for the next question's context. Within one answer it can
/// also be the model asking for tools, or a tool's result.
public struct ChatTurn: Equatable, Sendable {
    public enum Role: String, Sendable {
        case user, assistant, tool
    }

    public let role: Role
    public let text: String
    /// An assistant turn asking for tools.
    public var toolCalls: [ChatToolCall] = []
    /// A tool turn: the call it answers.
    public var toolCallID: String?
    /// A thinking model's reasoning in a turn that asked for tools: some models want it back.
    public var reasoning: String?

    public init(_ role: Role, _ text: String) {
        self.role = role
        self.text = text
    }

    /// The model's turn that asked for tools, as it goes back to the model.
    public static func calling(_ answer: ChatAnswer) -> ChatTurn {
        var turn = ChatTurn(.assistant, answer.text)
        turn.toolCalls = answer.toolCalls
        turn.reasoning = answer.reasoning.isEmpty ? nil : answer.reasoning
        return turn
    }

    public static func result(of call: ChatToolCall, _ text: String) -> ChatTurn {
        var turn = ChatTurn(.tool, text)
        turn.toolCallID = call.id
        return turn
    }

    /// As a Chat Completions message.
    var message: [String: Any] {
        // A turn that only asks for tools has null content, as OpenAI sends it.
        var message: [String: Any] = ["role": role.rawValue, "content": text.isEmpty && !toolCalls.isEmpty ? NSNull() : text]
        if let toolCallID { message["tool_call_id"] = toolCallID }
        if !toolCalls.isEmpty {
            message["tool_calls"] = toolCalls.map { call in
                ["id": call.id, "type": "function", "function": ["name": call.name, "arguments": call.arguments]]
            }
        }
        if let reasoning { message["reasoning_content"] = reasoning }
        return message
    }
}

/// A function the model may call. `parameters` is a JSON Schema object, as JSON text.
public struct ChatTool: Equatable, Sendable {
    public let name: String
    public let description: String
    public let parameters: String

    public init(name: String, description: String, parameters: String) {
        self.name = name
        self.description = description
        self.parameters = parameters
    }

    var json: [String: Any] {
        let schema = (try? JSONSerialization.jsonObject(with: Data(parameters.utf8))) ?? [String: Any]()
        return ["type": "function", "function": ["name": name, "description": description, "parameters": schema]]
    }
}

/// The model asking for one tool: `arguments` is its JSON text, as the model wrote it.
public struct ChatToolCall: Equatable, Sendable {
    public var id: String
    public var name: String
    public var arguments: String

    public init(id: String, name: String, arguments: String) {
        self.id = id
        self.name = name
        self.arguments = arguments
    }
}

/// What one request got back: text, tool calls, or both.
public struct ChatAnswer: Equatable, Sendable {
    public var text = ""
    public var reasoning = ""
    public var toolCalls: [ChatToolCall] = []

    public init(text: String = "", reasoning: String = "", toolCalls: [ChatToolCall] = []) {
        self.text = text
        self.reasoning = reasoning
        self.toolCalls = toolCalls
    }
}

/// Why a model request gave no answer, in words for the log and the reply card.
public struct ChatFailure: Error, Equatable, Sendable {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }
}

/// Builds requests for a `ChatEndpoint` and reads their answers.
public enum ChatRequest {
    public static let timeout: TimeInterval = 60

    /// `stream` asks for server-sent events, read with `ChatStream`. `tools` are offered to
    /// the model, which may answer with calls to them instead of text.
    public static func make(_ endpoint: ChatEndpoint, key: String, system: String?, turns: [ChatTurn],
                            tools: [ChatTool] = [], stream: Bool = false) throws -> URLRequest {
        var body: [String: Any]
        switch endpoint.api {
        case .chatCompletions:
            let messages = (system.map { [["role": "system", "content": $0]] } ?? []) + turns.map(\.message)
            body = ["model": endpoint.model, "messages": messages]
            if !tools.isEmpty { body["tools"] = tools.map(\.json) }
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
        let answer = try parseAnswer(data, status: status, api: api)
        guard !answer.text.isEmpty else { throw ChatFailure("模型没有返回内容") }
        return answer.text
    }

    /// The whole answer: text, tool calls, or both. Fails only when there is neither.
    public static func parseAnswer(_ data: Data, status: Int, api: ChatAPI) throws -> ChatAnswer {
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
        let calls = (message?["tool_calls"] as? [[String: Any]] ?? []).compactMap { call -> ChatToolCall? in
            let function = call["function"] as? [String: Any]
            guard let name = function?["name"] as? String, !name.isEmpty else { return nil }
            return ChatToolCall(id: call["id"] as? String ?? "", name: name, arguments: function?["arguments"] as? String ?? "")
        }
        let answer = ChatAnswer(text: content(message?["content"]).trimmingCharacters(in: .whitespacesAndNewlines),
                                reasoning: message?["reasoning_content"] as? String ?? "", toolCalls: calls)
        guard !answer.text.isEmpty || !calls.isEmpty else { throw ChatFailure("模型没有返回内容") }
        return answer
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

/// A streamed Chat Completions answer, read one server-sent event line at a time: text,
/// reasoning and tool calls are put together as their pieces arrive.
public struct ChatStream: Sendable {
    public private(set) var answer = ChatAnswer()

    public init() {}

    /// Adds what one line carries; true at `[DONE]`. Comments, empty lines and role-only
    /// deltas add nothing. An error the server streams throws.
    public mutating func read(_ line: String) throws -> Bool {
        guard line.hasPrefix("data:") else { return false }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]" { return true }
        guard let object = (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) as? [String: Any] else { return false }
        if object["choices"] == nil, let message = ChatRequest.serverMessage(object) { throw ChatFailure(message) }
        guard let delta = (object["choices"] as? [[String: Any]])?.first?["delta"] as? [String: Any] else { return false }
        if let text = delta["content"] as? String { answer.text += text }
        if let reasoning = delta["reasoning_content"] as? String { answer.reasoning += reasoning }
        for piece in delta["tool_calls"] as? [[String: Any]] ?? [] {
            add(piece)
        }
        return false
    }

    /// A call's id and name come once, its arguments in pieces; `index` says which call.
    private mutating func add(_ piece: [String: Any]) {
        let index = piece["index"] as? Int ?? max(answer.toolCalls.count - 1, 0)
        while answer.toolCalls.count <= index {
            answer.toolCalls.append(ChatToolCall(id: "", name: "", arguments: ""))
        }
        let function = piece["function"] as? [String: Any]
        if let id = piece["id"] as? String, !id.isEmpty, answer.toolCalls[index].id.isEmpty { answer.toolCalls[index].id = id }
        if let name = function?["name"] as? String, !name.isEmpty, answer.toolCalls[index].name.isEmpty {
            answer.toolCalls[index].name = name
        }
        if let arguments = function?["arguments"] as? String { answer.toolCalls[index].arguments += arguments }
    }
}

/// Recent exchanges of each chat, so a follow-up question keeps its context. Only in
/// memory: a restart or a long silence starts over, and so does a change in what someone
/// is offered, so an earlier 「做不到」 does not outlive the setting that caused it.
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
        /// What each asker was offered last, by open_id.
        var offers: [String: ChatOffer] = [:]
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

    /// The chat's turns; none, and the chat forgotten, when `asker` was offered something
    /// else last time.
    public mutating func history(for chat: String, asker: String = "", offer: ChatOffer? = nil, at now: Date = Date()) -> [ChatTurn] {
        forgetIdle(at: now)
        if let offer, let seen = chats[chat]?.offers[asker], seen != offer { chats[chat] = nil }
        return kept(chats[chat]?.turns ?? [])
    }

    public mutating func record(question: String, answer: String, in chat: String, label: String = "",
                                asker: String = "", offer: ChatOffer? = nil, at now: Date = Date()) {
        forgetIdle(at: now)
        let turns = kept((chats[chat]?.turns ?? []) + [ChatTurn(.user, question), ChatTurn(.assistant, answer)])
        var offers = chats[chat]?.offers ?? [:]
        if let offer { offers[asker] = offer }
        chats[chat] = turns.isEmpty ? nil : Entry(turns: turns, at: now, label: label, offers: offers)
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
    /// What the model can and cannot do, always sent after the persona: a persona must not
    /// lead it to promise what the bot cannot do. Each tool offered adds when to use it; a
    /// tool held back may add what to do instead, and the offer's hints follow.
    public static func rules(_ prompts: ChatPrompts, tools: [RemoteChatTool] = []) -> String {
        rules(prompts, offer: ChatOffer(tools: tools))
    }

    public static func rules(_ prompts: ChatPrompts, offer: ChatOffer) -> String {
        let fallbacks = RemoteChatTool.allCases.filter { !offer.tools.contains($0) }.compactMap(\.fallbackPrompt)
        return (([.rules] + fallbacks + offer.hints + offer.tools.map(\.rulePrompt)).map(prompts.text) + offer.custom.map(\.rule))
            .joined(separator: "\n")
    }

    /// The persona, then the rules. With tools, also the time now, so the model can turn
    /// 今天 or 刚才 into times.
    public static func systemPrompt(_ prompts: ChatPrompts, tools: [RemoteChatTool] = [],
                                    now: Date = Date(), timeZone: TimeZone = .current) -> String {
        systemPrompt(prompts, offer: ChatOffer(tools: tools), now: now, timeZone: timeZone)
    }

    public static func systemPrompt(_ prompts: ChatPrompts, offer: ChatOffer,
                                    now: Date = Date(), timeZone: TimeZone = .current) -> String {
        let prompt = prompts.text(.persona) + "\n\n" + rules(prompts, offer: offer)
        return offer.isEmpty ? prompt : prompt + "\n" + clock(now, timeZone: timeZone)
    }

    /// `现在是 2026-12-09 星期三 15:04，时区 UTC+08:00。`
    static func clock(_ now: Date, timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd EEEE HH:mm"
        let date = formatter.string(from: now)
        formatter.dateFormat = "xxx"
        return "现在是 \(date)，时区 UTC\(formatter.string(from: now))。"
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
