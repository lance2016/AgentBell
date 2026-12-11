import BellCore
import BellSupport
import BellUI
import Foundation
import KeyVaultStore
import Observation

/// Small talk for the Feishu bot: a message that is neither a command nor an MR link goes
/// to an OpenAI-compatible model the user configured. The model gets the chat's own recent
/// turns and the tools the asker may use (`RemoteChatTool`), nothing else from this Mac.
@MainActor
@Observable
final class FeishuChat {
    enum Key {
        static let enabled = "feishu.chat.enabled"
        /// `ChatAPI.rawValue`.
        static let api = "feishu.chat.api"
        /// The base address up to the version, such as `https://api.example.com/v1`.
        static let address = "feishu.chat.address"
        static let model = "feishu.chat.model"
        /// Who the bot is, in the user's words; empty means the default persona.
        static let persona = "feishu.chat.persona"
        /// The other rewritten prompts, one key each: `feishu.chat.prompt.rules` and so on.
        static func prompt(_ prompt: ChatPrompt) -> String {
            prompt == .persona ? persona : "feishu.chat.prompt.\(prompt.rawValue)"
        }
        /// Question-and-answer pairs kept per chat.
        static let rounds = "feishu.chat.rounds"
        /// Minutes of silence after which a chat's context is dropped.
        static let idleMinutes = "feishu.chat.idleMinutes"
    }

    static let defaultRounds = 10
    static let defaultIdleMinutes = 30
    static let roundChoices = [0, 3, 5, 10, 20]
    static let idleChoices = [10, 30, 60, 120]

    /// What 测试连接 found.
    struct TestResult: Equatable {
        let ok: Bool
        let title: String
        let detail: String
    }

    private(set) var api: ChatAPI
    private(set) var address: String
    private(set) var model: String
    private(set) var hasKey = false
    /// Every prompt the model gets, with what the user rewrote.
    private(set) var prompts: ChatPrompts

    /// Each chat's recent turns; Settings shows and clears them.
    private(set) var memory: ChatMemory
    @ObservationIgnored private let log = AppLog("feishu")
    @ObservationIgnored private let keyStore = KeychainBackend(
        service: "\(Bundle.main.bundleIdentifier ?? "lumo").feishu.chat",
        label: "\(AppBrand.displayName) · 飞书闲聊 API Key"
    )
    /// No cache, no cookies: nothing a model answers is kept on disk.
    @ObservationIgnored private let session = URLSession(configuration: .ephemeral)

    init() {
        let defaults = UserDefaults.standard
        api = defaults.string(forKey: Key.api).flatMap(ChatAPI.init(rawValue:)) ?? .chatCompletions
        address = defaults.string(forKey: Key.address) ?? ""
        model = defaults.string(forKey: Key.model) ?? ""
        prompts = ChatPrompts(name: AppBrand.displayName, custom: Dictionary(uniqueKeysWithValues: ChatPrompt.allCases.compactMap { prompt in
            defaults.string(forKey: Key.prompt(prompt)).map { (prompt, $0) }
        }))
        let rounds = defaults.object(forKey: Key.rounds) as? Int ?? Self.defaultRounds
        let idle = defaults.object(forKey: Key.idleMinutes) as? Int ?? Self.defaultIdleMinutes
        memory = ChatMemory(rounds: rounds, idle: TimeInterval(idle * 60))
    }

    /// The whole system prompt the model gets: the persona, then the rules, then what the
    /// tools are for and the time.
    func systemPrompt(offer: ChatOffer = ChatOffer(tools: [])) -> String {
        RemoteChat.systemPrompt(prompts, offer: offer)
    }
    var rounds: Int { memory.rounds }
    var idleMinutes: Int { Int(memory.idle / 60) }

    /// Saves rewritten prompts; the others keep what they had. A prompt left as its
    /// default, or blank, is not stored, so a later default reaches it.
    func savePrompts(_ texts: [ChatPrompt: String]) {
        let defaults = UserDefaults.standard
        var custom = prompts.custom
        for (prompt, text) in texts {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed == prompt.defaultText(name: prompts.name) {
                custom[prompt] = nil
                defaults.removeObject(forKey: Key.prompt(prompt))
            } else {
                custom[prompt] = trimmed
                defaults.set(trimmed, forKey: Key.prompt(prompt))
            }
        }
        prompts = ChatPrompts(name: prompts.name, custom: custom)
        log.info("chat prompts saved: \(custom.count) custom")
    }

