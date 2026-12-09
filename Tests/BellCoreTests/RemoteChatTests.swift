import Foundation
import Testing
@testable import BellCore

struct ChatEndpointTests {
    @Test(arguments: [
        "https://api.example.com/v1",
        " https://api.example.com/v1/ ",
        "https://api.example.com/v1/chat/completions",
        "https://api.example.com/v1/Chat/Completions/",
        "https://api.example.com/v1/responses",
    ])
    func keepsTheBaseUpToTheVersion(_ address: String) throws {
        let endpoint = try #require(ChatEndpoint(api: .chatCompletions, address: address, model: "m"))
        #expect(endpoint.baseURL.absoluteString == "https://api.example.com/v1")
        #expect(endpoint.url.absoluteString == "https://api.example.com/v1/chat/completions")
    }

    @Test func theTypeChoosesThePath() throws {
        let endpoint = try #require(ChatEndpoint(api: .responses, address: "http://localhost:8080/api/v1", model: "m"))
        #expect(endpoint.url.absoluteString == "http://localhost:8080/api/v1/responses")
    }

    @Test(arguments: ["", "api.example.com/v1", "ftp://api.example.com/v1", "https://", "https://api.example.com/v1?x=1"])
    func rejectsAddressesThatAreNotHTTP(_ address: String) {
        #expect(ChatEndpoint(api: .chatCompletions, address: address, model: "m") == nil)
    }

    @Test func needsAModel() {
        #expect(ChatEndpoint(api: .chatCompletions, address: "https://api.example.com/v1", model: "  ") == nil)
        #expect(ChatEndpoint(api: .chatCompletions, address: "https://api.example.com/v1", model: " m ")?.model == "m")
    }

    @Test func onlyChatCompletionsIsSupported() {
        #expect(ChatAPI.allCases.filter(\.isSupported) == [.chatCompletions])
    }
}

struct ChatRequestTests {
    let endpoint = ChatEndpoint(api: .chatCompletions, address: "https://api.example.com/v1", model: "demo-model")!

