import Foundation
import Testing
@testable import BellCore

struct CardFormTests {
    private func elements(_ card: FeishuCard) throws -> [[String: Any]] {
        try #require((card.json["body"] as? [String: Any])?["elements"] as? [[String: Any]])
    }

    private static let requirement = Requirement(number: 12, title: "导出 CSV",
                                                 body: RequirementBody(background: "要对账", expectation: "按月导出"),
                                                 status: .draft, priority: .p1,
                                                 reporter: RequirementPerson(name: "张三", feishuOpenID: "ou_z"),
                                                 createdAt: Date(timeIntervalSince1970: 0))

    @Test func aFormHoldsItsFieldsAndSubmitButtons() throws {
        let card = FeishuCard(title: "t", tone: .blue, blocks: ["说明"], form: FeishuCard.Form(
            fields: [.text(name: "title", label: "标题", value: "x", required: true),
                     .text(name: "notes", label: "补充", value: "", multiline: true),
                     .choice(name: "priority", label: "优先级", options: [.init(value: "P1", title: "P1")], selected: "P1")],
            buttons: [.init(name: "req_submit", text: "提交", style: .primary)]))
        let form = try #require(try elements(card).first { $0["tag"] as? String == "form" })
        let inner = try #require(form["elements"] as? [[String: Any]])
        let title = try #require(inner.first { $0["name"] as? String == "title" })
        #expect(title["tag"] as? String == "input")
        #expect(title["default_value"] as? String == "x")
        #expect(title["required"] as? Bool == true)
        let notes = try #require(inner.first { $0["name"] as? String == "notes" })
        #expect(notes["input_type"] as? String == "multiline_text")
        let priority = try #require(inner.first { $0["name"] as? String == "priority" })
        #expect(priority["tag"] as? String == "select_static")
        #expect(priority["initial_option"] as? String == "P1")
        // Buttons in a form submit it, by name, with no callback value of their own.
        let row = try #require(inner.last)
        let button = try #require(((row["columns"] as? [[String: Any]])?.first?["elements"] as? [[String: Any]])?.first)
        #expect(button["form_action_type"] as? String == "submit")
        #expect(button["name"] as? String == "req_submit")
        #expect(button["behaviors"] == nil)
    }

    @Test func readsAFormSubmission() throws {
        let payload = """
        {"schema":"2.0","header":{"event_id":"e2","event_type":"card.action.trigger","app_id":"cli_a"},
         "event":{"operator":{"open_id":"ou_z"},
                  "action":{"tag":"button","name":"req_submit","form_value":{"title":"导出","priority":"P0","tags":["a","b"]}},
                  "context":{"open_message_id":"om_2","open_chat_id":"oc_1"}}}
        """
        guard case .cardAction(let click, _) = try FeishuEvent.parse(Data(payload.utf8), appID: "cli_a", botOpenID: nil) else {
            Issue.record("not a card action")
            return
        }
        #expect(click.name == "req_submit")
        #expect(click.formValue == ["title": "导出", "priority": "P0", "tags": "a,b"])
        #expect(click.value.isEmpty)
    }

    @Test func draftCardIsAFilledForm() throws {
        let card = RequirementCards.draft(Self.requirement, failure: nil)
        let form = try #require(card.form)
        #expect(form.buttons.map { $0.name } == [RequirementForm.submit, RequirementForm.cancel])
        let first = try #require(form.fields.first)
        guard case .text(_, _, let title, _, _, _) = first else {
            Issue.record("title is not first")
            return
        }
        #expect(title == "导出 CSV")
        #expect(form.fields.contains { if case .choice(_, _, _, let selected) = $0 { selected == "P1" } else { false } })
    }

    @Test func blankFormStartsEmpty() throws {
        let form = try #require(RequirementCards.blankForm.form)
        #expect(form.buttons.map { $0.name } == [RequirementForm.create])
    }

    @Test func readsTheFieldsBack() {
        let draft = RequirementForm.draft(from: ["title": "  导出  ", "background": "要对账", "expectation": "", "acceptance": "能打开",
                                                 "notes": "", "priority": "P0"])
        #expect(draft.title == "导出")
        #expect(draft.body.background == "要对账")
        #expect(draft.body.acceptance == "能打开")
        #expect(draft.priority == .p0)
        #expect(RequirementForm.draft(from: [:]).priority == nil)
        #expect(RequirementForm.Action(name: RequirementForm.submit) == .submit)
        #expect(RequirementForm.Action(name: "other") == nil)
    }

    @Test func helpOffersButtonsForWhatThePersonMayUse() {
        let developer = RemoteReport.helpCard(for: Set(RemoteCapability.allCases))
        #expect(developer.buttons.compactMap { MenuCommand.parse($0.value) } == [.list, .status, .requirement, .myRequirements, .chase, .meetings, .brief, .jobs])
        let tester = RemoteReport.helpCard(for: [.requirements, .chat])
        #expect(tester.buttons.compactMap { MenuCommand.parse($0.value) } == [.requirement, .myRequirements])
        #expect(RemoteReport.helpCard(for: [.chat]).buttons.isEmpty)
        #expect(MenuCommand.requirement.capability == .requirements)
        #expect(MenuCommand.parse(["action": "menu", "command": "rm"]) == nil)
    }

    @Test func reactionRequests() throws {
        let add = FeishuAPI.addReactionRequest(to: "om_1", emoji: "OnIt", token: "t")
        #expect(add.httpMethod == "POST")
        #expect(add.url?.absoluteString == "https://open.feishu.cn/open-apis/im/v1/messages/om_1/reactions")
        let body = try #require(try JSONSerialization.jsonObject(with: add.httpBody ?? Data()) as? [String: Any])
        #expect((body["reaction_type"] as? [String: Any])?["emoji_type"] as? String == "OnIt")
        #expect(try FeishuAPI.parseReactionID(Data(#"{"code":0,"data":{"reaction_id":"r1"}}"#.utf8), status: 200) == "r1")
        let remove = FeishuAPI.removeReactionRequest(from: "om_1", reaction: "r1", token: "t")
        #expect(remove.httpMethod == "DELETE")
        #expect(remove.url?.absoluteString == "https://open.feishu.cn/open-apis/im/v1/messages/om_1/reactions/r1")
    }
}
