import Foundation
import Testing
@testable import BellCore

struct TaskIssueTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeRoot() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("bell-issues-\(UUID().uuidString)")
    }

    /// Removes for real instead of filling the Trash with test files.
    private func archive(_ root: URL) -> TaskArchive {
        TaskArchive(root: root) { try FileManager.default.removeItem(at: $0) }
    }

    private func issuesFolder(_ stored: StoredTask) -> URL {
        TaskArchive.issuesFolder(in: stored.folder)
    }

    private func files(in folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    // MARK: - Restoring

    @Test func restoringPutsBackTextAndStatusButKeepsAttachmentsAndSessions() {
        let snapshot = TaskIssue(title: "登录超时", detail: "连续点两次", links: ["https://a"],
                                 attachments: ["1-log.txt"], createdAt: now)
        var edited = snapshot.setting(.dropped, reason: "不复现", at: now).handled(by: "s-1")
        edited.title = "改坏的标题"
        edited.detail = ""
        edited.links = []
        edited.attachments = ["1-log.txt", "1-shot.png"]

        let restored = edited.restoring(snapshot)
        #expect(restored.title == "登录超时")
        #expect(restored.detail == "连续点两次")
        #expect(restored.links == ["https://a"])
        #expect(restored.status == .open)
        #expect(restored.reason.isEmpty)
        #expect(restored.attachments == ["1-log.txt", "1-shot.png"])
        #expect(restored.sessionIDs == ["s-1"])
        // Nothing but attachments or sessions changed: nothing to put back.
        #expect(snapshot.handled(by: "s-2").restoring(snapshot) == snapshot.handled(by: "s-2"))
    }

    // MARK: - Recording

    @Test func pastedTextGivesTitleAndDetail() {
        let issue = TaskIssue(text: "\n  登录超时  \n复现：连续点两次\n\n日志见附件\n", createdAt: now)
        #expect(issue.title == "登录超时")
        #expect(issue.detail == "复现：连续点两次\n\n日志见附件")
        #expect(issue.status == .open)
    }

    @Test func aFirstLineTooLongForATitleStaysWholeInTheDetail() {
        let line = String(repeating: "长", count: 100)
        let issue = TaskIssue(text: line, createdAt: now)
        #expect(issue.title.count == TaskIssue.maxTitleLength + 1)
        #expect(issue.title.hasSuffix("…"))
        #expect(issue.detail == line)
    }

    @Test func issuesAreNumberedInOrder() {
        let task = DevTask(title: "照片分享", createdAt: now)
            .addingIssue(TaskIssue(title: "一", createdAt: now))
            .addingIssue(TaskIssue(title: "二", createdAt: now))
        #expect(task.issues.map(\.number) == [1, 2])
        let afterRemoval = task.removingIssue(2).addingIssue(TaskIssue(title: "三", createdAt: now))
        #expect(afterRemoval.issues.map(\.number) == [1, 2])
        #expect(task.removingIssue(1).addingIssue(TaskIssue(title: "三", createdAt: now)).issues.map(\.number) == [2, 3])
    }

    @Test func aNewIssueTakesADoneTaskBackToInProgress() {
        let done = DevTask(title: "照片分享", status: .done, createdAt: now)
        #expect(done.addingIssue(TaskIssue(title: "线上 bug", createdAt: now)).status == .inProgress)
        let todo = DevTask(title: "照片分享", status: .todo, createdAt: now)
        #expect(todo.addingIssue(TaskIssue(title: "补充", createdAt: now)).status == .todo)
    }

    @Test func reopeningAnIssueReopensADoneTask() {
        var task = DevTask(title: "照片分享", createdAt: now)
            .addingIssue(TaskIssue(title: "一", createdAt: now))
            .updatingIssue(1) { $0.setting(.resolved, at: now) }
        task.status = .done
        #expect(task.updatingIssue(1) { $0.setting(.open, at: now) }.status == .inProgress)
        #expect(task.updatingIssue(1) { var issue = $0; issue.title = "改名"; return issue }.status == .done)
    }

    @Test func statusChangesKeepCloseTimeAndReason() {
        let later = now.addingTimeInterval(3600)
        let issue = TaskIssue(title: "一", createdAt: now)
        let dropped = issue.setting(.dropped, reason: "不复现", at: later)
        #expect(dropped.closedAt == later)
        #expect(dropped.reason == "不复现")
        #expect(!dropped.needsReason)
        #expect(issue.setting(.dropped, at: later).needsReason)
        let resolved = dropped.setting(.resolved, at: later.addingTimeInterval(60))
        #expect(resolved.reason.isEmpty)
        #expect(resolved.closedAt == later.addingTimeInterval(60))
        #expect(resolved.setting(.open, at: later).closedAt == nil)
    }

    @Test func searchFindsWordsInIssuesAndTheTaskBody() {
        let task = DevTask(title: "照片分享", note: "依赖相册权限", nextStep: "补失败提示", createdAt: now)
            .addingIssue(TaskIssue(title: "导出超时", detail: "大图压缩时卡住", links: ["https://jira/APP-12"],
                                   createdAt: now))
        #expect(task.matches("压缩"))
        #expect(task.matches("APP-12"))
        #expect(task.matches("相册"))
        #expect(task.matches("失败提示"))
        #expect(!task.matches("网络"))
        #expect(task.matchingIssue("压缩")?.title == "导出超时")
        #expect(task.matchingIssue("照片") == nil)
    }

    // MARK: - Markdown

    @Test func documentRoundTrips() {
        let issue = TaskIssue(number: 3, title: "登录超时", detail: "第一行\n\n## 复现\n\n点两次", source: .jira,
                              status: .dropped, reason: "需求取消: 下个版本 \"再说\"",
                              links: ["https://jira/APP-12", "[MR](https://git/mr/1)"],
                              attachments: ["03-截图.png", "03-log file.txt"],
                              resolution: "### 改动\n改了重试", sessionIDs: ["s-1", "s-2"],
                              createdAt: now, closedAt: now.addingTimeInterval(60), extraProperties: ["tags: [a, b]"])
        let parsed = IssueDocument.parse(IssueDocument.render(issue), number: 3)
        #expect(parsed == issue)
    }

    @Test func handEditedDocumentKeepsWhatItCan() {
        let text = """
        ---
        status: resolved
        source: review
        created: 2026-11-29T02:00:00Z
        aliases:
          - 旧名字
        ---
        # 审查：空指针

        正文

        ## 附件

        ![shot](03-%E6%88%AA%E5%9B%BE.png)
        """
        let issue = IssueDocument.parse(text, number: 3)
        #expect(issue.title == "审查：空指针")
        #expect(issue.source == .review)
        #expect(issue.status == .resolved)
        #expect(issue.detail == "正文")
        #expect(issue.attachments == ["03-截图.png"])
        #expect(issue.extraProperties == ["aliases:", "  - 旧名字"])
        #expect(IssueDocument.render(issue).contains("aliases:\n  - 旧名字\n---"))
    }

    @Test func aFileWithoutPropertiesStillReads() {
        let issue = IssueDocument.parse("随手记的一句话\n", number: 7)
        #expect(issue.title == "")
        #expect(issue.detail == "随手记的一句话")
        #expect(issue.status == .open)
        #expect(issue.source == .other)
    }

    // MARK: - Files

    @Test func eachIssueIsAMarkdownFileWithItsAttachmentsBeside() throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = archive(root)
        let task = DevTask(title: "照片分享", createdAt: now)
            .addingIssue(TaskIssue(title: "登录超时", detail: "点两次", createdAt: now))
        let stored = try archive.save(task, over: nil)
        let name = try archive.attach(data: Data("png".utf8), named: "截图 1.png", toIssue: 1, in: stored.folder)
        #expect(name == "01-截图-1.png")
        let again = try archive.attach(data: Data("png".utf8), named: "截图 1.png", toIssue: 1, in: stored.folder)
        #expect(again == "01-截图-1-2.png")
        let withFiles = task.updatingIssue(1) { var issue = $0; issue.attachments = [name, again]; return issue }
        let saved = try archive.save(withFiles, over: stored)

        #expect(files(in: issuesFolder(saved)) == ["01 登录超时.md", "01-截图-1-2.png", "01-截图-1.png"])
        let loaded = try #require(archive.load().tasks.first)
        #expect(loaded.task.issues == withFiles.issues)
        #expect(loaded.hasSameFiles(as: saved))
    }

    @Test func renamingAnIssueRenamesItsFile() throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = archive(root)
        let task = DevTask(title: "照片分享", createdAt: now).addingIssue(TaskIssue(title: "登录超时", createdAt: now))
        let first = try archive.save(task, over: nil)
        let second = try archive.save(task.updatingIssue(1) { var issue = $0; issue.title = "登录很慢"; return issue },
                                      over: first)
        #expect(files(in: issuesFolder(second)) == ["01 登录很慢.md"])
        #expect(archive.load().tasks.first?.task.issues.map(\.title) == ["登录很慢"])
    }

    @Test func removingAnIssueDiscardsItsFiles() throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = archive(root)
        let task = DevTask(title: "照片分享", createdAt: now)
            .addingIssue(TaskIssue(title: "一", createdAt: now))
            .addingIssue(TaskIssue(title: "二", createdAt: now))
        let first = try archive.save(task, over: nil)
        let shot = try archive.attach(data: Data("png".utf8), named: "a.png", toIssue: 1, in: first.folder)
        let second = try archive.save(task.updatingIssue(1) { var issue = $0; issue.attachments = [shot]; return issue },
                                      over: first)
        let third = try archive.save(try #require(archive.load().tasks.first).task.removingIssue(1), over: second)
        #expect(files(in: issuesFolder(third)) == ["02 二.md"])
    }

    @Test func anIssueEditedOutsideTheAppIsReadBack() throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = archive(root)
        let stored = try archive.save(
            DevTask(title: "照片分享", createdAt: now).addingIssue(TaskIssue(title: "登录超时", createdAt: now)),
            over: nil
        )
        let file = issuesFolder(stored).appendingPathComponent("01 登录超时.md")
        let edited = try String(contentsOf: file, encoding: .utf8)
            .replacingOccurrences(of: "status: open", with: "status: resolved")
        try Data(edited.utf8).write(to: file)
        try Data("# 手写的\n".utf8).write(to: issuesFolder(stored).appendingPathComponent("草稿.md"))

        let loaded = try #require(archive.load().tasks.first)
        #expect(loaded.task.issues.map(\.status) == [.resolved])
        #expect(!loaded.hasSameFiles(as: stored))
    }

    // MARK: - A directory without a session

    @Test func aTaskCanHoldADirectoryBeforeAnySession() {
        let project = ProjectInfo(root: "/work/web", branch: "main")
        let directory = TaskWorkspace(directory: "/work/web", project: project, at: now)
        #expect(directory.sessionID == nil)
        #expect(directory.resumeCommand == nil)
        let session = Session(id: "s-1", pid: 1, cwd: "/work/web", project: project, startedAt: now,
                              state: .idle, stateSince: now)
        let task = DevTask(title: "照片分享", createdAt: now)
            .linking(directory)
            .linking(directory)
            .linking(TaskWorkspace(session: session, at: now))
        #expect(task.sessions.count == 2)
        #expect(task.workspaces.map(\.sessionID) == ["s-1"])
        #expect(task.earlierSessions(in: "/work/web").isEmpty)
    }
}
