import Foundation
import Testing
@testable import BellCore

struct RequirementFlowTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func requirement(_ kind: Requirement.Kind = .feature, status: Requirement.Status = .accepted) -> Requirement {
        Requirement(number: 3, title: "导出 CSV", kind: kind, status: status, createdAt: now)
    }

    func task(_ status: DevTask.Status) -> DevTask {
        DevTask(title: "导出", status: status, createdAt: now)
    }

    // MARK: Stage

    @Test func aFeatureGoesFromPlanToTasks() {
        var feature = requirement()
        #expect(RequirementStage.of(feature, tasks: [], hasPlan: false) == .analysis)
        feature.sessions = [RequirementSession(id: "s1", directory: "/work/robot", startedAt: now)]
        #expect(RequirementStage.of(feature, tasks: [], hasPlan: false) == .analyzing)
        #expect(RequirementStage.of(feature, tasks: [], hasPlan: true) == .review)
        feature.planDecision = .approved
        #expect(RequirementStage.of(feature, tasks: [], hasPlan: true) == .ready)
        #expect(RequirementStage.of(feature, tasks: [task(.todo)], hasPlan: true) == .building)
        #expect(RequirementStage.of(feature, tasks: [task(.paused)], hasPlan: true) == .building)
        #expect(RequirementStage.of(feature, tasks: [task(.done), task(.cancelled)], hasPlan: true) == .verifying)
        // Every task given up: back to making one.
        #expect(RequirementStage.of(feature, tasks: [task(.cancelled)], hasPlan: true) == .ready)
    }

    @Test func aSkippedPlanIsReadyAtOnce() {
        var feature = requirement()
        feature.planDecision = .skipped
        #expect(RequirementStage.of(feature, tasks: [], hasPlan: false) == .ready)
    }

    @Test func aBugIsLookedIntoWithoutATask() {
        var bug = requirement(.bug)
        #expect(RequirementStage.of(bug, tasks: [], hasPlan: false) == .analysis)
        #expect(RequirementStage.analysis.title(for: .bug) == "待排查")
        bug.sessions = [RequirementSession(id: "s1", directory: "/work/robot", startedAt: now)]
        #expect(RequirementStage.of(bug, tasks: [], hasPlan: false).title(for: .bug) == "排查中")
        #expect(RequirementStage.of(bug, tasks: [], hasPlan: true) == .review)
        #expect(RequirementStage.review.title(for: .bug) == "已有结论")
        #expect(RequirementStage.of(bug, tasks: [task(.inProgress)], hasPlan: true).title(for: .bug) == "修复中")
    }

    @Test func statusesOutsideAcceptedDecideTheStage() {
        #expect(RequirementStage.of(requirement(status: .draft), tasks: [], hasPlan: false) == .draft)
        #expect(RequirementStage.of(requirement(status: .new), tasks: [task(.todo)], hasPlan: true) == .triage)
        #expect(RequirementStage.of(requirement(status: .done), tasks: [], hasPlan: false) == .done)
        #expect(RequirementStage.of(requirement(status: .rejected), tasks: [], hasPlan: false) == .rejected)
        var routed = requirement(.supplement)
        routed.parentID = UUID()
        #expect(RequirementStage.of(routed, tasks: [task(.todo)], hasPlan: false) == .merged)
        // Accepted without saying where it goes: still to be looked at.
        #expect(RequirementStage.of(requirement(.supplement), tasks: [], hasPlan: false) == .triage)
    }

    @Test func stepsOfEachKind() {
        #expect(RequirementStage.steps(.feature) == ["评估", "方案", "开发", "验收"])
        #expect(RequirementStage.steps(.supplement) == ["评估", "并入"])
        #expect(RequirementStage.triage.step(for: .feature) == 0)
        #expect(RequirementStage.review.step(for: .feature) == 1)
        #expect(RequirementStage.building.step(for: .bug) == 2)
        #expect(RequirementStage.verifying.step(for: .feature) == 3)
        #expect(RequirementStage.merged.step(for: .supplement) == 1)
        #expect(RequirementStage.done.step(for: .supplement) == 2)
        #expect(RequirementStage.rejected.step(for: .feature) == nil)
        #expect(RequirementStage.review.waitsForMe)
        #expect(!RequirementStage.analyzing.waitsForMe)
    }

    // MARK: Plan

    @Test func readsTheTasksAPlanSplitsInto() {
        let plan = """
        # 技术方案：导出 CSV

        ## 结论
        - 不是任务

        ## 拆分
        - 后端导出接口：分页读取
        * [ ] 前端导出按钮
        1. 文档更新
          - 缩进的说明不算
        2、回归测试

        ## 验证
        - 也不是任务
        """
        #expect(RequirementPlan.tasks(in: plan) == ["后端导出接口：分页读取", "前端导出按钮", "文档更新", "回归测试"])
        #expect(RequirementPlan.tasks(in: "## 结论\n- 只有结论").isEmpty)
        let long = "## 任务拆分\n- " + String(repeating: "长", count: 100)
        #expect(RequirementPlan.tasks(in: long).first?.count == TaskIssue.maxTitleLength + 1)
        let many = "## 拆分\n" + (1...12).map { "- 任务 \($0)" }.joined(separator: "\n")
        #expect(RequirementPlan.tasks(in: many).count == RequirementPlan.taskLimit)
    }

    @Test func aFeatureBriefAsksForAPlanAndNoCode() {
        var feature = requirement()
        feature.body = RequirementBody(background: "要对账", expectation: "能导出")
        feature.reporter = RequirementPerson(name: "张三")
        let folder = URL(fileURLWithPath: "/data/Requirements/R-0003")
        let brief = AnalysisBrief.render(feature, folder: folder, directory: "/work/robot", branch: "main")
        #expect(brief.hasPrefix("# 技术方案：导出 CSV"))
        #expect(brief.contains("背景：要对账\n\n期望：能导出"))
        #expect(brief.contains("`/data/Requirements/R-0003/plan.md`"))
        #expect(brief.contains("不要修改代码"))
        #expect(brief.contains("## 拆分"))
        #expect(brief.contains("- 提出人：张三"))
        #expect(!brief.contains("上一版的意见"))
        let again = AnalysisBrief.render(feature, folder: folder, directory: "/work/robot", branch: nil, feedback: "拆细一点")
        #expect(again.contains("## 上一版的意见\n\n拆细一点"))
        #expect(AnalysisBrief.arguments(prompt: "读", sessionID: "s1", folder: folder)
            == ["读", "--session-id", "s1", "--add-dir", "/data/Requirements/R-0003"])
    }

    @Test func aBugBriefAsksForTheCause() {
        let brief = AnalysisBrief.render(requirement(.bug), folder: URL(fileURLWithPath: "/r"), directory: "/w", branch: nil)
        #expect(brief.hasPrefix("# 排查：导出 CSV"))
        #expect(brief.contains("只查原因"))
        #expect(brief.contains("## 修复建议"))
    }

    // MARK: Supplements

    @Test func aSupplementIsWrittenIntoItsRequirement() {
        var parent = requirement()
        parent.body.notes = "已有说明"
        var supplement = Requirement(number: 9, title: "也要导出 Excel", body: RequirementBody(expectation: "支持 xlsx"),
                                     kind: .supplement, parentID: parent.id, createdAt: now)
        supplement.reporter = RequirementPerson(name: "李四")
        let merged = parent.mergingSupplement(supplement, at: now)
        #expect(merged.body.notes == "已有说明\n\n补充 R-0009，李四：也要导出 Excel\n\n期望：支持 xlsx")
        #expect(merged.events.last?.text == "并入补充 R-0009")
        let into = requirement().mergingSupplement(supplement, at: now)
        #expect(into.body.notes.hasPrefix("补充 R-0009"))
    }

    // MARK: Kinds in and out

    @Test func theModelAndTheFormNameAKind() throws {
        let answer = #"{"items":[{"title":"闪退","kind":"bug"},{"title":"导出","kind":"Feature"},{"title":"别的","kind":"supplement"}]}"#
        let drafts = try #require(RequirementDraft.parse(modelAnswer: answer))
        #expect(drafts.map(\.kind) == [.bug, .feature, nil])
        #expect(RequirementForm.draft(from: ["title": "闪退", "kind": "bug"]).kind == .bug)
        #expect(RequirementForm.draft(from: ["title": "导出"]).kind == nil)
    }

    @Test func feishuCardsForKindsAndSupplements() throws {
        var feature = requirement(status: .new)
        feature.kind = .bug
        let form = try #require(RequirementCards.draft(feature, failure: nil).form)
        let kinds = form.fields.compactMap { field -> String? in
            if case .choice(let name, _, _, let selected) = field, name == "kind" { selected } else { nil }
        }
        #expect(kinds == ["bug"])
        let blank = try #require(RequirementCards.blankForm.form)
        #expect(blank.fields.contains { if case .choice(let name, _, _, let selected) = $0 { name == "kind" && selected == "feature" } else { false } })
        #expect(RequirementCards.submitted(feature).note == "还想补充，直接回复这张卡片")
        let supplement = Requirement(number: 9, title: "也要 Excel", kind: .supplement, parentID: feature.id, createdAt: now)
        let added = RequirementCards.supplementAdded(supplement, to: feature)
        #expect(added.title == "已记为补充 R-0009")
        #expect(added.blocks.first?.contains("**R-0003**") == true)
        #expect(RequirementCards.notSupplementable(requirement(status: .rejected)).title == "R-0003 已经是「不做」")
        for reply in ["", "  ", "谢谢！", "收到。", "Thanks"] { #expect(RequirementCards.isSmallTalk(reply)) }
        #expect(!RequirementCards.isSmallTalk("谢谢，另外导出还要带表头"))
    }

    @Test func newFieldsAreWrittenAndReadBack() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("requirement-flow-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = RequirementArchive(root: root) { try FileManager.default.removeItem(at: $0) }
        let parent = UUID()
        let saved = Requirement(number: 4, title: "补一句", kind: .supplement, parentID: parent,
                                sessions: [RequirementSession(id: "s1", directory: "/work/robot", startedAt: now)],
                                planDecision: .skipped, status: .accepted, createdAt: now)
        let stored = try archive.write(saved, previous: nil)
        #expect(archive.read().requirements.map(\.requirement) == [saved])
        #expect(archive.plan(in: stored.folder) == nil)
        try Data("  \n".utf8).write(to: stored.folder.appendingPathComponent("plan.md"))
        #expect(archive.plan(in: stored.folder) == nil)
        try Data("# 方案\n".utf8).write(to: stored.folder.appendingPathComponent("plan.md"))
        #expect(archive.plan(in: stored.folder) == "# 方案\n")
        // Written before kinds: a feature.
        let old = #"{"id":"\#(UUID().uuidString)","number":5,"createdAt":"2027-01-01T00:00:00Z","status":"new"}"#
        try FileManager.default.createDirectory(at: archive.folder(for: 5), withIntermediateDirectories: true)
        try Data(old.utf8).write(to: archive.folder(for: 5).appendingPathComponent("requirement.json"))
        let read = try #require(archive.read().requirements.first { $0.requirement.number == 5 }?.requirement)
        #expect(read.kind == .feature)
        #expect(read.sessions.isEmpty)
        #expect(read.planDecision == nil)
    }
}
