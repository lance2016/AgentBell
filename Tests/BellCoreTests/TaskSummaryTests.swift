import Foundation
import Testing
@testable import BellCore

struct TaskSummaryTests {
    @Test func answerSplitsIntoSummaryAndProblems() {
        let answer = """
        ## 改了什么
        上传改成分片。

        ## 开发中遇到的问题
        - 大图上传超时：改成 2 MB 分片
        - 预览图偶尔不刷新: 未解决
        - 只有标题

        ## 故意没做的
        无
        """
        let (summary, problems) = TaskSummary.split(answer)
        #expect(summary == "## 改了什么\n上传改成分片。\n\n## 故意没做的\n无")
        #expect(problems == [
            TaskSummary.Problem(title: "大图上传超时", resolution: "改成 2 MB 分片"),
            TaskSummary.Problem(title: "预览图偶尔不刷新", resolution: "未解决"),
            TaskSummary.Problem(title: "只有标题", resolution: ""),
        ])
        #expect(problems.map(\.isSolved) == [true, false, false])
    }

    @Test func answerWithoutProblemsIsAllSummary() {
        #expect(TaskSummary.split("## 改了什么\n一行").summary == "## 改了什么\n一行")
        #expect(TaskSummary.split("## 改了什么\n一行").problems.isEmpty)
    }

    @Test func materialHasTheTaskItsIssuesAndEachSession() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let task = DevTask(title: "照片分享", note: "产品要求支持 HEIC", nextStep: "联调", createdAt: now)
            .addingIssue(TaskIssue(title: "登录超时", detail: "", source: .bug, createdAt: now))
        let workspace = TaskWorkspace(sessionID: "s1", directory: "/work/robot", project: ProjectInfo(root: "/work/robot",
                                                                                                    branch: "feat/share"), at: now)
        let turns = [ConversationTurn(prompt: "加上分片上传", reply: "已改成 2 MB 分片", at: now)]
        let text = TaskSummary.material(for: task, repository: "robot",
                                        conversations: [.init(workspace: workspace, turns: turns)])
        #expect(text.contains("# 任务：照片分享"))
        #expect(text.contains("说明：\n产品要求支持 HEIC"))
        #expect(text.contains("- 01 登录超时（待处理）"))
        #expect(text.contains("## 会话：robot（分支 feat/share）"))
        #expect(text.contains("问：加上分片上传\n  答：已改成 2 MB 分片"))
    }

    @Test func runsWithoutToolsInAFolderOfItsOwn() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let claude = root.appendingPathComponent("claude")
        try Data("""
        #!/bin/sh
        case " $* " in *" --tools  --disallowedTools "*) ;; *) exit 11 ;; esac
        input=$(cat)
        printf '%s' "$input" | grep -q '^写小结$' || exit 12
        printf '%s' "$input" | grep -q '分片上传' || exit 13
        printf '%s' '{"is_error":false,"result":"## 改了什么\\n分片","session_id":"summary-session"}'
        """.utf8).write(to: claude)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: claude.path)
        let (answer, workspace) = try await TaskSummary.run(material: "问：分片上传", template: "写小结", claude: claude,
                                                            model: .recommended, root: root.appendingPathComponent("小结"))
        #expect(answer.text == "## 改了什么\n分片")
        #expect(answer.sessionID == "summary-session")
        #expect(try FileManager.default.contentsOfDirectory(atPath: workspace.path).isEmpty)
    }

    @Test func anUnreadableSummaryRunLeavesTheTaskReadable() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = TaskArchive(root: root) { try FileManager.default.removeItem(at: $0) }
        let run = SummaryRun(sessionID: "s", workspace: "/tmp/w", model: .opus, at: Date())
        let stored = try archive.save(DevTask(title: "照片分享", deliveries: [TaskDelivery(repository: "", summaryRun: run)],
                                              createdAt: Date()), over: nil)
        let file = stored.folder.appendingPathComponent("task.json")
        let text = try String(contentsOf: file, encoding: .utf8).replacingOccurrences(of: "\"opus\"", with: "\"haiku-9\"")
        try Data(text.utf8).write(to: file)
        let loaded = try #require(archive.load().tasks.first?.task)
        #expect(loaded.title == "照片分享")
        #expect(loaded.deliveries.isEmpty)
    }

    @Test func archiveKeepsTheSummaryBesideTheTask() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = TaskArchive(root: root) { try FileManager.default.removeItem(at: $0) }
        let run = SummaryRun(sessionID: "s", workspace: "/tmp/w", model: .opus, at: Date(timeIntervalSince1970: 1_800_000_000))
        var task = DevTask(title: "照片分享", deliveries: [TaskDelivery(repository: "", summary: "## 改了什么\n分片", summaryRun: run)],
                           createdAt: Date())
        let stored = try archive.save(task, over: nil)
        let summaryURL = stored.folder.appendingPathComponent("summary.md")
        #expect(try String(contentsOf: summaryURL, encoding: .utf8) == "## 改了什么\n分片\n")
        let loaded = try #require(archive.load().tasks.first?.task)
        #expect(loaded.delivery("").summary == "## 改了什么\n分片")
        #expect(loaded.delivery("").summaryRun == run)

        task = task.updatingDelivery("") { delivery in
            var next = delivery
            next.summary = ""
            return next
        }
        _ = try archive.save(task, over: stored)
        #expect(!FileManager.default.fileExists(atPath: summaryURL.path))
    }
}
