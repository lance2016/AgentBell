import Foundation
import Testing
@testable import BellCore

struct TaskArchiveTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeRoot() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("bell-archive-\(UUID().uuidString)")
    }

    private func session(_ id: String, cwd: String) -> Session {
        Session(id: id, pid: 1, cwd: cwd, project: ProjectInfo(root: cwd, branch: "feat/share"),
                startedAt: now, state: .idle, stateSince: now)
    }

    private func sampleTask(title: String = "照片分享") -> DevTask {
        DevTask(title: title, note: "背景：\n- 链接 https://example.com/a", nextStep: "前端还差失败提示",
                status: .inProgress, createdAt: now)
            .linking(TaskWorkspace(session: session("s-1", cwd: "/work/web"), at: now))
            .linking(TaskWorkspace(session: session("s-2", cwd: "/work/web"), at: now.addingTimeInterval(60)))
    }

    // MARK: - Markdown

    @Test func documentRoundTrips() {
        let task = sampleTask()
        let parts = TaskDocument.parse(TaskDocument.render(task))
        #expect(parts == TaskDocument.Parts(title: task.title, nextStep: task.nextStep, note: task.note))
    }

    @Test func emptySectionsRoundTrip() {
        let task = DevTask(title: "空任务", createdAt: now)
        #expect(TaskDocument.parse(TaskDocument.render(task))
            == TaskDocument.Parts(title: "空任务", nextStep: "", note: ""))
    }

    @Test func handEditedDocumentKeepsEverything() {
        let text = """
        前言写在标题前面

        # 改过的标题

        ## 说明

        说明正文

        ## 需求

        - 一条需求

        ## 下一步

        跑一遍测试
        """
        let parts = TaskDocument.parse(text)
        #expect(parts.title == "改过的标题")
        #expect(parts.nextStep == "跑一遍测试")
        #expect(parts.note == "前言写在标题前面\n\n说明正文\n\n## 需求\n\n- 一条需求")
    }

    // MARK: - Folders

    @Test func savedTaskLoadsBackFromItsFolder() throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = TaskArchive(root: root)
        let stored = try archive.save(sampleTask(), over: nil)

        #expect(stored.folder.lastPathComponent == "\(dayString(now)) 照片分享")
        #expect(FileManager.default.fileExists(atPath: stored.folder.appendingPathComponent("task.md").path))
        let loaded = archive.load()
        #expect(loaded.unreadable.isEmpty)
        #expect(loaded.tasks.map(\.task) == [sampleTask()].map { replacingID($0, with: stored.task.id) })
        #expect(loaded.tasks.first?.hasSameFiles(as: stored) == true)
    }

    @Test func savedTaskKeepsWhenItWasLastChanged() throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = TaskArchive(root: root)
        var task = sampleTask()
        task.updatedAt = now.addingTimeInterval(300)
        _ = try archive.save(task, over: nil)

        #expect(archive.load().tasks.first?.task.updatedAt == now.addingTimeInterval(300))
    }

    @Test func savedTaskKeepsWhatChangedLast() throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = TaskArchive(root: root)
        var task = sampleTask()
        task.lastChange = "修改了说明"
        _ = try archive.save(task, over: nil)

        #expect(archive.load().tasks.first?.task.lastChange == "修改了说明")
    }

    @Test func savedTaskKeepsItsMergeRequest() throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = TaskArchive(root: root)
        let task = sampleTask().settingMergeRequest(TaskMergeRequest(
            url: "https://gitlab.example.org/team/web/-/merge_requests/42",
            sourceBranch: "feat/share", targetBranch: "main", at: now))
        _ = try archive.save(task, over: nil)

        let loaded = try #require(archive.load().tasks.first?.task.mergeRequests.first)
        #expect(loaded == task.mergeRequests.first)
        #expect(loaded.number == 42)
    }

    @Test func eachStatusSurvivesSaving() throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = TaskArchive(root: root)
        for status in DevTask.Status.allCases {
            var task = sampleTask(title: status.rawValue)
            task.status = status
            _ = try archive.save(task, over: nil)
        }
        let loaded = archive.load().tasks.map(\.task)
        #expect(Set(loaded.map(\.status)) == Set(DevTask.Status.allCases))
        #expect(loaded.allSatisfy { $0.title == $0.status.rawValue })
    }

    /// Written by a newer version with a status this one does not know: the task still
    /// loads, as in progress, instead of going missing.
    @Test func anUnknownStatusLoadsAsInProgress() throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = TaskArchive(root: root)
        let stored = try archive.save(sampleTask(), over: nil)
        let file = stored.folder.appendingPathComponent(TaskArchive.recordName)
        var record = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        record["status"] = "blocked"
        try JSONSerialization.data(withJSONObject: record).write(to: file)

        let loaded = archive.load()
        #expect(loaded.unreadable.isEmpty)
        #expect(loaded.tasks.first?.task.status == .inProgress)
    }

    /// Saved before tasks kept the time of their last change: the latest session linked
    /// is the best guess, and the task still loads.
    @Test func aRecordWithoutTheChangeTimeFallsBackToTheLatestSession() throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = TaskArchive(root: root)
        let stored = try archive.save(sampleTask(), over: nil)
        let file = stored.folder.appendingPathComponent(TaskArchive.recordName)
        var record = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        record.removeValue(forKey: "updatedAt")
        try JSONSerialization.data(withJSONObject: record).write(to: file)

        #expect(archive.load().tasks.first?.task.updatedAt == now.addingTimeInterval(60))
    }

    @Test func editingTheMarkdownChangesTheTask() throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = TaskArchive(root: root)
        let stored = try archive.save(sampleTask(), over: nil)
        let file = stored.folder.appendingPathComponent(TaskArchive.documentName)
        try Data("# 新标题\n\n## 下一步\n\n先写测试\n".utf8).write(to: file)

        let loaded = try #require(archive.load().tasks.first)
        #expect(loaded.task.title == "新标题")
        #expect(loaded.task.nextStep == "先写测试")
        #expect(loaded.task.note == "")
        #expect(loaded.task.sessions == stored.task.sessions)
        #expect(!loaded.hasSameFiles(as: stored))
    }

    @Test func renamingTheTaskRenamesAFolderNamedByTheApp() throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = TaskArchive(root: root)
        let first = try archive.save(sampleTask(), over: nil)
        var renamed = first.task
        renamed.title = "照片分享 v2"
        let second = try archive.save(renamed, over: first)
        #expect(second.folder.lastPathComponent == "\(dayString(now)) 照片分享 v2")
        #expect(!FileManager.default.fileExists(atPath: first.folder.path))
        #expect(archive.load().tasks.map(\.task.title) == ["照片分享 v2"])
    }

    @Test func aFolderRenamedByHandKeepsItsName() throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = TaskArchive(root: root)
        let first = try archive.save(sampleTask(), over: nil)
        let handNamed = root.appendingPathComponent("我的任务")
        try FileManager.default.moveItem(at: first.folder, to: handNamed)
        let reloaded = try #require(archive.load().tasks.first)
        var renamed = reloaded.task
        renamed.title = "别的标题"
        let saved = try archive.save(renamed, over: reloaded)
        #expect(saved.folder.lastPathComponent == "我的任务")
    }

    @Test func sameTitlesGetTheirOwnFolders() throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = TaskArchive(root: root)
        let one = try archive.save(sampleTask(title: "a/b: c"), over: nil)
        let two = try archive.save(sampleTask(title: "a/b: c"), over: nil)
        #expect(one.folder.lastPathComponent == "\(dayString(now)) a-b- c")
        #expect(two.folder.lastPathComponent == "\(dayString(now)) a-b- c 2")
        #expect(archive.load().tasks.count == 2)
    }

    @Test func anUnreadableFolderDoesNotHideTheOthers() throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = TaskArchive(root: root)
        _ = try archive.save(sampleTask(), over: nil)
        let broken = root.appendingPathComponent("broken")
        try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: broken.appendingPathComponent("task.json"))
        try FileManager.default.createDirectory(at: root.appendingPathComponent("notes"), withIntermediateDirectories: true)

        let loaded = archive.load()
        #expect(loaded.tasks.count == 1)
        #expect(loaded.unreadable.map(\.lastPathComponent) == ["broken"])
        #expect(try Data(contentsOf: broken.appendingPathComponent("task.json")) == Data("not json".utf8))
    }

    @Test func movingKeepsEveryTask() throws {
        let root = makeRoot()
        let target = makeRoot()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: target)
        }
        let archive = TaskArchive(root: root)
        _ = try archive.save(sampleTask(title: "一"), over: nil)
        _ = try archive.save(sampleTask(title: "二"), over: nil)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: target.appendingPathComponent("\(dayString(now)) 一"),
                                                withIntermediateDirectories: true)

        try archive.moveAll(to: target)
        #expect(archive.load().tasks.isEmpty)
        #expect(Set(TaskArchive(root: target).load().tasks.map(\.task.title)) == ["一", "二"])
    }

    // MARK: - Migration from 1.x

    /// As 1.5.2 wrote `tasks.json`: dates since 2001, one session per directory.
    private let legacyJSON = """
    [{"note":"","status":"inProgress","createdAt":817443199.271727,"workspaces":[{"projectRoot":"/Users/me/robot","sessionID":"6031a142-c122-4e94-b132-fb81d957e7e4","cwd":"/Users/me/robot","linkedAt":817447156.16544,"branch":"main"}],"id":"244115B4-8DE7-4F09-9BF0-CF0A3B66B457","nextStep":"","title":"探险故事配置成可 handoff 的"},
     {"note":"背景\\n第二行","status":"done","createdAt":817400000,"workspaces":[{"projectRoot":"/Users/me/web","sessionID":"a1","cwd":"/Users/me/web-share","linkedAt":817400100},{"projectRoot":"/Users/me/api","sessionID":"b2","cwd":"/Users/me/api","linkedAt":817400200,"branch":"feat/x"}],"id":"0E0D6D6C-0C55-4E0B-8E7C-6E6B3A5D9F10","nextStep":"发版","title":"照片分享"}]
    """

    @Test func legacyTasksMoveIntoFoldersUnchanged() throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let legacy = root.appendingPathComponent("tasks.json")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data(legacyJSON.utf8).write(to: legacy)
        let archive = TaskArchive(root: root.appendingPathComponent("Tasks"))

        #expect(try archive.migrate(legacy: legacy) == 2)
        #expect(!FileManager.default.fileExists(atPath: legacy.path))
        let kept = root.appendingPathComponent("tasks.json.migrated")
        #expect(try Data(contentsOf: kept) == Data(legacyJSON.utf8))

        let tasks = archive.load().tasks.map(\.task).sorted { $0.title < $1.title }
        #expect(tasks.count == 2)
        let share = try #require(tasks.first { $0.title == "照片分享" })
        #expect(share.id == UUID(uuidString: "0E0D6D6C-0C55-4E0B-8E7C-6E6B3A5D9F10"))
        #expect(share.note == "背景\n第二行")
        #expect(share.nextStep == "发版")
        #expect(share.status == .done)
        #expect(share.createdAt == Date(timeIntervalSinceReferenceDate: 817400000))
        #expect(share.sessions.map(\.sessionID) == ["a1", "b2"])
        #expect(share.sessions.map(\.branch) == [nil, "feat/x"])
        let story = try #require(tasks.first { $0.title == "探险故事配置成可 handoff 的" })
        #expect(story.status == .inProgress)
        // Stored to the second.
        #expect(abs(story.createdAt.timeIntervalSinceReferenceDate - 817443199.271727) < 1)
        #expect(story.sessions.map(\.sessionID) == ["6031a142-c122-4e94-b132-fb81d957e7e4"])
    }

    @Test func migrationCutShortRunsAgainWithoutDuplicates() throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let legacy = root.appendingPathComponent("tasks.json")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data(legacyJSON.utf8).write(to: legacy)
        let archive = TaskArchive(root: root.appendingPathComponent("Tasks"))
        _ = try archive.migrate(legacy: legacy)
        // As if the rename had not happened.
        try FileManager.default.moveItem(at: root.appendingPathComponent("tasks.json.migrated"), to: legacy)

        #expect(try archive.migrate(legacy: legacy) == 0)
        #expect(archive.load().tasks.count == 2)
        #expect(!FileManager.default.fileExists(atPath: legacy.path))
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("tasks.json.migrated").path))
    }

    @Test func unreadableLegacyFileIsLeftAlone() throws {
        let root = makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let legacy = root.appendingPathComponent("tasks.json")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: legacy)
        let archive = TaskArchive(root: root.appendingPathComponent("Tasks"))

        #expect(throws: (any Error).self) { try archive.migrate(legacy: legacy) }
        #expect(try Data(contentsOf: legacy) == Data("not json".utf8))
        #expect(archive.load().tasks.isEmpty)
    }

    @Test func noLegacyFileMeansNothingToMigrate() throws {
        let archive = TaskArchive(root: makeRoot())
        #expect(try archive.migrate(legacy: makeRoot().appendingPathComponent("tasks.json")) == nil)
    }

    // MARK: - Helpers

    private func dayString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    private func replacingID(_ task: DevTask, with id: UUID) -> DevTask {
        DevTask(id: id, title: task.title, note: task.note, nextStep: task.nextStep, status: task.status,
                sessions: task.sessions, createdAt: task.createdAt)
    }
}
