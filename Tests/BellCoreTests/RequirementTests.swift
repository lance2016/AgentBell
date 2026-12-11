import Foundation
import Testing
@testable import BellCore

struct RequirementArchiveTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("requirements-\(UUID().uuidString)", isDirectory: true)
    var archive: RequirementArchive { RequirementArchive(root: root) { try FileManager.default.removeItem(at: $0) } }
    let created = Date(timeIntervalSince1970: 1_800_000_000)

    func sample(number: Int = 12) -> Requirement {
        var requirement = Requirement(
            number: number, title: "登录页记住密码不生效",
            body: RequirementBody(background: "勾了记住密码，重启后还要输", expectation: "重启后自动填好", acceptance: "", notes: ""),
            status: .new, priority: .p1, reporter: RequirementPerson(name: "张三", feishuOpenID: "ou_test"),
            sources: [RequirementSource(kind: .feishuMessage, capturedAt: created, capturedBy: "机器人",
                                        reporter: RequirementPerson(name: "张三", feishuOpenID: "ou_test"),
                                        title: "测试群", details: ["chatID": "oc_1", "messageID": "om_1"], snapshot: "1-feishu-message.md")],
            createdAt: created)
        requirement = requirement.noting("在飞书里提出", by: "张三", at: created)
        return requirement
    }

    @Test func onlyTheNewestDraftCardSubmits() {
        var requirement = sample()
        #expect(!requirement.isNewestCard("om_card1"))
        requirement.cardMessageIDs = ["om_card1", "om_card2"]
        #expect(requirement.isNewestCard("om_card2"))
        #expect(!requirement.isNewestCard("om_card1"))
    }

    @Test func writesAndReadsBack() throws {
        let requirement = sample()
        let stored = try archive.write(requirement, previous: nil)
        #expect(stored.folder.lastPathComponent == "R-0012")
        let contents = archive.read()
        #expect(contents.requirements.map(\.requirement) == [requirement])
        #expect(contents.highestNumber == 12)
        let document = try String(contentsOf: stored.folder.appendingPathComponent("requirement.md"), encoding: .utf8)
        #expect(document == "# 登录页记住密码不生效\n\n## 背景\n\n勾了记住密码，重启后还要输\n\n## 期望\n\n重启后自动填好\n")
    }

    @Test func editsToTheMarkdownAreReadBack() throws {
        let stored = try archive.write(sample(), previous: nil)
        let edited = "# 新标题\n\n## 验收标准\n\n重启三次都不用输\n\n## 截图说明\n\n见附件\n"
        try Data(edited.utf8).write(to: stored.folder.appendingPathComponent("requirement.md"))
        let read = try #require(archive.read().requirements.first?.requirement)
        #expect(read.title == "新标题")
        #expect(read.body.acceptance == "重启三次都不用输")
        #expect(read.body.background.isEmpty)
        // A heading the app does not know is kept, under 补充.
        #expect(read.body.notes == "## 截图说明\n\n见附件")
    }

    @Test func keysFromANewerVersionAreKept() throws {
        let stored = try archive.write(sample(), previous: nil)
        let url = stored.folder.appendingPathComponent("requirement.json")
        var object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        object["labels"] = ["登录", "体验"]
        var sources = try #require(object["sources"] as? [[String: Any]])
        sources.append(["id": UUID().uuidString, "kind": "jira", "capturedAt": "2027-01-01T00:00:00Z",
                        "capturedBy": "我", "issueKey": "APP-1", "details": ["project": "APP"]])
        object["sources"] = sources
        try JSONSerialization.data(withJSONObject: object).write(to: url)

        var read = try #require(archive.read().requirements.first)
        #expect(read.requirement.sources.count == 2)
        let jira = read.requirement.sources[1]
        #expect(jira.kind.rawValue == "jira")
        #expect(jira.kind.title == "jira")
        #expect(jira.details == ["project": "APP"])

        // Written again by this version: the unknown key and source survive.
        var changed = read.requirement
        changed.status = .accepted
        read = try archive.write(changed, previous: read)
        let again = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        #expect(again["labels"] as? [String] == ["登录", "体验"])
        #expect((again["sources"] as? [[String: Any]])?[1]["issueKey"] as? String == "APP-1")
        #expect(again["status"] as? String == "accepted")
    }

    @Test func aBrokenRecordIsLeftAloneAndItsNumberSkipped() throws {
        let folder = root.appendingPathComponent("R-0040", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("{\"number\": 40}".utf8).write(to: folder.appendingPathComponent("requirement.json"))
        _ = try archive.write(sample(number: 3), previous: nil)
        let contents = archive.read()
        #expect(contents.requirements.count == 1)
        #expect(contents.unreadable.map(\.lastPathComponent) == ["R-0040"])
        #expect(contents.highestNumber == 40)
    }

    @Test func keepsTheOriginalWordsInsideTheFolder() throws {
        let name = try archive.writeSnapshot("原话", of: 7, index: 1, kind: .feishuMessage)
        #expect(name == "1-feishu-message.md")
        #expect(archive.snapshot(name, of: 7) == "原话")
        #expect(archive.snapshot("../../etc/passwd", of: 7) == nil)
        #expect(archive.snapshot("..", of: 7) == nil)
    }

    @Test func headingLikeLinesInAPartStayInIt() throws {
        var requirement = sample()
        requirement.body.background = "步骤：\n## 第一步\n# 标题样子\n\\# 本来就有反斜杠"
        let stored = try archive.write(requirement, previous: nil)
        let read = try #require(archive.read().requirements.first?.requirement)
        #expect(read.body.background == requirement.body.background)
        #expect(read.body.notes.isEmpty)
        _ = stored
    }

    @Test func aDeletedNumberIsNeverHandedOutAgain() throws {
        #expect(try archive.takeNumber(after: 0) == 1)
        let stored = try archive.write(sample(number: 5), previous: nil)
        #expect(try archive.takeNumber(after: archive.read().highestNumber) == 6)
        try archive.remove(stored)
        #expect(archive.read().highestNumber == 0)
        #expect(try archive.takeNumber(after: archive.read().highestNumber) == 7)
    }

    @Test func removesTheFolder() throws {
        let stored = try archive.write(sample(), previous: nil)
        try archive.remove(stored)
        #expect(archive.read().requirements.isEmpty)
    }
}

