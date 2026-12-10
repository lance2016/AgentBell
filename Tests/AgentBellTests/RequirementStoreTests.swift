import BellCore
import Foundation
import Testing
@testable import AgentBell

@MainActor
struct RequirementStoreTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("requirement-store-\(UUID().uuidString)", isDirectory: true)

    func source() -> RequirementSource {
        RequirementSource(kind: .manual, capturedAt: Date(), capturedBy: RequirementStore.me)
    }

    @Test func addsNumbersAndWritesWithTheOriginal() throws {
        let store = RequirementStore(root: root)
        store.load(watching: false)
        let first = store.add(RequirementDraft(title: "导出 CSV", body: RequirementBody()), reporter: nil, source: source(),
                              original: "原话一", actor: RequirementStore.me, event: "手工录入")
        let second = store.add(.untidied("记住密码"), reporter: RequirementPerson(name: "张三"), source: source(),
                               original: nil, actor: RequirementStore.me, event: "粘贴导入")
        #expect(first.code == "R-0001")
        #expect(second.code == "R-0002")
        #expect(second.needsTidying)
        #expect(first.events.map(\.text) == ["手工录入"])
        store.saveNow()

        let again = RequirementStore(root: root)
        again.load(watching: false)
        #expect(again.requirements.map(\.title) == ["导出 CSV", "记住密码"])
        let reread = try #require(again.requirement(number: 1))
        #expect(again.original(of: reread.sources[0], in: reread) == "原话一")
        #expect(again.newCount == 2)
        // Numbers keep counting from what is on disk.
        let third = again.add(.untidied("第三条"), reporter: nil, source: source(), original: nil,
                              actor: RequirementStore.me, event: "手工录入")
        #expect(third.number == 3)
    }

    @Test func statusAndTasksLeaveAHistory() throws {
        let store = RequirementStore(root: root)
        store.load(watching: false)
        let requirement = store.add(.untidied("导出"), reporter: nil, source: source(), original: nil,
                                    actor: RequirementStore.me, event: "手工录入")
        let task = UUID()
        store.link(task: task, title: "导出 CSV", to: requirement.id, made: true)
        var current = try #require(store.requirement(requirement.id))
        #expect(current.status == .accepted)
        #expect(store.requirements(linkedTo: task).map(\.id) == [requirement.id])
        store.setStatus(.rejected, of: requirement.id, reason: "重复")
        current = try #require(store.requirement(requirement.id))
        #expect(current.rejectReason == "重复")
        #expect(current.events.map(\.text) == ["手工录入", "转成开发任务「导出 CSV」", "状态改为「不做」：重复"])
    }

    @Test func aDeletedTaskIsForgottenWithANote() throws {
        let store = RequirementStore(root: root)
        store.load(watching: false)
        let requirement = store.add(.untidied("导出"), reporter: nil, source: source(), original: nil,
                                    actor: RequirementStore.me, event: "手工录入")
        let task = UUID()
        store.link(task: task, title: "导出 CSV", to: requirement.id, made: true)
        store.forget(task: task, title: "导出 CSV")
        let current = try #require(store.requirement(requirement.id))
        #expect(current.taskIDs.isEmpty)
        #expect(current.status == .accepted)
        #expect(current.events.last?.text == "开发任务「导出 CSV」已删除")
        // A task it never had leaves it alone.
        store.forget(task: UUID(), title: "别的")
        #expect(store.requirement(requirement.id)?.events.count == current.events.count)
    }

    @Test func removingATaskTellsWhoListens() {
        let tasks = TaskStore(root: root.appendingPathComponent("Tasks", isDirectory: true))
        var removed: [String] = []
        tasks.onRemove = { removed.append($0.title) }
        let task = tasks.add(title: "导出 CSV")
        tasks.remove(task!.id)
        tasks.remove(UUID())
        #expect(removed == ["导出 CSV"])
    }

    @Test func readingBackWhatWasWrittenKeepsTheTypedText() throws {
        let store = RequirementStore(root: root)
        store.load(watching: false)
        let requirement = store.add(.untidied("导出"), reporter: nil, source: source(), original: nil,
                                    actor: RequirementStore.me, event: "手工录入")
        store.update(requirement.id) { current in
            var next = current
            next.title = "导出 "
            return next
        }
        store.saveNow()
        store.reload()
        #expect(store.requirement(requirement.id)?.title == "导出 ")
    }

    @Test func expiredDraftsAreWithdrawnAndReturned() throws {
        let archive = RequirementArchive(root: root)
        let old = Requirement(number: 5, title: "老草稿", status: .draft,
                              createdAt: Date().addingTimeInterval(-DraftReminder.lifetime - 60))
        let fresh = Requirement(number: 6, title: "新草稿", status: .draft, createdAt: Date())
        try archive.write(old, previous: nil)
        try archive.write(fresh, previous: nil)
        let store = RequirementStore(root: root)
        store.load(watching: false)
        // Loading leaves them: the sweep withdraws them, so their reporters hear of it.
        #expect(store.requirement(number: 5)?.status == .draft)
        let withdrawn = store.withdrawExpiredDrafts()
        #expect(withdrawn.map(\.number) == [5])
        #expect(withdrawn.first?.status == .withdrawn)
        #expect(store.requirement(number: 6)?.status == .draft)
        #expect(store.withdrawExpiredDrafts().isEmpty)
    }

    @Test func findsTheRequirementACardWasAbout() {
        let store = RequirementStore(root: root)
        store.load(watching: false)
        let requirement = store.add(.untidied("导出"), status: .draft, reporter: nil, source: source(), original: nil,
                                    actor: "机器人", event: "草稿")
        store.update(requirement.id) { current in
            var next = current
            next.cardMessageIDs.append("om_card")
            return next
        }
        #expect(store.requirement(card: "om_card")?.id == requirement.id)
        #expect(store.requirement(card: "om_other") == nil)
    }
}

