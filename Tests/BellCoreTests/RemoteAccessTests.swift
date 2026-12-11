import Foundation
import Testing
@testable import BellCore

struct RemoteAccessTests {
    private static let request = AccessRequest(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
                                               openID: "ou_stranger", name: "测试小王", capabilities: [.chat, .requirements],
                                               reason: "想提需求", replyTo: "om_card",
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
                  "action":{"tag":"button","value":{"action":"grant","request":"x"}},
                  "host":"im_message","context":{"open_message_id":"om_1","open_chat_id":"oc_1"}}}
        """
        let event = try FeishuEvent.parse(Data(payload.utf8), appID: "cli_a", botOpenID: nil)
        #expect(event == .cardAction(FeishuEvent.CardAction(operatorID: "ou_admin", messageID: "om_1", chatID: "oc_1",
                                                             value: ["action": "grant", "request": "x"], bot: "cli_a"),
                                     eventID: "e1"))
    }

    @Test func aMessageKnowsWhichBotItCameTo() throws {
        let payload = """
        {"schema":"2.0","header":{"event_id":"e3","event_type":"im.message.receive_v1","app_id":"cli_new"},
         "event":{"sender":{"sender_type":"user","sender_id":{"open_id":"ou_x"}},
                  "message":{"message_id":"om_9","chat_id":"oc_9","chat_type":"p2p","message_type":"text",
                             "content":"{\\"text\\":\\"hi\\"}","create_time":"1800000000000"}}}
        """
        guard case .message(let message, _) = try FeishuEvent.parse(Data(payload.utf8), appID: "cli_new", botOpenID: nil) else {
            Issue.record("not a message")
            return
        }
        #expect(message.bot == "cli_new")
        #expect(message.text == "hi")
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

    @Test func strangerCardIsAnApplicationForm() throws {
        let card = AccessCards.stranger(appName: "LUMO")
        let form = try #require(card.form)
        #expect(form.buttons.map(\.name) == [AccessForm.submit])
        let names = form.fields.map { field -> String in
            switch field {
            case .text(let name, _, _, _, _, _), .choice(let name, _, _, _), .choices(let name, _, _, _, _): name
            }
        }
        #expect(names == ["name", "capabilities", "reason"])
        // Sessions are never on offer: they are the admins' alone.
        let wanted = try #require(form.fields.compactMap { field -> [FeishuCard.Form.Option]? in
            if case .choices(_, _, let options, _, _) = field { options } else { nil }
        }.first)
        #expect(wanted.map(\.value) == RemoteCapability.grantable.map(\.rawValue))
    }

    @Test func aMultipleChoiceIsAMultiSelect() throws {
        let card = FeishuCard(title: "t", tone: .blue, blocks: [], form: FeishuCard.Form(
            fields: [.choices(name: "capabilities", label: "想用的功能", options: [.init(value: "chat", title: "闲聊")],
                              selected: ["chat"], required: true)],
            buttons: [.init(name: AccessForm.submit, text: "申请开通")]))
        let body = try #require(card.json["body"] as? [String: Any])
        let form = try #require((body["elements"] as? [[String: Any]])?.first { $0["tag"] as? String == "form" })
        let select = try #require((form["elements"] as? [[String: Any]])?.first { $0["name"] as? String == "capabilities" })
        #expect(select["tag"] as? String == "multi_select_static")
        #expect(select["selected_values"] as? [String] == ["chat"])
        #expect(select["required"] as? Bool == true)
    }

    @Test func readsTheApplicationForm() throws {
        let read = try AccessForm.read(["name": " 小王 ", "capabilities": "chat,requirements,sessions,bogus", "reason": "提需求"]).get()
        #expect(read.name == "小王")
        // Sessions cannot be asked for, and unknown values are dropped.
        #expect(read.capabilities == [.chat, .requirements])
        #expect(read.reason == "提需求")
    }

    @Test(arguments: [
        (["capabilities": "chat"], AccessForm.Problem.noName),
        (["name": "  ", "capabilities": "chat"], .noName),
        (["name": "小王"], .nothingWanted),
        (["name": "小王", "capabilities": "sessions"], .nothingWanted),
    ])
    func anIncompleteFormIsRefused(_ value: [String: String], _ problem: AccessForm.Problem) {
        guard case .failure(let found) = AccessForm.read(value) else {
            Issue.record("accepted \(value)")
            return
        }
        #expect(found == problem)
    }

    @Test func approvalCardShowsTheWishesAndTwoAnswers() {
        let card = AccessCards.approval(Self.request)
        #expect(card.buttons.map { AccessAction.parse($0.value) } == [.grant(Self.request.id), .deny(Self.request.id)])
        let text = card.blocks.joined()
        // Feishu draws the real name and avatar; the typed one sits beside it.
        #expect(text.contains("<person id='ou_stranger'"))
        #expect(text.contains("自填：测试小王"))
        #expect(text.contains("闲聊 · 提需求"))
        #expect(text.contains("想提需求"))
    }

    /// Someone already on the list asks for one more: the card says what they have now.
    @Test func approvalCardOfAMemberShowsWhatTheyHave() {
        let request = AccessRequest(openID: "ou_member", name: "小王", capabilities: [.calendar], replyTo: "om")
        let text = AccessCards.approval(request, current: [.chat]).blocks.joined()
        #expect(text.contains("<person id='ou_member'"))
        #expect(!text.contains("自填"))
        #expect(text.contains("查日程"))
        #expect(text.contains("已有**：闲聊"))
    }

    @Test func aWantButtonNamesOneGrantableCapability() {
        #expect(AccessAction.parse(AccessAction.want(.calendar).value) == .want(.calendar))
        #expect(AccessAction.parse(["action": "want", "capability": "sessions"]) == nil)
        #expect(AccessAction.parse(["action": "want", "capability": "nope"]) == nil)
        #expect(AccessAction.parse(["action": "want"]) == nil)
    }

    @Test(arguments: [
        ["action": "grant", "request": "nope"],
        ["action": "grant"],
        ["action": "apply"],
        ["action": "rm", "request": "00000000-0000-0000-0000-000000000001"],
        [:],
    ])
    func unreadableActionsAreIgnored(_ value: [String: String]) {
        #expect(AccessAction.parse(value) == nil)
    }

    @Test func decidedCardsHaveNoButtons() {
        #expect(AccessCards.applied.buttons.isEmpty)
        let granted = AccessCards.decided(Self.request, granted: [.chat], by: "管理员")
        #expect(granted.buttons.isEmpty && granted.blocks.joined().contains("闲聊"))
        #expect(AccessCards.decided(Self.request, granted: nil, by: "管理员").buttons.isEmpty)
        #expect(AccessCards.granted([.requirements]).blocks.joined().contains("提需求"))
    }

    @Test func aRequestNeverCarriesSessions() {
        let request = AccessRequest(openID: "ou_x", name: "x", capabilities: [.sessions, .chat], replyTo: "om")
        #expect(request.capabilities == [.chat])
    }

    @Test func requestsSurviveARoundTrip() throws {
        let viaNew = AccessRequest(openID: "ou_n", name: "n", capabilities: [.chat], replyTo: "om", bot: "cli_new")
        #expect(try JSONDecoder().decode(AccessRequest.self, from: JSONEncoder().encode(viaNew)).bot == "cli_new")
        let data = try JSONEncoder().encode([Self.request])
        #expect(try JSONDecoder().decode([AccessRequest].self, from: data) == [Self.request])
        let record = AccessRecord(request: Self.request, granted: [.chat], decidedBy: "管理员",
                                  decidedAt: Date(timeIntervalSince1970: 1_800_000_100))
        #expect(try JSONDecoder().decode([AccessRecord].self, from: JSONEncoder().encode([record])) == [record])
    }
}

struct PrivateSessionsTests {
    @Test func onlyAdminsSeeSessions() {
        let all = Set(RemoteCapability.allCases)
        #expect(!RemoteCapability.effective(all, isAdmin: false).contains(.sessions))
        #expect(RemoteCapability.effective([], isAdmin: false).isEmpty)
    }

    /// A feature added later reaches admins without anyone ticking it.
    @Test func adminsHaveEveryCapability() {
        #expect(RemoteCapability.effective([], isAdmin: true) == Set(RemoteCapability.allCases))
        #expect(RemoteCapability.effective([.chat], isAdmin: true) == Set(RemoteCapability.allCases))
        #expect(RemoteCapability.effective([.chat], isAdmin: false) == [.chat])
    }

    @Test func noGrantIncludesSessions() {
        #expect(!RemoteCapability.grantable.contains(.sessions))
        #expect(!RemoteCapability.legacy.contains(.sessions))
    }

    @Test func groupHelpLeavesSessionsOut() {
        let admin = RemoteCapability.effective([.chat, .requirements], isAdmin: true)
        let direct = RemoteReport.helpCard(for: admin)
        #expect(direct.blocks.joined().contains("/agent list"))
        #expect(direct.buttons.compactMap { MenuCommand.parse($0.value) }.contains(.list))
        let group = RemoteReport.helpCard(for: admin, inGroup: true)
        #expect(!group.blocks.joined().contains("/agent list"))
        #expect(group.buttons.compactMap { MenuCommand.parse($0.value) } == [.requirement, .myRequirements, .meetings])
        #expect(group.note?.contains("私聊") == true)
    }

    @Test func theModelIsToldNotToTalkAboutSessions() {
        for tools in [[], RemoteChatTool.allCases] {
            #expect(!RemoteChat.rules(ChatPrompts(name: "小助手"), tools: tools).contains("/agent list"))
            #expect(RemoteChat.rules(ChatPrompts(name: "小助手"), tools: tools).contains("不透露"))
        }
    }
}
