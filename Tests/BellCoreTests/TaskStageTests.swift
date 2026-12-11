import Foundation
import Testing
@testable import BellCore

struct TaskStageTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func workspace(_ sessionID: String?, cwd: String = "/work/robot", at offset: TimeInterval = 0) -> TaskWorkspace {
        let project = ProjectInfo(root: "/work/robot", branch: "feat/retry")
        let date = now.addingTimeInterval(offset)
        guard let sessionID else { return TaskWorkspace(directory: cwd, project: project, at: date) }
        return TaskWorkspace(sessionID: sessionID, directory: cwd, project: project, at: date)
    }

    private func review(_ number: Int, handled: Bool, sessions: [String] = []) -> TaskReview {
        TaskReview(number: number, title: "审查", report: "- 意见", branch: nil, head: nil, mergeRequest: nil,
                   disposition: handled ? "已处理" : "", sessionIDs: sessions, createdAt: now,
                   handledAt: handled ? now : nil)
    }

    private func issue(_ number: Int, sessions: [String]) -> TaskIssue {
        TaskIssue(number: number, title: "问题 \(number)", detail: "", source: .bug, status: .open, reason: "",
                  links: [], attachments: [], resolution: "", sessionIDs: sessions, createdAt: now, closedAt: nil,
                  extraProperties: [])
    }

    private func mergeRequest(_ state: TaskMergeRequest.State?) -> TaskMergeRequest {
        var made = TaskMergeRequest(url: "https://git.example.com/robot/api/-/merge_requests/726",
                                    sourceBranch: "feat/retry", targetBranch: "main", at: now)
        made.state = state
        return made
    }

    // MARK: - Stage

    @Test func taskWithoutSessionsHasNotStarted() {
        #expect(DevTask(title: "新任务", createdAt: now).stage == .notStarted)
    }

    @Test func linkedSessionMeansDeveloping() {
        let task = DevTask(title: "重试", status: .inProgress, sessions: [workspace("s1")], createdAt: now)
        #expect(task.stage == .developing)
    }

    @Test func stageTitlesUseTheAgreedTerms() {
        #expect(TaskStage.delivering.title == "待提交")
        #expect(TaskStage.handlingReview.title == "处理审查")
    }

    @Test func summaryWithoutMergeRequestMeansDelivering() {
        let task = DevTask(title: "重试", sessions: [workspace("s1")],
                           deliveries: [TaskDelivery(repository: "robot", summary: "## 改了什么")], createdAt: now)
        #expect(task.stage == .delivering)
    }

    @Test func mergeRequestWaitsUntilGitLabSaysMerged() {
        var task = DevTask(title: "重试", sessions: [workspace("s1")],
                           deliveries: [TaskDelivery(repository: "robot", summary: "x", mergeRequest: mergeRequest(nil))],
                           createdAt: now)
        #expect(task.stage == .awaitingMerge)
        task = task.settingMergeRequest(mergeRequest(.opened))
        #expect(task.stage == .awaitingMerge)
        task = task.settingMergeRequest(mergeRequest(.merged))
        #expect(task.stage == .merged)
    }

    @Test func closedMergeRequestGoesBackToDelivering() {
        var task = DevTask(title: "重试", sessions: [workspace("s1")],
                           deliveries: [TaskDelivery(repository: "robot", summary: "x", mergeRequest: mergeRequest(.closed))],
                           createdAt: now)
        #expect(task.stage == .delivering)
        task = task.updatingDelivery("robot") { delivery in
            var next = delivery
            next.summary = ""
            return next
        }
        #expect(task.stage == .developing)
    }

    @Test func deliversFromTheDirectoryLinkedLast() {
        let task = DevTask(title: "重试",
                           sessions: [workspace("s1", cwd: "/work/robot", at: 0), workspace("s2", cwd: "/work/robot-b", at: 60),
                                      workspace("s3", cwd: "/work/robot", at: 120)],
                           createdAt: now)
        #expect(task.workspaces.map(\.cwd) == ["/work/robot", "/work/robot-b"])
        #expect(task.recentDirectories == ["/work/robot", "/work/robot-b"])
        let later = task.linking(workspace("s4", cwd: "/work/robot-b", at: 180))
        #expect(later.recentDirectories == ["/work/robot-b", "/work/robot"])
    }

    @Test func openReviewComesBeforeTheMergeRequest() {
        let task = DevTask(title: "重试", sessions: [workspace("s1")], reviews: [review(1, handled: true), review(2, handled: false)],
                           deliveries: [TaskDelivery(repository: "robot", summary: "x", mergeRequest: mergeRequest(.merged))],
                           createdAt: now)
        #expect(task.stage == .handlingReview)
    }

    @Test func handledReviewsLeaveTheMergeRequestStage() {
        let task = DevTask(title: "重试", sessions: [workspace("s1")], reviews: [review(1, handled: true)],
                           deliveries: [TaskDelivery(repository: "robot", summary: "x", mergeRequest: mergeRequest(.opened))],
                           createdAt: now)
        #expect(task.stage == .awaitingMerge)
    }

    @Test func doneWinsOverEverythingElse() {
        let task = DevTask(title: "重试", status: .done, sessions: [workspace("s1")], reviews: [review(1, handled: false)],
                           createdAt: now)
        #expect(task.stage == .done)
    }

    @Test func cancelledEndsTheWorkLikeDoneAndPausedKeepsItsStage() {
        let cancelled = DevTask(title: "重试", status: .cancelled, sessions: [workspace("s1")], createdAt: now)
        #expect(cancelled.stage == .done)
        let paused = DevTask(title: "重试", status: .paused, sessions: [workspace("s1")], createdAt: now)
        #expect(paused.stage == .developing)
    }

    @Test func eachStageOpensTheTabItIsAbout() {
        #expect(TaskStage.notStarted.detailTab == .sessions)
        #expect(TaskStage.developing.detailTab == .sessions)
        #expect(TaskStage.delivering.detailTab == .delivery)
        #expect(TaskStage.awaitingMerge.detailTab == .delivery)
        #expect(TaskStage.handlingReview.detailTab == .delivery)
        #expect(TaskStage.merged.detailTab == .delivery)
        #expect(TaskStage.done.detailTab == .delivery)
    }

    @Test func summaryStartsOpenOnlyWhileDeliveringAndWhenDone() {
        #expect(TaskStage.allCases.filter(\.opensSummary) == [.delivering, .done])
    }

    // MARK: - Session purpose

    @Test func purposeComesFromWhatTheSessionWasHanded() {
        let task = DevTask(title: "重试", sessions: [workspace("s1"), workspace("s2"), workspace("s3"), workspace("s4")],
                           issues: [issue(3, sessions: ["s1"]), issue(5, sessions: ["s1"])],
                           reviews: [review(2, handled: false, sessions: ["s2"])],
                           deliveries: [TaskDelivery(repository: "robot", summary: "x",
                                                     summaryRun: SummaryRun(sessionID: "s3", workspace: "/work/robot",
                                                                            model: .opus, at: now))],
                           createdAt: now)
        #expect(task.purpose(ofSession: "s1") == "处理问题 #3 #5")
        #expect(task.purpose(ofSession: "s2") == "处理第 2 轮审查")
        #expect(task.purpose(ofSession: "s3") == "写小结")
        #expect(task.purpose(ofSession: "s4") == nil)
    }

    // MARK: - Summary freshness

    @Test func countsSessionsLinkedAfterTheSummary() {
        let run = SummaryRun(sessionID: "writer", workspace: "/work/robot", model: .opus, at: now)
        let task = DevTask(title: "重试",
                           sessions: [workspace("s1", at: -60), workspace("s2", cwd: "/work/robot-b", at: 60),
                                      workspace(nil, cwd: "/work/robot-c", at: 120)],
                           deliveries: [TaskDelivery(repository: "robot", summary: "x", summaryRun: run)], createdAt: now)
        #expect(task.sessionsAfterSummary(in: "robot") == 1)
        #expect(DevTask(title: "空", sessions: [workspace("s1", at: 60)], createdAt: now)
            .sessionsAfterSummary(in: "robot") == 0)
    }

    // MARK: - Merge request state from GitLab

    @Test func readsMergedStateAndTime() throws {
        let json = #"{"iid": 726, "state": "merged", "merged_at": "2026-12-02T03:04:05.123Z"}"#
        let (state, mergedAt) = try #require(MergeRequestPublisher.state(fromAPI: Data(json.utf8)))
        #expect(state == .merged)
        #expect(mergedAt == Date(timeIntervalSince1970: 1_796_180_645.123))
    }

    @Test func lockedCountsAsOpenAndUnknownIsRejected() {
        #expect(MergeRequestPublisher.state(fromAPI: Data(#"{"state": "locked"}"#.utf8))?.0 == .opened)
        #expect(MergeRequestPublisher.state(fromAPI: Data(#"{"state": "closed", "merged_at": null}"#.utf8))?.0 == .closed)
        #expect(MergeRequestPublisher.state(fromAPI: Data(#"{"state": "weird"}"#.utf8)) == nil)
        #expect(MergeRequestPublisher.state(fromAPI: Data("not json".utf8)) == nil)
    }

    @Test func mergeRequestStateSurvivesSavingAndOlderFilesStillLoad() throws {
        var made = mergeRequest(.merged)
        made.mergedAt = now
        made.checkedAt = now
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        #expect(try decoder.decode(TaskMergeRequest.self, from: encoder.encode(made)) == made)
        let old = #"{"url": "https://git.example.com/a/b/-/merge_requests/1", "sourceBranch": "x", "targetBranch": "main", "at": "2026-12-01T00:00:00Z"}"#
        let loaded = try decoder.decode(TaskMergeRequest.self, from: Data(old.utf8))
        #expect(loaded.state == nil && loaded.checkedAt == nil)
    }
}

extension DevTask {
    /// The MR of the task's only repository, `robot` in these tests.
    func settingMergeRequest(_ request: TaskMergeRequest?, in repository: String = "robot") -> DevTask {
        updatingDelivery(repository) { delivery in
            var next = delivery
            next.mergeRequest = request
            return next
        }
    }
}
