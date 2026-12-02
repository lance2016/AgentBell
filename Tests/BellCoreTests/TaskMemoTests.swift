import Foundation
import Testing
@testable import BellCore

struct TaskMemoTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let sql = TaskMemo(title: "更新使用的 sql", body: "UPDATE skill_packs\nSET body = $body$\n  WHERE id = 1;")

    @Test func firstLineIsTheTitle() {
        let memo = TaskMemo(text: "\n更新使用的 sql：\nUPDATE a\n  SET b = 1\n")
        #expect(memo == TaskMemo(title: "更新使用的 sql：", body: "UPDATE a\n  SET b = 1"))
    }

    @Test func memosRoundTrip() {
        let memos = [sql, TaskMemo(title: "", body: "no title"), TaskMemo(title: "只有标题", body: "")]
        #expect(TaskMemo.parse(TaskMemo.render(memos)) == memos)
    }

    @Test func headingInsideACodeFenceStaysInTheBody() {
        let memo = TaskMemo(title: "说明", body: "```markdown\n## 不是标题\n```")
        #expect(TaskMemo.parse(TaskMemo.render([memo])) == [memo])
    }

    @Test func textBeforeTheFirstHeadingIsKept() {
        let text = "手写的一段\n\n## 命令\n\nmake test\n"
        #expect(TaskMemo.parse(text) == [TaskMemo(title: "", body: "手写的一段"),
                                         TaskMemo(title: "命令", body: "make test")])
    }

    @Test func memosAreNotIssues() {
        let task = DevTask(title: "游戏", createdAt: now).adding(sql)
        #expect(task.openIssues.isEmpty)
        #expect(DevTask.changeSummary(from: DevTask(title: "游戏", createdAt: now), to: task) == "修改了备忘")
        #expect(task.matches("skill_packs"))
    }

    @Test func editingAndRemovingByPosition() {
        let task = DevTask(title: "游戏", memos: [sql, TaskMemo(title: "b", body: "")], createdAt: now)
        let edited = task.updatingMemo(at: 1) { TaskMemo(title: "c", body: $0.body) }
        #expect(edited.memos.map(\.title) == ["更新使用的 sql", "c"])
        #expect(edited.removingMemo(at: 0).memos.map(\.title) == ["c"])
        #expect(edited.removingMemo(at: 5) == edited)
    }

    @Test func archiveKeepsMemosBesideTheTask() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = TaskArchive(root: root) { try FileManager.default.removeItem(at: $0) }
        var task = DevTask(title: "游戏", memos: [sql], createdAt: now)
        let stored = try archive.save(task, over: nil)
        let url = stored.folder.appendingPathComponent("memos.md")
        #expect(try String(contentsOf: url, encoding: .utf8) == "## 更新使用的 sql\n\n\(sql.body)\n")

        let loaded = try #require(archive.load().tasks.first)
        #expect(loaded.task.memos == [sql])
        #expect(loaded.hasSameFiles(as: stored))

        task.memos = []
        _ = try archive.save(task, over: stored)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func taskWithoutMemosWritesNoFile() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = TaskArchive(root: root) { try FileManager.default.removeItem(at: $0) }
        let stored = try archive.save(DevTask(title: "游戏", createdAt: now), over: nil)
        #expect(!FileManager.default.fileExists(atPath: stored.folder.appendingPathComponent("memos.md").path))
    }
}
