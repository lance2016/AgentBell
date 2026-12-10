import Foundation
import Testing
@testable import BellCore

struct RemoteAccessTests {
    private static let request = AccessRequest(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
                                               openID: "ou_stranger", name: "测试小王", replyTo: "om_card",
                                               requestedAt: Date(timeIntervalSince1970: 1_800_000_000))

    @Test func buttonsBecomeAnActionRow() throws {
        let card = FeishuCard(title: "t", tone: .blue, blocks: ["b"], note: "n",
                              buttons: [.init("申请开通", style: .primary, value: ["action": "apply"])])
        let elements = try #require((card.json["body"] as? [String: Any])?["elements"] as? [[String: Any]])
        // Text, then the buttons, then the note.
        #expect(elements.map { $0["tag"] as? String } == ["markdown", "column_set", "markdown"])
        let column = try #require((elements[1]["columns"] as? [[String: Any]])?.first)
        let button = try #require((column["elements"] as? [[String: Any]])?.first)
        #expect(button["type"] as? String == "primary_filled")
        let behavior = try #require((button["behaviors"] as? [[String: Any]])?.first)
        #expect(behavior["type"] as? String == "callback")
        #expect(behavior["value"] as? [String: String] == ["action": "apply"])
        #expect((button["text"] as? [String: Any])?["content"] as? String == "申请开通")
    }

    @Test func aCardWithoutButtonsHasNoActionRow() throws {
        let body = try #require(FeishuCard(title: "t", tone: .blue, blocks: ["b"]).json["body"] as? [String: Any])
        let elements = try #require(body["elements"] as? [[String: Any]])
        #expect(!elements.contains { $0["tag"] as? String == "column_set" })
    }

    @Test func readsACardAction() throws {
        let payload = """
        {"schema":"2.0","header":{"event_id":"e1","event_type":"card.action.trigger","app_id":"cli_a"},
         "event":{"operator":{"open_id":"ou_admin"},"token":"c-1",
                  "action":{"tag":"button","value":{"action":"grant","request":"x","role":"tester"}},
                  "host":"im_message","context":{"open_message_id":"om_1","open_chat_id":"oc_1"}}}
        """
        let event = try FeishuEvent.parse(Data(payload.utf8), appID: "cli_a", botOpenID: nil)
        #expect(event == .cardAction(FeishuEvent.CardAction(operatorID: "ou_admin", messageID: "om_1", chatID: "oc_1",
                                                             value: ["action": "grant", "request": "x", "role": "tester"]),
                                     eventID: "e1"))
    }

    @Test func aCardActionForAnotherAppIsForeign() throws {
        let payload = #"{"schema":"2.0","header":{"event_id":"e1","event_type":"card.action.trigger","app_id":"cli_b"},"event":{}}"#
        #expect(try FeishuEvent.parse(Data(payload.utf8), appID: "cli_a", botOpenID: nil) == .foreignApp("cli_b"))
    }

    @Test func acknowledgementCarriesTheAnswerAsBase64() throws {
        let frame = FeishuFrame(seqID: 1, logID: 1, service: 1, method: 1, headers: [], payload: Data())
        let answer = Data(#"{"toast":{}}"#.utf8)
        let ack = frame.acknowledgement(handledIn: 3, data: answer)
        let body = try #require(try JSONSerialization.jsonObject(with: ack.payload!) as? [String: Any])
        #expect(body["code"] as? Int == 200)
        #expect((body["data"] as? String).flatMap { Data(base64Encoded: $0) } == answer)
    }

    @Test func cardAnswerHasToastAndReplacementCard() throws {
        let data = FeishuAPI.cardAnswer(toast: "已提交", kind: .success, card: FeishuCard(title: "t", tone: .green, blocks: []))
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let toast = try #require(object["toast"] as? [String: Any])
        #expect(toast["type"] as? String == "success" && toast["content"] as? String == "已提交")
        let card = try #require(object["card"] as? [String: Any])
        #expect(card["type"] as? String == "raw")
        #expect(card["data"] is [String: Any])
        let toastOnly = try #require(try JSONSerialization.jsonObject(with: FeishuAPI.cardAnswer(toast: "x", kind: .info, card: nil)) as? [String: Any])
        #expect(toastOnly["card"] == nil)
    }

    @Test func strangerCardOffersToApply() {
        let card = AccessCards.stranger(appName: "麦麦")
        #expect(card.buttons.map(\.value) == [["action": "apply"]])
        #expect(AccessAction.parse(card.buttons[0].value) == .apply)
    }

    @Test func approvalCardOffersEachRoleAndRefusal() {
        let card = AccessCards.approval(Self.request)
        let actions = card.buttons.map { AccessAction.parse($0.value) }
        #expect(actions == RemoteRole.allCases.map { .grant(Self.request.id, $0) } + [.deny(Self.request.id)])
        #expect(card.note?.contains("测试小王") == true)
        // Feishu draws the name and avatar itself, even when the contact lookup failed.
        #expect(card.blocks.joined().contains("<person id='ou_stranger'"))
    }

    @Test(arguments: [
        ["action": "grant", "request": "nope", "role": "tester"],
        ["action": "grant", "request": "00000000-0000-0000-0000-000000000001", "role": "boss"],
        ["action": "deny"],
        ["action": "rm"],
        [:],
    ])
    func unreadableActionsAreIgnored(_ value: [String: String]) {
        #expect(AccessAction.parse(value) == nil)
    }

    @Test func decidedCardsHaveNoButtons() {
        #expect(AccessCards.applied.buttons.isEmpty)
        #expect(AccessCards.decided(Self.request, role: .tester, by: "管理员").buttons.isEmpty)
        #expect(AccessCards.decided(Self.request, role: nil, by: "管理员").buttons.isEmpty)
        #expect(AccessCards.granted(.tester).blocks.joined().contains("提需求"))
    }

    @Test func requestsSurviveARoundTrip() throws {
        let data = try JSONEncoder().encode([Self.request])
        #expect(try JSONDecoder().decode([AccessRequest].self, from: data) == [Self.request])
    }
}