struct RequirementModelTests {
    @Test func codesAndNumbers() {
        #expect(Requirement.code(7) == "R-0007")
        #expect(Requirement.code(12345) == "R-12345")
        #expect(Requirement.number(in: "R-0012") == 12)
        #expect(Requirement.number(in: "r-12") == 12)
        #expect(Requirement.number(in: "12") == 12)
        #expect(Requirement.number(in: "R-0") == nil)
        #expect(Requirement.number(in: "notes") == nil)
    }

    @Test func missingFieldsNeverIncludeNotes() {
        #expect(RequirementBody().missing == [.background, .expectation, .acceptance])
        #expect(RequirementBody(background: "a", acceptance: " ").missing == [.expectation, .acceptance])
    }

    @Test func onlyDraftsAreNotSettable() {
        #expect(!Requirement.Status.settable.contains(.draft))
        #expect(Requirement.Status.allCases.filter(\.isOpen) == [.new, .accepted])
    }

    @Test func acceptedWaitsToBeClosedOnceItsTasksAreFinished() {
        let now = Date()
        var done = DevTask(title: "导出", createdAt: now)
        done.status = .done
        var cancelled = DevTask(title: "导出旧版", createdAt: now)
        cancelled.status = .cancelled
        let open = DevTask(title: "导入", createdAt: now)
        let accepted = Requirement(number: 1, title: "导出", status: .accepted, createdAt: now)
        #expect(accepted.waitsToBeClosed(given: [done, cancelled]))
        #expect(!accepted.waitsToBeClosed(given: [done, open]))
        #expect(!accepted.waitsToBeClosed(given: [cancelled]))
        #expect(!accepted.waitsToBeClosed(given: []))
        let finished = Requirement(number: 2, title: "导出", status: .done, createdAt: now)
        #expect(!finished.waitsToBeClosed(given: [done]))
    }

    @Test func sourceSummary() {
        let source = RequirementSource(kind: .feishuDoc, capturedAt: Date(), capturedBy: "我", title: "登录改版 PRD")
        #expect(source.summary == "飞书文档 · 登录改版 PRD")
        #expect(RequirementSource(kind: .manual, capturedAt: Date(), capturedBy: "我").summary == "手工录入")
    }
}

