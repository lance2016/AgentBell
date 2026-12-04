import BellCore
import Foundation
import Testing
@testable import AgentBell

@MainActor
struct AssignedReviewFlowTests {
    private let url = "https://git.example.com/group/robot/-/merge_requests/739"

    private func request(head: String) -> AssignedMergeRequest {
        AssignedMergeRequest(url: url, iid: 739, project: "group/robot", title: "t", authorName: "张三",
                             authorUsername: "zhangsan", head: head, updatedAt: Date(), isDraft: false)
    }

    private func defaults() -> UserDefaults {
        let name = "AssignedReviewFlowTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func aHandledMarkOutlivesTheStoreAndEndsWithANewCommit() {
        let defaults = defaults()
        let store = AssignedReviewStore(defaults: defaults)
        store.setHandled(request(head: "a1"), true)
        #expect(store.standing(of: request(head: "a1")) == .handled)

        let reopened = AssignedReviewStore(defaults: defaults)
        #expect(reopened.standing(of: request(head: "a1")) == .handled)
        #expect(reopened.standing(of: request(head: "b2")) == .unreviewed)

        reopened.setHandled(request(head: "a1"), false)
        #expect(AssignedReviewStore(defaults: defaults).standing(of: request(head: "a1")) == .unreviewed)
    }

    @Test func anEmptyFormIsFilledAndTheSameMRKeepsItsDraft() {
        let state = PanelState()
        state.reviewAssigned(url)
        #expect(state.reviewWorkspace.message == url)
        #expect(state.pendingAssignedReview == nil)
        #expect(state.showsReportDetail)

        state.reviewWorkspace.focus = "重试是否会重复写入"
        state.closeReportDetail()
        state.reviewAssigned(url)
        #expect(state.reviewWorkspace.focus == "重试是否会重复写入")
        #expect(state.pendingAssignedReview == nil)
    }

    @Test func anotherReviewBeingWrittenIsReplacedOnlyWhenConfirmed() {
        let state = PanelState()
        state.reviewWorkspace.message = "feat/other-branch"
        state.reviewWorkspace.focus = "上次的关注点"
        state.reviewAssigned(url)
        #expect(state.reviewWorkspace.message == "feat/other-branch")
        #expect(state.pendingAssignedReview == url)
        #expect(state.reviewsSource == .assigned)
        #expect(!state.showsReportDetail)

        state.reviewAssigned(url, replacing: true)
        #expect(state.reviewWorkspace.message == url)
        #expect(state.reviewWorkspace.focus.isEmpty)
        #expect(state.showsReportDetail)
    }
}