    /// How much each chat remembers. A smaller number of rounds applies to what is kept already.
    func saveMemory(rounds: Int, idleMinutes: Int) {
        memory.rounds = rounds
        memory.idle = TimeInterval(idleMinutes * 60)
        UserDefaults.standard.set(rounds, forKey: Key.rounds)
        UserDefaults.standard.set(idleMinutes, forKey: Key.idleMinutes)
        log.info("chat memory saved: \(rounds) rounds, \(idleMinutes) min")
    }

    func forget(_ chat: String) {
        memory.forget(chat)
    }

    func forgetAll() {
        memory.forgetAll()
    }

    func start() {
        hasKey = (try? keyStore.load()).flatMap { $0 } != nil
    }

    var isEnabled: Bool { UserDefaults.standard.bool(forKey: Key.enabled) }
    var endpoint: ChatEndpoint? { ChatEndpoint(api: api, address: address, model: model) }
    var isConfigured: Bool { endpoint != nil && hasKey && api.isSupported }
    /// Plain text goes to the model only when this is true; otherwise it gets the help card.
    var isActive: Bool { isEnabled && isConfigured }

    /// Saves the endpoint; the key goes to its own Keychain item, and an empty key keeps the
    /// saved one. The chats' context is dropped, since it came from another model.
    func save(_ endpoint: ChatEndpoint, key: String) throws {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty {
            try keyStore.save(Data(key.utf8))
            hasKey = true
        }
        api = endpoint.api
        address = endpoint.baseURL.absoluteString
        model = endpoint.model
        let defaults = UserDefaults.standard
        defaults.set(api.rawValue, forKey: Key.api)
        defaults.set(address, forKey: Key.address)
        defaults.set(model, forKey: Key.model)
        memory.forgetAll()
        log.info("chat endpoint saved: \(api.rawValue) \(endpoint.baseURL.host ?? "") model \(model)")
    }

    /// What a tool did with the model's call.
    enum ToolResult {
        /// Goes back to the model, which carries on.
        case reply(String)
        /// The tool answered the person itself, so small talk stops here. The note is
        /// remembered as the answer, for the next question's context.
        case done(String)
    }

    enum Outcome: Equatable {
        case answer(String)
        /// A tool answered instead; the note says what it did.
        case handled(String)
    }

    /// Rounds of tool calls one answer may take; then the model has to answer in words.
    static let toolRounds = 2

    /// The model's answer to one message, with the chat's recent turns as context. Each
    /// request is streamed: `onText` gets the whole text so far each time it grows. With
    /// tools, the model may ask for them first; `run` carries each call out. The chat starts
    /// over when `asker` was offered something else last time.
    func converse(_ text: String, in chat: String, label: String, asker: String, offer: ChatOffer, projects: [QuestionProject] = [],
                  run: (ChatToolCall) async -> ToolResult, onText: (String) -> Void) async throws -> Outcome {
        guard let endpoint, let key = savedKey() else { throw ChatFailure("还没配置模型接口") }
        let started = Date()
        let tools = offer.tools
        let system = systemPrompt(offer: offer)
        var turns = memory.history(for: chat, asker: asker, offer: offer) + [ChatTurn(.user, text)]
        var calls = 0
        for round in 0...Self.toolRounds {
            let offered = round < Self.toolRounds ? tools.map { $0.spec(prompts, projects: projects) } : []
            var answer = try await stream(endpoint, key: key, system: system, turns: turns, tools: offered, onText: onText)
            guard !offered.isEmpty, !answer.toolCalls.isEmpty else {
                let reply = answer.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !reply.isEmpty else { throw ChatFailure("模型没有返回内容") }
                memory.record(question: text, answer: reply, in: chat, label: label, asker: asker, offer: offer)
                log.info("chat answered in \(Int(Date().timeIntervalSince(started) * 1000)) ms, \(reply.count) characters, \(calls) tool calls")
                return .answer(reply)
            }
            // Every call needs an id for its result to point at.
            for index in answer.toolCalls.indices where answer.toolCalls[index].id.isEmpty {
                answer.toolCalls[index].id = "call_\(round)_\(index)"
            }
            turns.append(.calling(answer))
            for call in answer.toolCalls {
                calls += 1
                switch await run(call) {
                case .reply(let result):
                    turns.append(.result(of: call, result))
                case .done(let note):
                    memory.record(question: text, answer: note, in: chat, label: label, asker: asker, offer: offer)
                    log.info("chat handed to \(call.name) after \(Int(Date().timeIntervalSince(started) * 1000)) ms")
                    return .handled(note)
                }
            }
        }
        throw ChatFailure("模型没有给出回答")
    }