struct PrivateSessionsTests {
    @Test func onlyAdminsSeeSessions() {
        let all = Set(RemoteCapability.allCases)
        #expect(!RemoteCapability.effective(all, isAdmin: false).contains(.sessions))
        #expect(RemoteCapability.effective([.chat], isAdmin: true) == [.chat, .sessions])
        #expect(RemoteCapability.effective([], isAdmin: false).isEmpty)
    }

    @Test func noRoleOrGrantIncludesSessions() {
        #expect(!RemoteCapability.grantable.contains(.sessions))
        #expect(RemoteRole.allCases.allSatisfy { !$0.capabilities.contains(.sessions) })
        #expect(!RemoteCapability.legacy.contains(.sessions))
    }

    @Test func groupHelpLeavesSessionsOut() {
        let admin = RemoteCapability.effective([.chat, .requirements], isAdmin: true)
        let direct = RemoteReport.helpCard(for: admin)
        #expect(direct.blocks.joined().contains("/agent list"))
        #expect(direct.buttons.compactMap { MenuCommand.parse($0.value) }.contains(.list))
        let group = RemoteReport.helpCard(for: admin, inGroup: true)
        #expect(!group.blocks.joined().contains("/agent list"))
        #expect(group.buttons.compactMap { MenuCommand.parse($0.value) } == [.requirement, .myRequirements])
        #expect(group.note?.contains("私聊") == true)
    }

    @Test func theModelIsToldNotToTalkAboutSessions() {
        for tools in [[], RemoteChatTool.allCases] {
            #expect(!RemoteChat.rules(ChatPrompts(name: "小助手"), tools: tools).contains("/agent list"))
            #expect(RemoteChat.rules(ChatPrompts(name: "小助手"), tools: tools).contains("不透露"))
        }
    }
}
