import Foundation
import Testing
@testable import BellCore

struct IssueBriefTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private var task: DevTask {
        DevTask(title: "照片分享", note: "依赖相册权限", nextStep: "补失败提示", createdAt: now)
            .addingIssue(TaskIssue(title: "导出超时", detail: "大图压缩时卡住", links: ["https://jira/APP-12"],
                                   attachments: ["01-截图.png"], createdAt: now))
            .addingIssue(TaskIssue(title: "按钮没有 loading", createdAt: now))
    }

    @Test func briefHoldsTheTaskEveryIssueAndHowToReport() {
        let folder = URL(fileURLWithPath: "/records/2026-11-29 照片分享")
        let text = IssueBrief.render(task: task, issues: task.issues, taskFolder: folder,
                                     directory: "/work/web", branch: "feat/share")
        #expect(text.contains("# 处理问题：照片分享"))
        #expect(text.contains("- 工作目录：`/work/web`，分支 `feat/share`"))
        #expect(text.contains("- 下一步：补失败提示"))
        #expect(text.contains("依赖相册权限"))
        #expect(text.contains("### 问题 01：导出超时"))
        #expect(text.contains("- 链接：https://jira/APP-12"))
        #expect(text.contains("- 附件：`/records/2026-11-29 照片分享/issues/01-截图.png`"))
        #expect(text.contains("大图压缩时卡住"))
        #expect(text.contains("### 问题 02：按钮没有 loading"))
        #expect(text.contains("### 问题 01\n……\n\n### 问题 02\n……\n```"))
    }

    @Test func promptComesBeforeAddDirWhichTakesEveryArgumentAfterIt() {
        let arguments = IssueBrief.arguments(prompt: "请先读 /x.md，按里面的说明处理。", sessionID: "abc",
                                             taskFolder: URL(fileURLWithPath: "/records/任务 一"))
        #expect(arguments == ["请先读 /x.md，按里面的说明处理。", "--session-id", "abc", "--add-dir", "/records/任务 一"])
    }

    @Test func outcomeIsTheIssuesOwnSectionOfTheReply() {
        let reply = """
        都处理完了。

        ## 处理结果

        ### 问题 01
        压缩改到后台线程，超时从 30 秒降到 2 秒。

        改了 `Exporter.swift`。

        ### 问题 2：按钮
        加了 loading 状态。

        ## 其他
        顺手修了一个拼写。
        """
        #expect(IssueBrief.outcome(for: 1, in: reply) == "压缩改到后台线程，超时从 30 秒降到 2 秒。\n\n改了 `Exporter.swift`。")
        #expect(IssueBrief.outcome(for: 2, in: reply) == "加了 loading 状态。")
        #expect(IssueBrief.outcome(for: 3, in: reply) == reply.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    @Test func briefsAreSavedInTheTaskFolder() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("bell-brief-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let archive = TaskArchive(root: folder.deletingLastPathComponent())
        let first = try archive.writeBrief("一", numbers: [1, 3], in: folder, at: now)
        let second = try archive.writeBrief("二", numbers: [1, 3], in: folder, at: now)
        #expect(first.deletingLastPathComponent().lastPathComponent == "briefs")
        #expect(first.lastPathComponent.hasSuffix(" 处理问题 01、03.md"))
        #expect(second.lastPathComponent.hasSuffix(" 处理问题 01、03 2.md"))
        #expect(try String(contentsOf: second, encoding: .utf8) == "二")
    }

    @Test func startCheckPointsOutBranchAndUncommittedChanges() {
        #expect(StartCheck.warnings(expectedBranch: "feat/a", currentBranch: "feat/a", changedFiles: 0).isEmpty)
        #expect(StartCheck.warnings(expectedBranch: nil, currentBranch: "main", changedFiles: 0).isEmpty)
        #expect(StartCheck.warnings(expectedBranch: "feat/a", currentBranch: "main", changedFiles: 2)
            == ["当前分支是 main，任务记录的是 feat/a。", "工作区有 2 个未提交的改动。"])
    }

    // MARK: - Recording the outcome

    @Test func resolvingKeepsTheTextAndItsSessions() {
        let issue = TaskIssue(title: "导出超时", createdAt: now)
            .handled(by: "s-1")
            .handled(by: "s-1")
            .handled(by: "s-2")
            .resolved(with: "  # 结论\n## 改动\n改了导出\n### 细节\n", at: now)
        #expect(issue.sessionIDs == ["s-1", "s-2"])
        #expect(issue.status == .resolved)
        #expect(issue.resolution == "### 结论\n### 改动\n改了导出\n### 细节")
        let parsed = IssueDocument.parse(IssueDocument.render(issue), number: 0)
        #expect(parsed == issue)
    }

    @Test func aSessionStartedByTheAppIsLinkedBeforeClaudeListsIt() {
        let project = ProjectInfo(root: "/work/web", branch: "feat/share")
        let task = DevTask(title: "照片分享", createdAt: now)
            .linking(TaskWorkspace(directory: "/work/web", project: project, at: now))
            .linking(TaskWorkspace(sessionID: "s-1", directory: "/work/web", project: project, at: now))
        #expect(task.contains(sessionID: "s-1"))
        #expect(task.workspaces.map(\.sessionID) == ["s-1"])
    }
}
