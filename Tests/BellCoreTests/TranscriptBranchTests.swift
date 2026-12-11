import Foundation
import Testing
@testable import BellCore

struct TranscriptBranchTests {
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
}