struct FeishuPermissionTests {
    @Test func peopleSavedBeforePermissionsKeepWhatTheyCouldDo() throws {
        let data = Data(#"[{"id":"ou_1","name":"张三"},{"id":"ou_2","name":"李四","capabilities":["requirements","unknown"]}]"#.utf8)
        let people = try JSONDecoder().decode([FeishuChannel.Person].self, from: data)
        #expect(people[0].capabilities == RemoteCapability.legacy)
        #expect(people[1].capabilities == [.requirements])
        let again = try JSONDecoder().decode([FeishuChannel.Person].self, from: JSONEncoder().encode(people))
        #expect(again == people)
    }

    @Test func nobodySavedBeforeAdminsIsOne() throws {
        let data = Data(#"[{"id":"ou_1","name":"张三","capabilities":["chat"]}]"#.utf8)
        var people = try JSONDecoder().decode([FeishuChannel.Person].self, from: data)
        #expect(!people[0].isAdmin)
        people[0].isAdmin = true
        #expect(try JSONDecoder().decode([FeishuChannel.Person].self, from: JSONEncoder().encode(people))[0].isAdmin)
    }

    @MainActor
    @Test func requirementsHaveTheirOwnShortcut() {
        #expect(!PanelController.shortcutPages.contains(.requirements))
        #expect(PanelController.shortcutPages.first == .messages)
        // ⌘1–⌘5 are the work pages, never taken for a turned-off tool.
        for number in 1..<PanelController.firstToolShortcut {
            #expect(PanelController.toolPage(forShortcut: number) == nil)
        }
        #expect(PanelController.firstToolShortcut == 6)
        #expect(PanelController.toolPage(forShortcut: 6) == .messages)
        #expect(ToolVisibility.shared.isShown(.requirements))
        #expect(!ToolPage.requirements.isTool)
    }
}

@MainActor
struct RequirementFlowStoreTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("requirement-flow-\(UUID().uuidString)", isDirectory: true)

    func store() -> RequirementStore {
        let store = RequirementStore(root: root.appendingPathComponent("Requirements", isDirectory: true))
        store.load(watching: false)
        return store
    }

    func add(_ store: RequirementStore, _ title: String, kind: Requirement.Kind? = nil, parent: UUID? = nil) -> Requirement {
        store.add(RequirementDraft(title: title, body: RequirementBody(expectation: "能用"), kind: kind), parent: parent,
                  reporter: RequirementPerson(name: "李四"),
                  source: RequirementSource(kind: .manual, capturedAt: Date(), capturedBy: RequirementStore.me),
                  original: nil, actor: RequirementStore.me, event: "手工录入")
    }

    @Test func kindsComeFromTheDraftOrTheParent() {
        let store = store()
        #expect(add(store, "导出").kind == .feature)
        #expect(add(store, "闪退", kind: .bug).kind == .bug)
        let parent = add(store, "导出 CSV")
        let supplement = add(store, "也要 Excel", kind: .bug, parent: parent.id)
        #expect(supplement.kind == .supplement)
        #expect(supplement.parentID == parent.id)
        store.setKind(.feature, of: supplement.id)
        #expect(store.requirement(supplement.id)?.parentID == nil)
        store.setStatus(.accepted, of: supplement.id)
        store.setKind(.supplement, of: supplement.id)
        // Taken on only by merging it or handing it over.
        #expect(store.requirement(supplement.id)?.status == .new)
        store.setParent(parent.id, of: supplement.id)
        #expect(store.supplements(of: parent.id).map(\.id) == [supplement.id])
        #expect(store.requirement(supplement.id)?.events.last?.text == "补充给 \(parent.code)")
    }

    @Test func aMergedSupplementClosesWithItsRequirement() throws {
        let store = store()
        let parent = add(store, "导出 CSV")
        let supplement = add(store, "也要 Excel", parent: parent.id)
        store.mergeSupplement(supplement.id)
        #expect(try #require(store.requirement(parent.id)).body.notes.hasPrefix("补充 \(supplement.code)，李四：也要 Excel"))
        #expect(store.requirement(supplement.id)?.status == .accepted)
        store.setStatus(.done, of: parent.id)
        let closed = try #require(store.requirement(supplement.id))
        #expect(closed.status == .done)
        #expect(closed.events.last?.text == "原需求 \(parent.code) 已完成")
    }

    @Test func sessionsPlansAndBriefs() throws {
        let store = store()
        let feature = add(store, "导出 CSV")
        store.recordSession(RequirementSession(id: "s1", directory: "/work/robot", startedAt: Date()), of: feature.id)
        #expect(store.requirement(feature.id)?.events.last?.text == "开始写技术方案，在 /work/robot")
        let written = try #require(try store.writeBrief(for: feature.id, directory: "/work/robot", branch: nil, feedback: nil))
        #expect(written.brief.path.hasPrefix(written.folder.path + "/briefs/"))
        #expect(try String(contentsOf: written.brief, encoding: .utf8).hasPrefix("# 技术方案：导出 CSV"))
        #expect(store.plan(of: feature.id) == nil)
        try Data("# 方案\n".utf8).write(to: try #require(store.planURL(of: feature.id)))
        store.reload()
        #expect(store.plan(of: feature.id) == "# 方案\n")
        store.decidePlan(.approved, of: feature.id)
        store.decidePlan(.approved, of: feature.id)
        #expect(store.requirement(feature.id)?.events.filter { $0.text == "方案通过" }.count == 1)
    }

    @Test func aSessionWritesARequirementUp() throws {
        let store = store()
        let made = store.add(.untidied("导出报表"), status: .accepted, reporter: nil,
                             source: RequirementSource(kind: .manual, capturedAt: Date(), capturedBy: RequirementStore.me),
                             original: "要导出报表",
                             actor: RequirementStore.me, event: "让 Claude 整理")
        let doc = "https://example.feishu.cn/docx/AbCd123"
        let documents = store.addDocuments([doc, doc], to: made.id)
        #expect(documents == [IntakeBrief.Document(url: doc, file: "2-feishu-doc.md")])
        #expect(store.addDocuments([doc], to: made.id).isEmpty)
        #expect(store.addDocuments(["https://other.feishu.cn/docx/AbCd123"], to: made.id).isEmpty)
        let kept = try #require(store.requirement(made.id)?.sources.last)
        #expect(kept.kind == RequirementSource.Kind.feishuDoc && kept.link == doc && kept.snapshot == "2-feishu-doc.md")

        let session = RequirementSession(id: "s1", directory: "/work/robot", startedAt: Date())
        store.recordSession(session, of: made.id, event: "Claude 会话在整理")
        store.recordSession(session, of: made.id, event: "Claude 会话在整理")
        #expect(store.requirement(made.id)?.sessions.map(\.id) == ["s1"])
        #expect(store.requirement(made.id)?.events.last?.text == "Claude 会话在整理，在 /work/robot")
        #expect(store.requirements(withSession: "s1").map(\.id) == [made.id])

        let written = try #require(try store.writeIntakeBrief(for: made.id, origin: .words("要导出报表"), documents: documents))
        let brief = try String(contentsOf: written.brief, encoding: .utf8)
        #expect(brief.hasPrefix("# 整理需求：导出报表"))
        #expect(brief.contains(written.folder.appendingPathComponent("sources/2-feishu-doc.md").path))

        // The session rewrites requirement.md; the store reads it back.
        let document = written.folder.appendingPathComponent(RequirementArchive.documentName)
        try Data("# 按月导出报表\n\n## 期望\n\n每月一号导出上月报表\n".utf8).write(to: document)
        store.reload()
        #expect(store.requirement(made.id)?.title == "按月导出报表")
        #expect(store.requirement(made.id)?.body.expectation == "每月一号导出上月报表")
    }

    @Test func tasksMadeFromAPlan() throws {
        let store = store()
        let tasks = TaskStore(root: root.appendingPathComponent("Tasks", isDirectory: true))
        let feature = add(store, "导出 CSV")
        store.saveNow()
        try Data("# 方案\n".utf8).write(to: try #require(store.planURL(of: feature.id)))
        store.reload()
        let made = RequirementWork.makeTasks(["后端接口", "前端按钮"], for: feature.id, requirements: store, tasks: tasks)
        #expect(made.map(\.title) == ["后端接口", "前端按钮"])
        let note = try #require(made.first?.note)
        #expect(note.hasPrefix("需求 \(feature.code)：导出 CSV\n技术方案：`"))
        #expect(note.contains("plan.md`\n本任务：后端接口\n\n期望：能用"))
        #expect(store.requirement(feature.id)?.taskIDs == made.map(\.id))
        #expect(store.requirement(feature.id)?.status == .accepted)
        // An untitled one only while it has none.
        #expect(RequirementWork.makeTasks([], for: feature.id, requirements: store, tasks: tasks).isEmpty)
        let single = add(store, "导入")
        let one = RequirementWork.makeTasks([], for: single.id, requirements: store, tasks: tasks)
        #expect(one.map(\.title) == ["导入"])
        #expect(one.first?.note == "需求 \(single.code)：导入\n\n期望：能用")
    }

    @Test func aSupplementHandedToATaskBecomesAnIssue() throws {
        let store = store()
        let tasks = TaskStore(root: root.appendingPathComponent("Tasks", isDirectory: true))
        let parent = add(store, "导出 CSV")
        let task = try #require(RequirementWork.makeTasks([], for: parent.id, requirements: store, tasks: tasks).first)
        let supplement = add(store, "也要 Excel", parent: parent.id)
        let number = try #require(RequirementWork.handOver(supplement.id, to: task.id, requirements: store, tasks: tasks))
        let issue = try #require(tasks.task(task.id)?.issues.first { $0.number == number })
        #expect(issue.title == "也要 Excel")
        #expect(issue.source == .request)
        #expect(issue.detail == "期望：能用\n\n来自需求 \(supplement.code)，李四提出")
        let handed = try #require(store.requirement(supplement.id))
        #expect(handed.status == .accepted)
        #expect(handed.taskIDs == [task.id])
        #expect(handed.events.last?.text == "记到开发任务「导出 CSV」的问题 \(number)")
    }
}
