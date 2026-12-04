import Foundation
import Testing
@testable import BellCore

/// A task over a backend and a frontend: a summary, an MR and a stage for each.
struct TaskDeliveryTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func workspace(_ sessionID: String, repository: String, branch: String = "feat/share",
                           at offset: TimeInterval = 0) -> TaskWorkspace {
        TaskWorkspace(sessionID: sessionID, directory: "/work/\(repository)",
                      project: ProjectInfo(root: "/work/\(repository)", branch: branch), at: now.addingTimeInterval(offset))
    }

    private func mergeRequest(_ number: Int, _ state: TaskMergeRequest.State?) -> TaskMergeRequest {
        var made = TaskMergeRequest(url: "https://git.example.com/robot/x/-/merge_requests/\(number)",
                                    sourceBranch: "feat/share", targetBranch: "main", at: now)
        made.state = state
        return made
    }

    private var fullStack: DevTask {
        DevTask(title: "照片分享", status: .inProgress,
                sessions: [workspace("s1", repository: "api"), workspace("s2", repository: "web", at: 60)],
                createdAt: now)
    }

    private func makeArchive() -> (TaskArchive, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        return (TaskArchive(root: root) { try FileManager.default.removeItem(at: $0) }, root)
    }

    // MARK: - Stage

    @Test func eachRepositoryHasItsOwnStageAndTheTaskWaitsForTheSlowest() {
        let task = fullStack.settingMergeRequest(mergeRequest(1, .opened), in: "api")
            .updatingDelivery("api") { var next = $0; next.summary = "后端"; return next }
        #expect(task.repositories == ["api", "web"])
        #expect(task.spansRepositories)
        #expect(task.stage(of: "api") == .awaitingMerge)
        #expect(task.stage(of: "web") == .developing)
        #expect(task.stage == .developing)

        let both = task.settingMergeRequest(mergeRequest(2, .merged), in: "web")
            .settingMergeRequest(mergeRequest(1, .merged), in: "api")
        #expect(both.stage == .merged)
    }

    @Test func aSummaryRunNamesItsRepositoryWhenThereAreSeveral() {
        let run = SummaryRun(sessionID: "w", workspace: "/tmp/w", model: .opus, at: now)
        let task = fullStack.updatingDelivery("web") { var next = $0; next.summary = "前端"; next.summaryRun = run; return next }
        #expect(task.purpose(ofSession: "w") == "写 web 的小结")
    }

    @Test func aReviewBelongsToTheRepositoryOnItsBranch() {
        let task = DevTask(title: "照片分享",
                           sessions: [workspace("s1", repository: "api", branch: "feat/api"),
                                      workspace("s2", repository: "web", branch: "feat/web")],
                           createdAt: now)
            .addingReview(TaskReview(report: "## Review\n- 审查范围 feat/api → main\n\n- 意见", createdAt: now))
            .addingReview(TaskReview(report: "随便贴的意见", createdAt: now))
            .addingReview(TaskReview(report: "前端意见", repository: "web", createdAt: now))
        #expect(task.repository(of: task.reviews[0]) == "api")
        // Nothing to tell by: the repository linked last.
        #expect(task.repository(of: task.reviews[1]) == "web")
        #expect(task.repository(of: task.reviews[2]) == "web")
        #expect(task.stage(of: "api") == .handlingReview)
    }

    // MARK: - Summary material

    @Test func materialHasOnlyTheRepositorysIssuesAndSaysWhatElseIsInvolved() {
        let task = fullStack
            .addingIssue(TaskIssue(title: "接口超时", repository: "api", createdAt: now))
            .addingIssue(TaskIssue(title: "按钮错位", repository: "web", createdAt: now))
            .addingIssue(TaskIssue(title: "联调环境挂了", createdAt: now))
        let text = TaskSummary.material(for: task, repository: "api", conversations: [])
        #expect(text.contains("只写 api 仓库的改动"))
        #expect(text.contains("还涉及 web"))
        #expect(text.contains("接口超时"))
        #expect(text.contains("联调环境挂了"))
        #expect(!text.contains("按钮错位"))
    }

    // MARK: - MRs that go together

    @Test func anMRDescriptionLinksTheOtherRepositorysMR() {
        let task = fullStack
            .updatingDelivery("api") { var next = $0; next.summary = "## 改了什么\n接口"; return next }
            .settingMergeRequest(mergeRequest(7, .opened), in: "web")
        let description = task.mergeRequestDescription(for: "api")
        #expect(description.hasPrefix("## 改了什么\n接口"))
        #expect(description.contains("配套 MR"))
        #expect(description.contains("- web：!7 https://git.example.com/robot/x/-/merge_requests/7"))
        #expect(fullStack.mergeRequestDescription(for: "api") == "")
    }

    @Test func anMRSentBeforeItsCompanionAsksToBeUpdated() {
        var first = mergeRequest(1, .opened)
        first.companions = []
        let task = fullStack.settingMergeRequest(first, in: "api")
        #expect(task.unlinkedCompanions(of: "api").isEmpty)
        let later = task.settingMergeRequest(mergeRequest(2, .opened), in: "web")
        #expect(later.unlinkedCompanions(of: "api") == ["https://git.example.com/robot/x/-/merge_requests/2"])
        first.companions = ["https://git.example.com/robot/x/-/merge_requests/2"]
        #expect(later.settingMergeRequest(first, in: "api").unlinkedCompanions(of: "api").isEmpty)
    }

    // MARK: - Files

    @Test func summariesOfSeveralRepositoriesShareOneFileUnderTheirNames() throws {
        let (archive, root) = makeArchive()
        defer { try? FileManager.default.removeItem(at: root) }
        let task = fullStack
            .updatingDelivery("web") { var next = $0; next.summary = "## 改了什么\n页面"; return next }
            .updatingDelivery("api") { var next = $0; next.summary = "## 改了什么\n接口"; return next }
        let stored = try archive.save(task, over: nil)
        let file = try String(contentsOf: stored.folder.appendingPathComponent("summary.md"), encoding: .utf8)
        #expect(file == "# api\n\n## 改了什么\n接口\n\n# web\n\n## 改了什么\n页面\n")
        let loaded = try #require(archive.load().tasks.first?.task)
        #expect(loaded.delivery("api").summary == "## 改了什么\n接口")
        #expect(loaded.delivery("web").summary == "## 改了什么\n页面")
    }

    @Test func aRecordFromBeforeRepositoriesGivesItsSummaryAndMRToTheLatestOne() throws {
        let (archive, root) = makeArchive()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("2026-12-01 照片分享")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let record = """
        {
          "id": "6F1C2C1E-8A0B-4A7E-9C55-111111111111",
          "status": "inProgress",
          "createdAt": "2027-01-15T08:00:00Z",
          "sessions": [
            {"projectRoot": "/work/api", "cwd": "/work/api", "branch": "feat/share", "sessionID": "s1",
             "linkedAt": "2027-01-15T08:00:00Z"},
            {"projectRoot": "/work/web", "cwd": "/work/web", "branch": "feat/share", "sessionID": "s2",
             "linkedAt": "2027-01-15T09:00:00Z"}
          ],
          "summary": {"sessionID": "w", "workspace": "/tmp/w", "model": "opus", "at": "2027-01-15T10:00:00Z"},
          "mergeRequest": {"url": "https://git.example.com/robot/web/-/merge_requests/3",
                           "sourceBranch": "feat/share", "targetBranch": "main", "at": "2027-01-15T11:00:00Z"}
        }
        """
        try Data(record.utf8).write(to: folder.appendingPathComponent("task.json"))
        try Data("## 改了什么\n页面\n".utf8).write(to: folder.appendingPathComponent("summary.md"))

        let loaded = try #require(archive.load().tasks.first?.task)
        #expect(loaded.priority == .p2)
        #expect(loaded.deadline == nil)
        #expect(loaded.deliveries.map(\.repository) == ["web"])
        #expect(loaded.delivery("web").summary == "## 改了什么\n页面")
        #expect(loaded.delivery("web").summaryRun?.sessionID == "w")
        #expect(loaded.delivery("web").mergeRequest?.number == 3)
        #expect(loaded.stage(of: "api") == .developing)
    }

    private func writeRecord(_ json: String, summary: String? = nil, in root: URL) throws {
        let folder = root.appendingPathComponent("2026-12-01 照片分享")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(json.utf8).write(to: folder.appendingPathComponent("task.json"))
        if let summary { try Data(summary.utf8).write(to: folder.appendingPathComponent("summary.md")) }
    }

    @Test func anOldMRStaysWithTheRepositoryOnItsBranch() throws {
        let (archive, root) = makeArchive()
        defer { try? FileManager.default.removeItem(at: root) }
        // The MR went out from api; web was linked afterwards.
        try writeRecord("""
        {
          "id": "6F1C2C1E-8A0B-4A7E-9C55-222222222222", "status": "inProgress", "createdAt": "2027-01-15T08:00:00Z",
          "sessions": [
            {"projectRoot": "/work/api", "cwd": "/work/api", "branch": "feat/api", "sessionID": "s1",
             "linkedAt": "2027-01-15T08:00:00Z"},
            {"projectRoot": "/work/web", "cwd": "/work/web", "branch": "feat/web", "sessionID": "s2",
             "linkedAt": "2027-01-16T08:00:00Z"}
          ],
          "summary": {"sessionID": "w", "workspace": "/tmp/w", "model": "opus", "at": "2027-01-15T10:00:00Z"},
          "mergeRequest": {"url": "https://git.example.com/robot/api/-/merge_requests/3",
                           "sourceBranch": "feat/api", "targetBranch": "main", "at": "2027-01-15T11:00:00Z"}
        }
        """, summary: "## 改了什么\n接口\n", in: root)
        let loaded = try #require(archive.load().tasks.first?.task)
        #expect(loaded.deliveries.map(\.repository) == ["api"])
        #expect(loaded.delivery("api").summary == "## 改了什么\n接口")
        #expect(loaded.delivery("api").mergeRequest?.number == 3)
        #expect(loaded.stage == .developing)
        #expect(loaded.stage(of: "api") == .awaitingMerge)
    }

    @Test func oneUnreadableDeliveryLosesOnlyItself() throws {
        let (archive, root) = makeArchive()
        defer { try? FileManager.default.removeItem(at: root) }
        try writeRecord("""
        {
          "id": "6F1C2C1E-8A0B-4A7E-9C55-333333333333", "status": "inProgress", "createdAt": "2027-01-15T08:00:00Z",
          "sessions": [],
          "deliveries": [
            {"summary": {"sessionID": "x", "workspace": "/tmp/x", "model": "opus", "at": "2027-01-15T10:00:00Z"}},
            {"repository": "web", "mergeRequest": {"url": "https://git.example.com/robot/web/-/merge_requests/9",
             "sourceBranch": "feat/web", "targetBranch": "main", "at": "2027-01-15T11:00:00Z"}}
          ]
        }
        """, in: root)
        let loaded = try #require(archive.load().tasks.first?.task)
        #expect(loaded.deliveries.map(\.repository) == ["web"])
        #expect(loaded.delivery("web").mergeRequest?.number == 9)
    }

    @Test func aSummaryKeptWithoutARepositoryGoesToTheFirstOneLinked() {
        let task = DevTask(title: "照片分享", deliveries: [TaskDelivery(repository: "", summary: "## 改了什么")],
                           createdAt: now)
            .linking(workspace("s1", repository: "api"))
        #expect(task.repositories == ["api"])
        #expect(task.delivery("api").summary == "## 改了什么")
        #expect(!task.spansRepositories)
    }

    @Test func aReviewOnATaskWithNoRepositoryStillNeedsHandling() {
        let task = DevTask(title: "评审", createdAt: now).addingReview(TaskReview(report: "- 意见", createdAt: now))
        #expect(task.repositories.isEmpty)
        #expect(task.stage == .handlingReview)
        #expect(task.stage(of: "") == .handlingReview)
    }

    @Test func priorityAndDeadlineAreKept() throws {
        let (archive, root) = makeArchive()
        defer { try? FileManager.default.removeItem(at: root) }
        let day = try #require(TaskMilestone.dayFormatter.date(from: "2027-01-20"))
        _ = try archive.save(DevTask(title: "照片分享", priority: .p0, deadline: day, createdAt: now), over: nil)
        let loaded = try #require(archive.load().tasks.first?.task)
        #expect(loaded.priority == .p0)
        #expect(loaded.deadline == day)
    }

    @Test func issuesReviewsAndMemosKeepTheirRepository() throws {
        let (archive, root) = makeArchive()
        defer { try? FileManager.default.removeItem(at: root) }
        let task = DevTask(title: "照片分享",
                           memos: [TaskMemo(title: "联调地址", body: "http://test"),
                                   TaskMemo(title: "改表", body: "# 先备份\nUPDATE t SET a = 1", repository: "api"),
                                   TaskMemo(title: "起前端", body: "npm run dev", repository: "web")],
                           sessions: fullStack.sessions, createdAt: now)
            .addingIssue(TaskIssue(title: "接口超时", repository: "api", createdAt: now))
            .addingReview(TaskReview(report: "前端意见", repository: "web", createdAt: now))
        let stored = try archive.save(task, over: nil)
        let memos = try String(contentsOf: stored.folder.appendingPathComponent("memos.md"), encoding: .utf8)
        #expect(memos.contains("## 联调地址\n\nhttp://test\n\n# api\n\n## 改表"))
        let loaded = try #require(archive.load().tasks.first?.task)
        #expect(loaded.memos == task.memos)
        #expect(loaded.issues.first?.repository == "api")
        #expect(loaded.reviews.first?.repository == "web")
    }

    @Test func aMemoAboutARepositoryNoLongerOnTheTaskStaysReadable() {
        let memos = [TaskMemo(title: "改表", body: "UPDATE t", repository: "old-api"),
                     TaskMemo(title: "起前端", body: "npm run dev", repository: "web")]
        let text = TaskMemo.render(memos, repositories: ["web"])
        let read = TaskMemo.parse(text, repositories: ["web"])
        #expect(read.map(\.title) == ["改表", "起前端"])
        #expect(read.map(\.repository) == [nil, "web"])
    }

    @Test func aRepositoryWithNothingLeftDoesNotHoldTheTaskBack() {
        let run = SummaryRun(sessionID: "w", workspace: "/tmp/w", model: .opus, at: now)
        let task = DevTask(title: "照片分享", status: .inProgress, sessions: [workspace("s1", repository: "web")],
                           deliveries: [TaskDelivery(repository: "api", summaryRun: run)], createdAt: now)
        #expect(task.stage(of: "api") == .notStarted)
        #expect(task.stage == .developing)
    }

    @Test func aHeadingThatNamesNoRepositoryStaysText() {
        let text = "## 命令\n\n# 注释\nls\n\n```\n# api\n```"
        let memos = TaskMemo.parse(text, repositories: ["api"])
        #expect(memos.count == 1)
        #expect(memos[0].body == "# 注释\nls\n\n```\n# api\n```")
        #expect(memos[0].repository == nil)
    }

    // MARK: - Priority and deadline

    @Test func listOrderPutsHigherPriorityThenNearerDeadlineFirstWithinAStatus() {
        let soon = now.addingTimeInterval(86_400)
        let later = now.addingTimeInterval(86_400 * 5)
        let tasks = [
            DevTask(title: "P2 无截止", status: .inProgress, createdAt: now.addingTimeInterval(30)),
            DevTask(title: "P2 晚截止", status: .inProgress, deadline: later, createdAt: now),
            DevTask(title: "P2 早截止", status: .inProgress, deadline: soon, createdAt: now),
            DevTask(title: "P0", status: .inProgress, priority: .p0, createdAt: now),
            DevTask(title: "待开始 P0", status: .todo, priority: .p0, createdAt: now),
        ]
        #expect(DevTask.listOrder(tasks).map(\.title) == ["P0", "P2 早截止", "P2 晚截止", "P2 无截止", "待开始 P0"])
    }

    @Test func priorityAndDeadlineChangesAreNamed() {
        let task = DevTask(title: "照片分享", createdAt: now)
        var changed = task
        changed.priority = .p1
        #expect(DevTask.changeSummary(from: task, to: changed) == "改为 P1")
        changed = task
        changed.deadline = now
        #expect(DevTask.changeSummary(from: task, to: changed) == "修改了截止日期")
        #expect(DevTask.changeSummary(from: changed, to: task) == "去掉了截止日期")
    }

    @Test func deadlineCountsDownLikeAMilestone() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let today = calendar.startOfDay(for: now)
        let task = DevTask(title: "照片分享", deadline: today.addingTimeInterval(86_400 * 3), createdAt: now)
        #expect(task.daysToDeadline(from: now, calendar: calendar) == 3)
        #expect(DevTask(title: "无", createdAt: now).daysToDeadline(from: now) == nil)
    }

    @Test func deadlineReadsTheSameInTheListAndTheDetail() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let today = calendar.startOfDay(for: now)
        func label(inDays days: Int, status: DevTask.Status = .inProgress) -> DeadlineLabel? {
            DevTask(title: "照片分享", status: status, deadline: today.addingTimeInterval(86_400 * Double(days)),
                    createdAt: now).deadlineLabel(from: now, calendar: calendar)
        }
        #expect(label(inDays: -2) == DeadlineLabel(text: "已逾期 2 天", urgency: .due))
        #expect(label(inDays: 0) == DeadlineLabel(text: "今天截止", urgency: .due))
        #expect(label(inDays: 1) == DeadlineLabel(text: "明天截止", urgency: .near))
        #expect(label(inDays: 3) == DeadlineLabel(text: "3 天后截止", urgency: .near))
        let far = calendar.dateComponents([.month, .day], from: today.addingTimeInterval(86_400 * 10))
        #expect(label(inDays: 10) == DeadlineLabel(text: "\(far.month ?? 0)月\(far.day ?? 0)日截止", urgency: .calm))
        #expect(label(inDays: -2, status: .done) == nil)
        #expect(DevTask(title: "无", createdAt: now).deadlineLabel(from: now, calendar: calendar) == nil)
    }
}