    /// One request, streamed when the gateway does; a gateway that answers in one piece, or
    /// with an error, is read as a whole.
    private func stream(_ endpoint: ChatEndpoint, key: String, system: String, turns: [ChatTurn], tools: [ChatTool],
                        onText: (String) -> Void) async throws -> ChatAnswer {
        let request = try ChatRequest.make(endpoint, key: key, system: system, turns: turns, tools: tools, stream: true)
        do {
            let (bytes, response) = try await session.bytes(for: request)
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 0
            guard (200..<300).contains(status), http?.value(forHTTPHeaderField: "Content-Type")?.contains("event-stream") == true else {
                var data = Data()
                for try await byte in bytes { data.append(byte) }
                let answer = try ChatRequest.parseAnswer(data, status: status, api: endpoint.api)
                if !answer.text.isEmpty { onText(answer.text) }
                return answer
            }
            var reader = ChatStream()
            for try await line in bytes.lines {
                let shown = reader.answer.text
                if try reader.read(line) { break }
                if reader.answer.text != shown { onText(reader.answer.text) }
            }
            guard !reader.answer.text.isEmpty || !reader.answer.toolCalls.isEmpty else { throw ChatFailure("模型没有返回内容") }
            return reader.answer
        } catch let error as URLError {
            throw ChatFailure(Self.describe(error))
        }
    }

    /// One short question to values the editor has not saved yet. An empty key means the
    /// saved one.
    func test(_ endpoint: ChatEndpoint, key: String) async -> TestResult {
        let typed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let key = typed.isEmpty ? savedKey() : typed else {
            return TestResult(ok: false, title: "没连通", detail: "还没填写 API Key")
        }
        let started = Date()
        do {
            let reply = try await send(endpoint, key: key, system: systemPrompt(),
                                       turns: [ChatTurn(.user, RemoteChat.testQuestion)])
            let seconds = Date().timeIntervalSince(started).formatted(.number.precision(.fractionLength(1)))
            let excerpt = reply.replacingOccurrences(of: "\n", with: " ")
            return TestResult(ok: true, title: "已连通 · \(seconds) 秒",
                              detail: "回复：\(excerpt.count > 60 ? String(excerpt.prefix(60)) + "…" : excerpt)")
        } catch {
            return TestResult(ok: false, title: "没连通", detail: Self.describe(error))
        }
    }

    /// One question with its own instructions and no chat context, such as tidying a
    /// requirement. Works whether small talk is switched on or not, once configured.
    func complete(system: String, question: String) async throws -> String {
        guard isConfigured, let endpoint, let key = savedKey() else { throw ChatFailure("还没配置模型接口") }
        return try await send(endpoint, key: key, system: system, turns: [ChatTurn(.user, question)])
    }

    private func savedKey() -> String? {
        (try? keyStore.load()).flatMap { $0 }.flatMap { String(data: $0, encoding: .utf8) }
    }

    private func send(_ endpoint: ChatEndpoint, key: String, system: String, turns: [ChatTurn]) async throws -> String {
        let request = try ChatRequest.make(endpoint, key: key, system: system, turns: turns)
        do {
            let (data, response) = try await session.data(for: request)
            return try ChatRequest.parseReply(data, status: (response as? HTTPURLResponse)?.statusCode ?? 0, api: endpoint.api)
        } catch let error as URLError {
            throw ChatFailure(Self.describe(error))
        }
    }

    static func describe(_ error: Error) -> String {
        if let failure = error as? ChatFailure { return failure.message }
        if let error = error as? URLError { return describe(error) }
        return error.localizedDescription
    }

    private static func describe(_ error: URLError) -> String {
        switch error.code {
        case .notConnectedToInternet, .networkConnectionLost: "网络不可用"
        case .timedOut: "模型接口超时"
        case .cannotFindHost, .dnsLookupFailed: "找不到接口的服务器"
        case .cannotConnectToHost: "连不上接口的服务器"
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate: "HTTPS 证书或握手出错"
        case .cancelled: "已取消"
        default: "网络错误（\(error.code.rawValue)）"
        }
    }
}
