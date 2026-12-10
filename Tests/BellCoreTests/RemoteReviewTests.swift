import BellSupport
import Foundation
import Testing
@testable import BellCore

struct RemoteReviewTests {
    static let link = "https://gitlab.example.org/group/demo/-/merge_requests/12"
    static let project = ReviewProject(remote: "git@gitlab.example.org:group/demo.git")
    static let start = Date(timeIntervalSince1970: 1_800_000_000)

    static func record(mergeRequest: String? = link, title: String? = "修复 *重试* 逻辑", minutes: Double = 4) -> ReviewRecord {
        let plan = ReviewPlan(sourceBranch: "feat/retry", targetBranch: "main", head: "abc1234def", target: "0f0f0f0",
                              behind: 0, mergeRequest: mergeRequest, mergeRequestAuthor: "张三（zhangsan）",
                              mergeRequestTitle: title, directory: URL(fileURLWithPath: "/Users/dev/demo"),
                              diff: Data(), commits: "")
        let outcome = ReviewOutcome(report: "", sessionID: nil, checkout: URL(fileURLWithPath: "/tmp/review/demo"))
        return ReviewRecord(id: "r1", plan: plan, outcome: outcome, model: .recommended, focus: "",
                            startedAt: start, finishedAt: start.addingTimeInterval(minutes * 60))
    }

    static let report = """
    ## Review
    - MR \(link)

    ### P1-1 重试会重复写入
    `Sources/Retry.swift:12`
    ### P1-2 没有超时
    ### P3-1 命名
    """

    static func text(_ card: FeishuCard) -> String { ([card.title] + card.blocks + [card.note ?? ""]).joined(separator: "\n") }

    @Test func onlyAFullMRLinkIsARequest() throws {
        #expect(try RemoteReview.request(from: "帮忙看下 \(Self.link)").get() == .mergeRequest(project: Self.project, iid: 12))
        for text in ["", "!12", "feat/retry", "看看这个", "http://gitlab.example.org/group/demo/-/merge_requests/12"] {
            #expect(throws: UserFacingError.self) { try RemoteReview.request(from: text).get() }
        }
        let two = "\(Self.link) https://gitlab.example.org/group/demo/-/merge_requests/13"
        #expect(throws: UserFacingError.self) { try RemoteReview.request(from: two).get() }
    }

    @Test func namesTheMRByProjectAndNumber() {
        #expect(RemoteReview.name(.mergeRequest(project: Self.project, iid: 12), repository: "demo-local") == "demo !12")
        #expect(RemoteReview.name(.mergeRequest(project: nil, iid: 12), repository: "demo-local") == "demo-local !12")
        #expect(RemoteReview.name(.branch("feat/x"), repository: "demo-local") == "demo-local feat/x")
    }

    @Test func aFinishedCardSaysWhichMRAndCountsFindings() {
        let card = RemoteReview.finished(Self.record(), report: Self.report)
        #expect(card.title == "审查完成 · demo !12")
        #expect(card.tone == .orange)
        let text = Self.text(card)
        #expect(text.contains("group/demo !12"))
        #expect(text.contains("修复 \\*重试\\* 逻辑"))
        #expect(text.contains("张三（zhangsan）"))
        #expect(text.contains("feat/retry"))
        #expect(text.contains("P1 2 条"))
        #expect(text.contains("P3 1 条"))
        #expect(!text.contains("P0"))
        #expect(text.contains("4 分钟"))
        #expect(text.contains("(\(Self.link))"))
        // The findings themselves stay on this Mac.
        #expect(!text.contains("重复写入"))
    }

    @Test func aCleanReportIsGreen() {
        let card = RemoteReview.finished(Self.record(), report: "## 结论\n没有问题")
        #expect(card.tone == .green)
        #expect(Self.text(card).contains("没有列出问题"))
    }

    @Test func aBranchReviewHasNoLink() {
        let card = RemoteReview.finished(Self.record(mergeRequest: nil, title: nil), report: "")
        #expect(card.title == "审查完成 · demo feat/retry")
        #expect(!Self.text(card).contains("]("))
    }

    @Test func alreadyReviewedNamesTheCommit() {
        let card = RemoteReview.alreadyReviewed(Self.record(), report: Self.report)
        #expect(card.title == "已经审过 · demo !12")
        #expect(Self.text(card).contains("abc1234"))
        #expect(Self.text(card).contains("P1 2 条"))
    }

    @Test func failuresSayWhy() {
        let card = RemoteReview.failed(.mergeRequest(project: Self.project, iid: 12), repository: "demo",
                                       message: "源分支落后目标分支 3 个提交。")
        #expect(card.title == "审查没做完 · demo !12")
        #expect(card.tone == .red)
        #expect(Self.text(card).contains("落后目标分支 3 个提交"))
        #expect(Self.text(card).contains("(\(Self.link))"))
    }

    @Test func startedAndRunningNameTheMR() {
        let request = ReviewRequest.mergeRequest(project: Self.project, iid: 12)
        #expect(RemoteReview.started(request).title == "开始审查 demo !12")
        #expect(RemoteReview.running(request).title == "正在审查 demo !12")
    }
}
