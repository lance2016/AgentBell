import Foundation
import Testing
@testable import BellCore

struct CardStreamTests {
    private func body(_ request: URLRequest) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
    }

    @Test func aStreamingCardMarksItsTextAndTurnsStreamingOn() throws {
        let card = FeishuCard(title: "", tone: .grey, blocks: ["正在想…"], streamingElement: "answer")
        let config = try #require(card.json["config"] as? [String: Any])
        #expect(config["streaming_mode"] as? Bool == true)
        let elements = try #require((card.json["body"] as? [String: Any])?["elements"] as? [[String: Any]])
        #expect(elements.first?["element_id"] as? String == "answer")
        // An ordinary card does not stream.
        let plain = try #require(FeishuCard(title: "", tone: .grey, blocks: ["x"]).json["config"] as? [String: Any])
        #expect(plain["streaming_mode"] == nil)
    }

    @Test func createsACardEntity() throws {
        let card = FeishuCard(title: "", tone: .grey, blocks: ["x"], streamingElement: "answer")
        let request = FeishuAPI.createCardRequest(card, token: "t")
        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString == "https://open.feishu.cn/open-apis/cardkit/v1/cards")
        let object = try body(request)
        #expect(object["type"] as? String == "card_json")
        let data = try #require((object["data"] as? String).map { Data($0.utf8) })
        let parsed = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(parsed["schema"] as? String == "2.0")
        #expect(try FeishuAPI.parseCardID(Data(#"{"code":0,"data":{"card_id":"c1"}}"#.utf8), status: 200) == "c1")
    }

    @Test func aCardEntityIsSentByItsID() throws {
        let content = FeishuAPI.Content.cardEntity("c1")
        #expect(content.messageType == "interactive")
        let object = try #require(try JSONSerialization.jsonObject(with: Data(content.serialized.utf8)) as? [String: Any])
        #expect(object["type"] as? String == "card")
        #expect((object["data"] as? [String: Any])?["card_id"] as? String == "c1")
    }

    @Test func updatesTextWithASequence() throws {
        let request = FeishuAPI.elementContentRequest(card: "c1", element: "answer", content: "你好", sequence: 3,
                                                      uuid: "u", token: "t")
        #expect(request.httpMethod == "PUT")
        #expect(request.url?.absoluteString == "https://open.feishu.cn/open-apis/cardkit/v1/cards/c1/elements/answer/content")
        let object = try body(request)
        #expect(object["content"] as? String == "你好")
        #expect(object["sequence"] as? Int == 3)
    }

    @Test func stopsStreaming() throws {
        let request = FeishuAPI.stopStreamingRequest(card: "c1", summary: "你好", sequence: 9, uuid: "u", token: "t")
        #expect(request.httpMethod == "PATCH")
        #expect(request.url?.absoluteString == "https://open.feishu.cn/open-apis/cardkit/v1/cards/c1/settings")
        let object = try body(request)
        #expect(object["sequence"] as? Int == 9)
        let settings = try #require((object["settings"] as? String).map { Data($0.utf8) })
        let parsed = try #require(try JSONSerialization.jsonObject(with: settings) as? [String: Any])
        let config = try #require(parsed["config"] as? [String: Any])
        #expect(config["streaming_mode"] as? Bool == false)
        #expect((config["summary"] as? [String: Any])?["content"] as? String == "你好")
    }

    @Test func asksForAStream() throws {
        let endpoint = try #require(ChatEndpoint(api: .chatCompletions, address: "https://api.example.com/v1", model: "m"))
        let request = try ChatRequest.make(endpoint, key: "k", system: nil, turns: [ChatTurn(.user, "hi")], stream: true)
        #expect(try body(request)["stream"] as? Bool == true)
        let plain = try ChatRequest.make(endpoint, key: "k", system: nil, turns: [ChatTurn(.user, "hi")])
        #expect(try body(plain)["stream"] == nil)
    }

    @Test func readsServerSentEvents() throws {
        #expect(try ChatStream.piece(#"data: {"choices":[{"delta":{"content":"你"}}]}"#) == .text("你"))
        #expect(try ChatStream.piece(#"data: {"choices":[{"delta":{"role":"assistant"}}]}"#) == nil)
        #expect(try ChatStream.piece("data: [DONE]") == .done)
        #expect(try ChatStream.piece(": keep-alive") == nil)
        #expect(try ChatStream.piece("") == nil)
        #expect(try ChatStream.piece("event: message") == nil)
        #expect(throws: ChatFailure.self) { try ChatStream.piece(#"data: {"error":{"message":"quota"}}"#) }
    }
}
