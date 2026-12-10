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