struct RequirementDraftTests {
    @Test func readsTheModelsItems() throws {
        let answer = """
        ```json
        {"items":[{"title":"记住密码","background":"重启后要重新输","expectation":"自动填好","acceptance":"","notes":"","priority":"p1"},
                  {"title":"","background":"没有标题的丢掉"},
                  {"title":"导出 CSV","priority":null}]}
        ```
        """
        let drafts = try #require(RequirementDraft.parse(modelAnswer: answer))
        #expect(drafts.map(\.title) == ["记住密码", "导出 CSV"])
        #expect(drafts[0].body.expectation == "自动填好")
        #expect(drafts[0].priority == .p1)
        #expect(drafts[1].priority == nil)
        #expect(!drafts[0].needsTidying)
    }

    @Test func readsASingleObject() throws {
        let drafts = try #require(RequirementDraft.parse(modelAnswer: #"好的：{"title":"一条"}"#))
        #expect(drafts.map(\.title) == ["一条"])
    }

    @Test(arguments: ["", "抱歉，我无法处理", "{not json}", #"{"items":[]}"#, #"{"items":[{"title":"  "}]}"#])
    func unusableAnswers(_ answer: String) {
        #expect(RequirementDraft.parse(modelAnswer: answer) == nil)
    }

    @Test func untidiedKeepsTheWholeText() {
        let draft = RequirementDraft.untidied("  # 登录页记住密码不生效\n重启后还要重新输入  ")
        #expect(draft.title == "登录页记住密码不生效")
        #expect(draft.body.background == "# 登录页记住密码不生效\n重启后还要重新输入")
        #expect(draft.needsTidying)
        #expect(RequirementDraft.untidied("   ").title == "未命名需求")
    }

    @Test func fileWithHeadings() {
        let draft = RequirementDraft.fromFile(name: "login.md", text: "# 记住密码\n\n## 背景\n\n重启要输\n\n## 期望\n\n自动填")
        #expect(draft.title == "记住密码")
        #expect(draft.body.background == "重启要输")
        #expect(!draft.needsTidying)
    }

    @Test func plainFileIsKeptAsNotes() {
        let draft = RequirementDraft.fromFile(name: "导出需求.txt", text: "希望能导出 CSV\n按月份")
        #expect(draft.title == "导出需求")
        #expect(draft.body.notes == "希望能导出 CSV\n按月份")
        #expect(draft.needsTidying)
    }

    @Test func promptsSayWhatTheModelMayDo() {
        #expect(RequirementDraft.systemPrompt(many: true).contains("多条"))
        #expect(RequirementDraft.systemPrompt(many: false).contains("只输出一项"))
        #expect(RequirementDraft.systemPrompt(many: false).contains("不要编造"))
        let draft = RequirementDraft(title: "记住密码", body: RequirementBody(background: "重启要输"))
        let prompt = RequirementDraft.supplementPrompt(current: draft, addition: "验收：重启三次都不用输")
        #expect(prompt.contains("记住密码") && prompt.contains("重启三次都不用输"))
        #expect(prompt.hasSuffix(RequirementDraft.mergeInstruction))
        let rewritten = RequirementDraft.supplementPrompt(current: draft, addition: "x", instruction: "合并成一项。")
        #expect(rewritten.hasSuffix("合并成一项。"))
    }
}

struct RemoteCapabilityTests {
    @Test func commandsNeedTheirPermission() {
        #expect(RemoteCommand.parse("/agent list").capability == .sessions)
        #expect(RemoteCommand.parse("/agent session 1a").capability == .sessions)
        #expect(RemoteCommand.parse("看看 https://git.example.com/a/b/-/merge_requests/3").capability == .review)
        #expect(RemoteCommand.parse("提需求 导出 CSV").capability == .requirements)
        #expect(RemoteCommand.parse("/agent help").capability == nil)
        #expect(RemoteCommand.parse("/agent what").capability == nil)
        #expect(RemoteCommand.parse("你好").capability == nil)
    }

    @Test(arguments: [
        ("提需求 导出 CSV", "导出 CSV"),
        ("提需求：导出 CSV", "导出 CSV"),
        ("  提需求,按月份导出", "按月份导出"),
        ("提需求", ""),
    ])
    func requirementText(_ text: String, _ rest: String) {
        #expect(RemoteCommand.parse(text) == .requirement(rest))
    }

    @Test(arguments: [
        "这个需求什么时候做",
        "上周提的需求进度怎样",
        "我想问下有个需求的进度",
        "你们组里谁负责处理需求：比如导出这种",
        // Asked for in other words: small talk's model decides.
        "我给你提个需求：按月份导出",
        "我有个需求：按月份导出",
    ])
    func talkAboutRequirementsIsNotOne(_ text: String) {
        #expect(RemoteCommand.parse(text) == .none)
    }

    @Test func aRequirementWithAnMRLinkIsStillARequirement() {
        let text = "提需求 像 https://git.example.com/a/b/-/merge_requests/3 那样加个按钮"
        #expect(RemoteCommand.parse(text).capability == .requirements)
    }

    @Test func helpListsOnlyWhatThePersonMayUse() {
        let tester = RemoteReport.helpCard(for: [.requirements, .chat])
        let text = tester.blocks.joined()
        #expect(text.contains("提需求"))
        #expect(!text.contains("/agent list"))
        #expect(!text.contains("MR 链接"))
        #expect(tester.note == nil)
        #expect(RemoteReport.helpCard(for: [.sessions]).note != nil)
        #expect(RemoteReport.helpCard(for: []).blocks.joined().contains("管理员"))
        let unknown = RemoteReport.helpCard(for: [.chat], unknownWord: "rm")
        #expect(unknown.title == "不认识这条指令")
        #expect(unknown.blocks.first?.contains("rm") == true)
    }

    @Test func deniedSaysWhichPermission() {
        #expect(RemoteReport.deniedCard(.review).blocks.joined().contains("审查代码"))
    }

    /// One click asks the admins for exactly what was refused.
    @Test func deniedCardAsksWithOneClick() {
        let card = RemoteReport.deniedCard(.calendar)
        #expect(card.buttons.map { AccessAction.parse($0.value) } == [.want(.calendar)])
        #expect(!card.blocks.joined().contains("找机器人的管理员"))
    }

    /// Sessions are never granted on their own: no button, and no promise of one.
    @Test func deniedSessionsOffersNothingToAskFor() {
        let card = RemoteReport.deniedCard(.sessions)
        #expect(card.buttons.isEmpty)
        #expect(card.blocks.joined().contains("管理员能用"))
        #expect(!card.blocks.joined().contains("开通"))
    }

    @Test func capabilitiesReadInASteadyOrder() {
        #expect(RemoteCapability.legacy == [.review, .chat])
        #expect(RemoteCapability.summary([.requirements, .sessions]) == "查看会话 · 提需求")
    }
}

struct RequirementCardTests {
    @Test(arguments: [("确认", RequirementCards.ReplyIntent.confirm), ("确认。", .confirm), ("OK", .confirm),
                      ("好的", .confirm), ("确认，谢谢", .confirm),
                      ("确认一下验收标准是重启三次都不用输", .supplement("确认一下验收标准是重启三次都不用输")),
                      ("取消", .cancel), ("撤回！", .cancel), ("验收：三次都不用输", .supplement("验收：三次都不用输"))])
    func replies(_ text: String, _ intent: RequirementCards.ReplyIntent) {
        #expect(RequirementCards.intent(of: text) == intent)
    }

    @Test func draftShowsWhatIsMissingAndHowToAnswer() {
        let requirement = Requirement(number: 3, title: "导出 <CSV>", body: RequirementBody(background: "要给财务"),
                                      status: .draft, createdAt: Date())
        let card = RequirementCards.draft(requirement, failure: nil)
        let text = card.blocks.joined(separator: "\n")
        #expect(card.title == "需求草稿 R-0003")
        // The title is the form's text, plain, not markdown.
        #expect(card.form?.fields.first == .text(name: "title", label: "标题", value: "导出 <CSV>",
                                                 placeholder: "一句话说清要什么", required: true))
        #expect(text.contains("还缺：期望、验收标准"))
        #expect(card.note?.contains("确认") == true)
        #expect(RequirementCards.draft(requirement, failure: "超时").blocks.last?.contains("超时") == true)
    }

    @Test func notReporterNamesThem() {
        let requirement = Requirement(number: 3, title: "t", reporter: RequirementPerson(name: "张三", feishuOpenID: "ou_1"),
                                      createdAt: Date())
        #expect(RequirementCards.notReporter(requirement).title == "只有张三能改这条需求")
    }
}
