import Foundation
import Testing
@testable import BellCore

struct BranchReturnTests {
    @Test func takesTheBranchOfTheLastStampedLine() {
        // The session itself moved to another branch mid-round: the later lines say so.
        let tail = """
        {"type":"user","gitBranch":"feat/a","message":{"content":"开始"}}
        {"type":"assistant","gitBranch":"feat/a","message":{"content":[{"type":"text","text":"好"}]}}
        {"type":"system","gitBranch":"feat/b","content":"switched"}
        {"type":"ai-title","aiTitle":"标题","sessionId":"s"}
        """
        #expect(Transcript.summarize(tail: tail, cutAtStart: false).branch == "feat/b")
    }

    @Test func ignoresBranchesQuotedInToolOutput() {
        let tail = """
        {"type":"user","gitBranch":"feat/a","message":{"content":"读一下记录"}}
        {"type":"user","gitBranch":"feat/a","message":{"content":[{"type":"tool_result","content":"{\\"gitBranch\\":\\"other\\"}"}]}}
        """
        #expect(Transcript.summarize(tail: tail, cutAtStart: false).branch == "feat/a")
    }

    @Test func noBranchOutsideARepositoryOrOnADetachedHead() {
        let outside = #"{"type":"user","gitBranch":"","message":{"content":"hi"}}"#
        let detached = #"{"type":"user","gitBranch":"HEAD","message":{"content":"hi"}}"#
        #expect(Transcript.summarize(tail: outside, cutAtStart: false).branch == nil)
        #expect(Transcript.summarize(tail: detached, cutAtStart: false).branch == nil)
        #expect(Transcript.summarize(tail: "", cutAtStart: false).branch == nil)
    }

    @Test func summarySavedBeforeBranchesStillDecodes() throws {
        let json = #"{"modifiedAt":0,"turns":[]}"#
        let summary = try JSONDecoder().decode(TranscriptSummary.self, from: Data(json.utf8))
        #expect(summary.branch == nil)
    }

    @Test func nothingToDoOnTheSessionsBranch() {
        #expect(BranchReturn.verdict(sessionBranch: "feat/a", current: "feat/a", changedFiles: 3, others: ["x"]) == .onBranch)
        #expect(BranchReturn.verdict(sessionBranch: nil, current: "main", changedFiles: 0, others: []) == .onBranch)
    }

    @Test func switchesOnlyAQuietCleanCheckout() {
        #expect(BranchReturn.verdict(sessionBranch: "feat/a", current: "feat/b", changedFiles: 0, others: []) == .canSwitch)
        #expect(BranchReturn.verdict(sessionBranch: "feat/a", current: nil, changedFiles: 0, others: []) == .canSwitch)
        guard case .blocked(let reasons) = BranchReturn.verdict(
            sessionBranch: "feat/a", current: "feat/b", changedFiles: 2, others: ["jira5510"]
        ) else {
            Issue.record("expected blocked")
            return
        }
        #expect(reasons.count == 2)
        #expect(reasons[0].contains("2 个未提交的改动"))
        #expect(reasons[1].contains("jira5510"))
    }

    @Test func checkoutsAreSharedOnlyInTheSameWorktree() {
        let main = ProjectInfo(root: "/r", branch: "feat/a")
        let mainAgain = ProjectInfo(root: "/r", branch: "feat/b")
        let worktree = ProjectInfo(root: "/r", branch: "feat/c", worktree: "/r-wt")
        #expect(main.sharesCheckout(with: mainAgain))
        #expect(!main.sharesCheckout(with: worktree))
        #expect(!main.sharesCheckout(with: ProjectInfo(root: "/other", branch: "feat/a")))
    }
}
