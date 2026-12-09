import Foundation
import Testing
@testable import BellCore

struct TaskReviewTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let report = """
    ## Review
    - MR https://gitlab.example.org/team/robot/-/merge_requests/718
    - 审查范围 feat/share → main
    - 源提交 3f2a9c1
    - 目标提交 77aa001
    - 模型 Opus

    ## P1
    - Upload.swift:42 重试没有上限
    """

    @Test func agentBellReportsCarryTheirBranchCommitAndMR() throws {
        let header = try #require(ReviewHeader(report))
        #expect(header.sourceBranch == "feat/share")
        #expect(header.targetBranch == "main")
        #expect(header.head == "3f2a9c1")
        #expect(header.mergeRequest == "https://gitlab.example.org/team/robot/-/merge_requests/718")
        let review = TaskReview(report: report, createdAt: now)
        #expect(review.title == "评审 feat/share → main")
        #expect(review.branch == "feat/share" && review.head == "3f2a9c1")
    }

    @Test func headersCarryTheMRsAuthorAndTitleWhenWritten() throws {
        let header = try #require(ReviewHeader("""
        ## Review
        - MR https://gitlab.example.org/team/robot/-/merge_requests/718
        - 标题 照片分享支持重试
        - 提交人 祖天培（zutianpei）
        - 审查范围 feat/share → main
        - 源提交 3f2a9c1
        """))
        #expect(header.mergeRequest == "https://gitlab.example.org/team/robot/-/merge_requests/718")
        #expect(header.mergeRequestNumber == 718)
        #expect(header.mergeRequestTitle == "照片分享支持重试")
        #expect(header.mergeRequestAuthor == "祖天培（zutianpei）")
        let older = try #require(ReviewHeader(report))
        #expect(older.mergeRequestAuthor == nil && older.mergeRequestTitle == nil)
        #expect(ReviewHeader.number(ofMergeRequest: "https://x/g/p/-/merge_requests/12/diffs") == 12)
        #expect(ReviewHeader.number(ofMergeRequest: "https://x/g/p") == nil)
    }

    @Test func otherTextIsTitledByItsFirstLine() {
        #expect(ReviewHeader("# 张三的意见\n- 命名不统一") == nil)
        let review = TaskReview(report: "# 张三的意见\n- 命名不统一", createdAt: now)
        #expect(review.title == "张三的意见")
        #expect(review.branch == nil)
    }

    @Test func reportsMatchOpenTasksOnTheirBranch() {
        let project = ProjectInfo(root: "/work/robot", branch: "feat/share")
        let onBranch = DevTask(title: "照片分享", status: .inProgress, createdAt: now)
            .linking(TaskWorkspace(sessionID: "s", directory: "/work/robot", project: project, at: now))
        var done = onBranch
        done.status = .done
        let elsewhere = DevTask(title: "别的", createdAt: now)
            .linking(TaskWorkspace(directory: "/work/robot", project: ProjectInfo(root: "/work/robot", branch: "main"), at: now))
        let header = ReviewHeader(report)!
        #expect(header.matchingTasks([elsewhere, onBranch]).map(\.id) == [onBranch.id])
        #expect(header.matchingTasks([done]).isEmpty)
        var cancelled = onBranch
        cancelled.status = .cancelled
        #expect(header.matchingTasks([cancelled]).isEmpty)
        var paused = onBranch
        paused.status = .paused
        #expect(header.matchingTasks([paused]).map(\.id) == [onBranch.id])
    }

    @Test func fileKeepsReportAndDispositionApart() {
        let review = TaskReview(report: report, createdAt: now)
            .handled(by: "s1")
            .disposed("## 已改\n- 重试加了上限 3 次", at: now)
        let text = ReviewDocument.render(review)
        #expect(text.contains("branch: feat/share"))
        #expect(text.contains("sessions: [s1]"))
        let read = ReviewDocument.parse(text, number: review.number)
        #expect(read == review)
        #expect(read.disposition == "### 已改\n- 重试加了上限 3 次")
        #expect(read.report.hasPrefix("## Review"))
    }

    @Test func aDispositionHeadingInsideTheReportStaysInTheReport() {
        let review = TaskReview(report: "# 张三的意见\n## 处置\n建议统一处置方式", createdAt: now)
        let read = ReviewDocument.parse(ReviewDocument.render(review), number: review.number)
        #expect(read.report == review.report)
        #expect(read.disposition.isEmpty)
    }

    @Test func archiveWritesEachRoundAsAFile() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = TaskArchive(root: root) { try FileManager.default.removeItem(at: $0) }
        var task = DevTask(title: "照片分享", status: .done, createdAt: now)
            .addingReview(TaskReview(report: report, createdAt: now))
            .addingReview(TaskReview(report: "# 第二轮\n- 再看一下命名", createdAt: now))
        #expect(task.status == .inProgress)
        #expect(task.reviews.map(\.number) == [1, 2])
        let stored = try archive.save(task, over: nil)
        let files = try FileManager.default.contentsOfDirectory(atPath: stored.folder.appendingPathComponent("reviews").path)
        #expect(files.sorted() == ["01 评审 feat-share → main.md", "02 第二轮.md"])
        #expect(archive.load().tasks.first?.task.reviews == task.reviews)

        task = task.removingReview(1)
        _ = try archive.save(task, over: stored)
        #expect(archive.load().tasks.first?.task.reviews.map(\.number) == [2])
    }

    @Test func briefCarriesTheCommitSummaryAndEarlierRounds() {
        let task = DevTask(title: "照片分享", deliveries: [TaskDelivery(repository: "robot", summary: "## 改了什么\n分片上传")],
                           createdAt: now)
            .addingReview(TaskReview(report: "# 第一轮\n- 命名", createdAt: now))
            .updatingReview(1) { $0.disposed("- 命名：不改，沿用接口文档", at: now) }
            .addingReview(TaskReview(report: report, createdAt: now))
        let brief = ReviewBrief.render(task: task, review: task.reviews[1], taskFolder: URL(fileURLWithPath: "/t"),
                                       directory: "/work/robot", branch: "feat/share")
        #expect(brief.contains("评审基于提交 `3f2a9c1`"))
        #expect(brief.contains("### 改了什么\n分片上传"))
        #expect(brief.contains("## 之前几轮的处置"))
        #expect(brief.contains("- 命名：不改，沿用接口文档"))
        #expect(brief.contains("### P1"))
        #expect(brief.contains("`## 处置结果`"))
    }

    @Test func outcomeIsWhatFollowsItsHeading() {
        #expect(ReviewBrief.outcome(in: "先看了一遍。\n\n## 处置结果\n- P1 已改") == "- P1 已改")
        #expect(ReviewBrief.outcome(in: "全部改完") == "全部改完")
    }
}