    @Test func chatCompletionsBody() throws {
        let request = try ChatRequest.make(endpoint, key: "sk-test", system: "be brief",
                                           turns: [ChatTurn(.user, "hi"), ChatTurn(.assistant, "hello"), ChatTurn(.user, "again")])
        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString == "https://api.example.com/v1/chat/completions")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(request.timeoutInterval == ChatRequest.timeout)
        let body = try #require(try JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any])
        #expect(body["model"] as? String == "demo-model")
        let messages = try #require(body["messages"] as? [[String: String]])
        #expect(messages == [
            ["role": "system", "content": "be brief"],
            ["role": "user", "content": "hi"],
            ["role": "assistant", "content": "hello"],
            ["role": "user", "content": "again"],
        ])
    }

    @Test func responsesIsNotSentYet() throws {
        let responses = try #require(ChatEndpoint(api: .responses, address: "https://api.example.com/v1", model: "m"))
        #expect(throws: ChatFailure.self) { try ChatRequest.make(responses, key: "k", system: nil, turns: []) }
    }

    @Test func readsTheAnswer() throws {
        let data = Data(#"{"choices":[{"index":0,"message":{"role":"assistant","content":"  你好，我是助手。\n"}}]}"#.utf8)
        #expect(try ChatRequest.parseReply(data, status: 200, api: .chatCompletions) == "你好，我是助手。")
    }

    @Test func readsAnAnswerInParts() throws {
        let data = Data(#"{"choices":[{"message":{"content":[{"type":"text","text":"一"},{"type":"text","text":"二"}]}}]}"#.utf8)
        #expect(try ChatRequest.parseReply(data, status: 200, api: .chatCompletions) == "一二")
    }

    @Test func emptyAnswerFails() {
        let data = Data(#"{"choices":[{"message":{"content":""}}]}"#.utf8)
        #expect(throws: ChatFailure("模型没有返回内容")) { try ChatRequest.parseReply(data, status: 200, api: .chatCompletions) }
    }

    @Test func gatewayErrorKeepsItsMessageAndCode() {
        let data = Data(#"{"trace_id":"t","code":1304,"message":"API key not exist"}"#.utf8)
        #expect(throws: ChatFailure("API Key 无效：API key not exist（1304）")) {
            try ChatRequest.parseReply(data, status: 401, api: .chatCompletions)
        }
    }

    @Test func openAIErrorKeepsItsMessage() {
        let data = Data(#"{"error":{"message":"The model does not exist","type":"invalid_request_error"}}"#.utf8)
        #expect(throws: ChatFailure("接口地址或模型不对：The model does not exist")) {
            try ChatRequest.parseReply(data, status: 404, api: .chatCompletions)
        }
    }

    @Test func errorInsideA200() {
        let data = Data(#"{"code":500,"message":"upstream busy"}"#.utf8)
        #expect(throws: ChatFailure("upstream busy（500）")) { try ChatRequest.parseReply(data, status: 200, api: .chatCompletions) }
    }

    @Test func notJSON() {
        #expect(throws: ChatFailure("返回的不是 JSON，检查接口地址")) {
            try ChatRequest.parseReply(Data("<html>".utf8), status: 200, api: .chatCompletions)
        }
        #expect(throws: ChatFailure("服务端出错（HTTP 502）")) {
            try ChatRequest.parseReply(Data("<html>".utf8), status: 502, api: .chatCompletions)
        }
    }
}

struct ChatMemoryTests {
    let start = Date(timeIntervalSince1970: 1_000_000)

    @Test func keepsEachChatApart() {
        var memory = ChatMemory()
        memory.record(question: "q1", answer: "a1", in: "chat-a", at: start)
        #expect(memory.history(for: "chat-a", at: start) == [ChatTurn(.user, "q1"), ChatTurn(.assistant, "a1")])
        #expect(memory.history(for: "chat-b", at: start).isEmpty)
    }

    @Test func keepsTheLastRounds() {
        var memory = ChatMemory(rounds: 2)
        for index in 1...3 {
            memory.record(question: "q\(index)", answer: "a\(index)", in: "c", at: start)
        }
        #expect(memory.history(for: "c", at: start).map(\.text) == ["q2", "a2", "q3", "a3"])
    }

    @Test func fewerRoundsApplyAtOnce() {
        var memory = ChatMemory(rounds: 3)
        for index in 1...3 {
            memory.record(question: "q\(index)", answer: "a\(index)", in: "c", at: start)
        }
        memory.rounds = 1
        #expect(memory.history(for: "c", at: start).map(\.text) == ["q3", "a3"])
        memory.rounds = 0
        #expect(memory.history(for: "c", at: start).isEmpty)
    }

    @Test func showsWhatEachChatRemembers() {
        var memory = ChatMemory(idle: 60)
        memory.record(question: "q1", answer: "a1", in: "old", label: "群聊 · 测试群", at: start)
        memory.record(question: "q2", answer: "a2", in: "new", label: "私聊 · 张三", at: start.addingTimeInterval(30))
        let shown = memory.snapshot(at: start.addingTimeInterval(40))
        #expect(shown.map(\.id) == ["new", "old"])
        #expect(shown[0].label == "私聊 · 张三" && shown[0].turns.count == 2)
        // Past the idle time a chat is no longer listed.
        #expect(memory.snapshot(at: start.addingTimeInterval(80)).map(\.id) == ["new"])
    }

    @Test func forgetsOnRequest() {
        var memory = ChatMemory()
        memory.record(question: "q", answer: "a", in: "a", at: start)
        memory.record(question: "q", answer: "a", in: "b", at: start)
        memory.forget("a")
        #expect(memory.snapshot(at: start).map(\.id) == ["b"])
        memory.forgetAll()
        #expect(memory.snapshot(at: start).isEmpty)
    }

    @Test func forgetsASilentChat() {
        var memory = ChatMemory(idle: 60)
        memory.record(question: "q", answer: "a", in: "c", at: start)
        #expect(memory.history(for: "c", at: start.addingTimeInterval(59)).count == 2)
        #expect(memory.history(for: "c", at: start.addingTimeInterval(60)).isEmpty)
    }
}

struct RemoteChatTests {
    @Test func headingsBecomeBold() {
        let text = "# 标题\n正文 #不是标题\n  ### 小节 \n####### 太多\n#"
        #expect(RemoteChat.cardText(text) == "**标题**\n正文 #不是标题\n**小节**\n####### 太多\n#")
    }

    @Test func longAnswersAreCut() {
        let text = RemoteChat.cardText(String(repeating: "字", count: 20), limit: 10)
        #expect(text.hasPrefix(String(repeating: "字", count: 10) + "\n\n"))
        #expect(text.hasSuffix("省略了"))
    }

    @Test func answerCardHasNoHeader() throws {
        let card = RemoteChat.card("你好")
        #expect(card.json["header"] == nil)
        #expect(FeishuCard(title: "有标题", tone: .blue, blocks: []).json["header"] != nil)
    }

    @Test func promptNamesTheBotAndTheCommands() {
        let prompt = RemoteChat.systemPrompt(name: "小助手")
        #expect(prompt.contains("小助手"))
        #expect(prompt.contains("/agent list"))
        #expect(prompt.contains("提需求"))
    }

    @Test func aPersonaReplacesOnlyThePersona() {
        let prompt = RemoteChat.systemPrompt(persona: "你是一只猫，说话带喵。", name: "小助手")
        #expect(prompt.hasPrefix("你是一只猫，说话带喵。"))
        #expect(!prompt.contains("小助手"))
        #expect(prompt.hasSuffix(RemoteChat.rules))
        #expect(RemoteChat.systemPrompt(persona: "  \n", name: "小助手") == RemoteChat.systemPrompt(name: "小助手"))
    }
}
