import BellCore
import Foundation
import Testing
@testable import AgentBell

/// What is typed on the tasks page and not yet saved outlives closing, folding and leaving
/// the page; a write that fails is said, not only logged.
@MainActor
struct TaskDraftKeepingTests {
    @Test func outcomesBeingConfirmedSurviveLeavingTheTab() {
        let state = PanelState()
        let task = DevTask(title: "照片分享", createdAt: Date())
        state.openTask(task.id)
        state.taskForms[task.id, default: TaskFormDraft()].issueOutcomes[3] = "改了缓存的过期时间"
        state.taskForms[task.id, default: TaskFormDraft()].reviewOutcomes[1] = "第 1 条已改"

        state.show(.reference, of: task)
        _ = state.cancelTaskForm(in: task)
        state.showTasks(false)
        state.openTask(task.id)

        #expect(state.taskForms[task.id]?.issueOutcomes[3] == "改了缓存的过期时间")
        #expect(state.taskForms[task.id]?.reviewOutcomes[1] == "第 1 条已改")
    }

    @Test func detailTabsCycleRoundTheEnd() {
        let state = PanelState()
        let task = DevTask(title: "照片分享", createdAt: Date())
        state.show(.reference, of: task)
        state.cycleDetailTab(of: task, by: 1)
        #expect(state.detailTab(of: task) == .sessions)
        state.cycleDetailTab(of: task, by: -1)
        #expect(state.detailTab(of: task) == .reference)
    }

    @Test func closingTheMergeRequestFormKeepsWhatWasTyped() throws {
        let root = try Self.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let requests = TaskMergeRequests(tasks: TaskStore(root: root))
        let key = DeliveryKey(task: UUID(), repository: "photos")
        let draft = MergeRequestPublisher.Draft(title: "照片分享", description: "", targetBranch: "develop",
                                                assignees: ["zhangsan"], reviewers: ["lisi"], pushFirst: false)

        requests.close(key, keeping: draft, typedIn: "/tmp/photos")
        #expect(requests.savedDrafts[key] == draft)
        #expect(requests.draftDirectories[key] == "/tmp/photos")

        // Closed with nothing to keep, an earlier draft stays as it was.
        requests.close(key)
        #expect(requests.savedDrafts[key] == draft)
    }

    @Test func aFailedSaveIsSaidUntilARetryGoesThrough() throws {
        let base = try Self.folder()
        defer { try? FileManager.default.removeItem(at: base) }
        // A file where the tasks folder should be: nothing can be written under it.
        let blocker = base.appendingPathComponent("blocked")
        try Data().write(to: blocker)
        let tasks = TaskStore(root: blocker.appendingPathComponent("Tasks", isDirectory: true))

        tasks.add(title: "照片分享")
        tasks.saveNow()
        #expect(tasks.saveFailure != nil)

        try FileManager.default.removeItem(at: blocker)
        tasks.retrySave()
        #expect(tasks.saveFailure == nil)
    }

    private static func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("bell-tasks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
