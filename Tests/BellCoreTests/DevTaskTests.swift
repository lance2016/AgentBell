import Foundation
import Testing
@testable import BellCore

struct DevTaskTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func session(_ id: String, cwd: String, root: String, branch: String?) -> Session {
        Session(id: id, pid: 1, cwd: cwd, project: ProjectInfo(root: root, branch: branch),
                startedAt: now, state: .idle, stateSince: now)
    }

    private var web: Session {
        session("web-1", cwd: "/work/robot-web-share", root: "/work/robot-web", branch: "feat/photo-share-ui")
    }

    private var api: Session {
        session("api-1", cwd: "/work/robot-api-share", root: "/work/robot-api", branch: "feat/photo-share-api")
    }

    @Test func workspaceTakesProjectDirectoryBranchAndSession() {
        let workspace = TaskWorkspace(session: web, at: now)
        #expect(workspace.projectName == "robot-web")
        #expect(workspace.cwd == "/work/robot-web-share")
        #expect(workspace.branch == "feat/photo-share-ui")
        #expect(workspace.sessionID == "web-1")
        #expect(workspace.resumeCommand == "cd '/work/robot-web-share' && claude --resume web-1")
    }

    @Test func deliversFromTheWorktreeTheSessionMovedTo() throws {
        // Launched in the main checkout on main, then moved into a worktree it made.
        var moved = session("tts-1", cwd: "/work/robot", root: "/work/robot", branch: "main")
        let task = DevTask(title: "记录 TTS", createdAt: now).linking(TaskWorkspace(session: moved, at: now))
        #expect(task.recentDirectories == ["/work/robot"])

        moved.checkout = "/work/robot-tts"
        moved.project = ProjectInfo(root: "/work/robot", branch: "feat/tts", worktree: "/work/robot-tts")
        let following = task.following(moved)
        let workspace = try #require(following.workspaces.first)
        // Resumed where it was launched, delivered from where the work is.
        #expect(workspace.cwd == "/work/robot")
        #expect(workspace.workDirectory == "/work/robot-tts")
        #expect(workspace.branch == "feat/tts")
        #expect(workspace.linkedAt == now)
        #expect(following.recentDirectories == ["/work/robot-tts"])
        #expect(following.recentDirectories(in: "robot") == ["/work/robot-tts"])
        // A session the task does not hold changes nothing.
        #expect(task.following(api) == task)
        #expect(following.following(moved) == following)
    }

    @Test func aWorktreePickedByHandWinsUntilCleared() throws {
        var moved = session("tts-1", cwd: "/work/robot", root: "/work/robot", branch: "main")
        let task = DevTask(title: "记录 TTS", createdAt: now).linking(TaskWorkspace(session: moved, at: now))
        let launched = try #require(task.workspaces.first)

        let pinned = task.pinning("/work/robot-tts", for: launched)
        #expect(pinned.workspaces.first?.workDirectory == "/work/robot-tts")
        #expect(pinned.workspaces.first?.cwd == "/work/robot")
        // The session moving elsewhere later does not undo the pick.
        moved.checkout = "/work/robot-other"
        moved.project = ProjectInfo(root: "/work/robot", branch: "feat/other", worktree: "/work/robot-other")
        #expect(pinned.following(moved).workspaces.first?.workDirectory == "/work/robot-tts")
        // Cleared, it follows the session again.
        let cleared = pinned.following(moved).pinning(nil, for: try #require(pinned.workspaces.first))
        #expect(cleared.workspaces.first?.workDirectory == "/work/robot-other")
        // Pinning the launch folder itself is a pick too.
        #expect(cleared.pinning("/work/robot", for: try #require(cleared.workspaces.first)).workspaces.first?.workDirectory == "/work/robot")
    }

    @Test func aLinkedSessionStartsATaskThatWasWaiting() {
        let waiting = DevTask(title: "分享照片", status: .todo, createdAt: now)
        #expect(waiting.linking(TaskWorkspace(session: web, at: now)).status == .inProgress)
        // A folder alone is not work started.
        let folder = TaskWorkspace(directory: "/work/robot-web", project: ProjectInfo(root: "/work/robot-web", branch: nil), at: now)
        #expect(waiting.linking(folder).status == .todo)
        // What the user set stays.
        for status in [DevTask.Status.paused, .done, .cancelled] {
            let set = DevTask(title: "分享照片", status: status, createdAt: now)
            #expect(set.linking(TaskWorkspace(session: web, at: now)).status == status)
        }
    }

    @Test func untouchedUntilWorkIsRecorded() {
        let fresh = DevTask(title: "导出 CSV", note: "需求 R-0001", createdAt: now)
        #expect(fresh.isUntouched)
        // A folder picked for it is not work yet.
        let folder = TaskWorkspace(directory: "/work/robot-web", project: ProjectInfo(root: "/work/robot-web", branch: nil), at: now)
        #expect(fresh.linking(folder).isUntouched)
        #expect(!fresh.linking(TaskWorkspace(session: web, at: now)).isUntouched)
        #expect(!fresh.addingIssue(TaskIssue(title: "按钮错位", createdAt: now)).isUntouched)
    }

    @Test func readsWorkspacesSavedBeforeCheckoutsWereKept() throws {
        let saved = #"{"projectRoot":"/work/robot","cwd":"/work/robot","branch":"main","sessionID":"s1","linkedAt":0}"#
        let workspace = try JSONDecoder().decode(TaskWorkspace.self, from: Data(saved.utf8))
        #expect(workspace.checkout == nil)
        #expect(workspace.workDirectory == "/work/robot")
    }

    @Test func resumeCommandQuotesDirectoryAndUnsafeID() {
        let odd = session("a b", cwd: "/work/it's here", root: "/work/x", branch: nil)
        #expect(TaskWorkspace(session: odd, at: now).resumeCommand
            == #"cd '/work/it'\''s here' && claude --resume 'a b'"#)
        // The session's own command is unchanged by sharing the code.
        #expect(odd.resumeInDirectoryCommand == TaskWorkspace(session: odd, at: now).resumeCommand)
    }

    @Test func oneTaskHoldsSeveralWorkspaces() {
        let task = DevTask(title: "照片分享", createdAt: now)
            .linking(TaskWorkspace(session: web, at: now))
            .linking(TaskWorkspace(session: api, at: now))
        #expect(task.workspaces.map(\.projectName) == ["robot-web", "robot-api"])
        #expect(task.contains(sessionID: "api-1"))
        #expect(!task.contains(sessionID: "other"))
    }

    @Test func linkingAgainInSameDirectoryKeepsEverySession() {
        let second = session("web-2", cwd: web.cwd, root: web.project.root, branch: "feat/photo-share-ui-2")
        let third = session("web-3", cwd: web.cwd, root: web.project.root, branch: "feat/photo-share-ui-3")
        let task = DevTask(title: "照片分享", createdAt: now)
            .linking(TaskWorkspace(session: web, at: now))
            .linking(TaskWorkspace(session: api, at: now))
            .linking(TaskWorkspace(session: second, at: now.addingTimeInterval(60)))
            .linking(TaskWorkspace(session: third, at: now.addingTimeInterval(120)))
        #expect(task.sessions.map(\.sessionID) == ["web-1", "api-1", "web-2", "web-3"])
        #expect(["web-1", "web-2", "web-3"].allSatisfy(task.contains(sessionID:)))
        // One workspace per directory, holding its latest session.
        #expect(task.workspaces.map(\.sessionID) == ["web-3", "api-1"])
        #expect(task.workspaces[0].branch == "feat/photo-share-ui-3")
        #expect(task.earlierSessions(in: web.cwd).map(\.sessionID) == ["web-2", "web-1"])
        #expect(task.earlierSessions(in: api.cwd).isEmpty)
    }

    @Test func linkingTheSameSessionAgainRefreshesIt() {
        let moved = session("web-1", cwd: web.cwd, root: web.project.root, branch: "feat/other")
        let task = DevTask(title: "照片分享", createdAt: now)
            .linking(TaskWorkspace(session: web, at: now))
            .linking(TaskWorkspace(session: moved, at: now.addingTimeInterval(60)))
        #expect(task.sessions.count == 1)
        #expect(task.sessions[0].branch == "feat/other")
    }

    @Test func linkingLeavesTheOriginalUntouched() {
        let original = DevTask(title: "照片分享", createdAt: now)
        _ = original.linking(TaskWorkspace(session: web, at: now))
        #expect(original.sessions.isEmpty)
    }

    @Test func unlinkingRemovesTheDirectoryWithAllItsSessions() {
        let later = session("web-2", cwd: web.cwd, root: web.project.root, branch: nil)
        let task = DevTask(title: "照片分享", createdAt: now)
            .linking(TaskWorkspace(session: web, at: now))
            .linking(TaskWorkspace(session: api, at: now))
            .linking(TaskWorkspace(session: later, at: now))
            .addingIssue(TaskIssue(title: "超时", createdAt: now))
            .updatingIssue(1) { $0.handled(by: "web-2").handled(by: "api-1") }
            .unlinking(workspace: web.cwd)
        #expect(task.sessions.map(\.sessionID) == ["api-1"])
        #expect(task.issues.first?.sessionIDs == ["api-1"])
    }

    @Test func unlinkingOneSessionKeepsTheRestOfItsDirectory() {
        let later = session("web-2", cwd: web.cwd, root: web.project.root, branch: nil)
        let task = DevTask(title: "照片分享", createdAt: now)
            .linking(TaskWorkspace(session: web, at: now))
            .linking(TaskWorkspace(session: api, at: now))
            .linking(TaskWorkspace(session: later, at: now))
            .addingIssue(TaskIssue(title: "超时", createdAt: now))
            .updatingIssue(1) { $0.handled(by: "web-2").handled(by: "web-1") }
        let unlinked = task.unlinking(sessionID: "web-2")
        #expect(unlinked.sessions.map(\.sessionID) == ["web-1", "api-1"])
        #expect(unlinked.issues.first?.sessionIDs == ["web-1"])
        #expect(unlinked.purpose(ofSession: "web-2") == nil)
        #expect(DevTask.changeSummary(from: task, to: unlinked) == "移除了会话")
        // The last session in a directory takes the directory with it.
        #expect(unlinked.unlinking(sessionID: "api-1").workspaces.map(\.cwd) == [web.cwd])
    }

    @Test func searchMatchesTitleProjectAndBranch() {
        let task = DevTask(title: "照片分享", nextStep: "前端还差失败提示", createdAt: now)
            .linking(TaskWorkspace(session: web, at: now))
        #expect(task.matches("照片"))
        #expect(task.matches("ROBOT-WEB"))
        #expect(task.matches("photo-share-ui"))
        #expect(task.matches("  "))
        #expect(!task.matches("robot-api"))
        // What is written in the task is searched too.
        #expect(task.matches("失败提示"))
    }

    @Test func listOrderPutsWorkInProgressFirstAndDoneLast() {
        let done = DevTask(title: "done", status: .done, createdAt: now.addingTimeInterval(30))
        let oldTodo = DevTask(title: "old todo", createdAt: now)
        let newTodo = DevTask(title: "new todo", createdAt: now.addingTimeInterval(20))
        let doing = DevTask(title: "doing", status: .inProgress, createdAt: now.addingTimeInterval(-100))
        #expect(DevTask.listOrder([done, oldTodo, newTodo, doing]).map(\.title)
            == ["doing", "new todo", "old todo", "done"])
    }

    @Test func pausedComesAfterToDoAndCancelledAfterDone() {
        let cancelled = DevTask(title: "cancelled", status: .cancelled, createdAt: now.addingTimeInterval(40))
        let done = DevTask(title: "done", status: .done, createdAt: now)
        let paused = DevTask(title: "paused", status: .paused, createdAt: now.addingTimeInterval(30))
        let todo = DevTask(title: "todo", createdAt: now)
        #expect(DevTask.listOrder([cancelled, done, paused, todo]).map(\.title)
            == ["todo", "paused", "done", "cancelled"])
    }

    @Test func onlyToDoAndInProgressAreActiveAndOnlyDoneAndCancelledAreClosed() {
        #expect(DevTask.Status.allCases.filter(\.isActive) == [.todo, .inProgress])
        #expect(DevTask.Status.allCases.filter(\.isClosed) == [.done, .cancelled])
    }

    @Test func aNewIssueReopensAPausedDoneOrCancelledTaskButLeavesToDo() {
        let issue = TaskIssue(title: "超时", createdAt: now)
        for status in [DevTask.Status.paused, .done, .cancelled] {
            #expect(DevTask(title: "照片分享", status: status, createdAt: now).addingIssue(issue).status == .inProgress)
        }
        #expect(DevTask(title: "照片分享", status: .todo, createdAt: now).addingIssue(issue).status == .todo)
    }

    // MARK: - What changed

    @Test func changeNamesTheFieldEdited() {
        let task = DevTask(title: "照片分享", createdAt: now)
        var edited = task
        edited.note = "背景"
        #expect(DevTask.changeSummary(from: task, to: edited) == "修改了说明")
        edited = task
        edited.nextStep = "写测试"
        #expect(DevTask.changeSummary(from: task, to: edited) == "修改了下一步")
        edited = task
        edited.title = "相册分享"
        #expect(DevTask.changeSummary(from: task, to: edited) == "修改了标题")
    }

    @Test func changeOfStatusSaysTheNewOne() {
        let task = DevTask(title: "照片分享", status: .inProgress, createdAt: now)
        var done = task
        done.status = .done
        #expect(DevTask.changeSummary(from: task, to: done) == "标为已完成")
    }

    @Test func newIssueAndLinkedSessionAreNamed() {
        let task = DevTask(title: "照片分享", status: .inProgress, createdAt: now)
        #expect(DevTask.changeSummary(from: task, to: task.addingIssue(TaskIssue(title: "超时", createdAt: now)))
            == "记了问题")
        #expect(DevTask.changeSummary(from: task, to: task.linking(TaskWorkspace(session: web, at: now)))
            == "关联了会话")
    }

    @Test func mergeRequestSubmittedOrUnlinkedIsNamed() {
        var task = DevTask(title: "照片分享", createdAt: now)
        var submitted = task.settingMergeRequest(TaskMergeRequest(url: "https://git.example.com/a/b/-/merge_requests/1",
                                                                  sourceBranch: "feat/x", targetBranch: "main", at: now))
        #expect(DevTask.changeSummary(from: task, to: submitted) == "提交了 MR")
        task = submitted
        submitted = submitted.settingMergeRequest(nil)
        #expect(DevTask.changeSummary(from: task, to: submitted) == "解除了 MR 关联")
    }

    @Test func noChangeSaysNothing() {
        let task = DevTask(title: "照片分享", createdAt: now)
        #expect(DevTask.changeSummary(from: task, to: task) == nil)
    }

    @Test func statusesHaveTheirNames() {
        #expect(DevTask.Status.allCases.map(\.title) == ["待开始", "进行中", "已搁置", "已完成", "已取消"])
    }
}
