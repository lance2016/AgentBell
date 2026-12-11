import BellHooks
import Foundation
import Testing
@testable import BellCore

struct SessionTrackerTests {
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    let project: (String) -> ProjectInfo = { ProjectInfo(root: $0, branch: "main") }

    func record(_ id: String, busy: Bool = false, pid: Int32? = 100, cwd: String = "/p") -> AgentRecord {
        AgentRecord(sessionId: id, pid: pid, cwd: cwd, name: id, startedAt: 0, status: busy ? "busy" : "idle")
    }

    @Test func listsSessionsWithPid() {
        var tracker = SessionTracker()
        tracker.applyPoll([record("a", busy: true), record("b"), record("c", pid: nil)], at: t0, project: project)
        #expect(Set(tracker.live.keys) == ["a", "b"])
        #expect(tracker.live["a"]?.state == .working)
        #expect(tracker.live["b"]?.state == .idle)
    }

    @Test func restoredSessionsWaitForTheFirstPoll() {
        var tracker = SessionTracker()
        tracker.restore([:], sessions: [])
        #expect(!tracker.hasPolled)
        tracker.applyPoll([], at: t0, project: project)
        #expect(tracker.hasPolled)
    }

    @Test func keepsStateSinceUntilStateChanges() {
        var tracker = SessionTracker()
        tracker.applyPoll([record("a", busy: true)], at: t0, project: project)
        tracker.applyPoll([record("a", busy: true)], at: t0 + 60, project: project)
        #expect(tracker.live["a"]?.stateSince == t0)
        tracker.applyPoll([record("a", busy: false)], at: t0 + 120, project: project)
        #expect(tracker.live["a"]?.state == .idle)
        #expect(tracker.live["a"]?.stateSince == t0 + 120)
    }

    @Test func aFinishedSessionStaysDoneUntilSeen() {
        var tracker = SessionTracker()
        tracker.applyPoll([record("a")], at: t0, project: project)
        let at = t0.timeIntervalSince1970 * 1000
        tracker.applyHook(HookEvent(event: "UserPromptSubmit", session: "a", at: at + 1000, prompt: "改一下"))
        tracker.applyHook(HookEvent(event: "Stop", session: "a", at: at + 10_000, reply: "改好了"))
        tracker.applyPoll([record("a")], at: t0 + 3600, project: project)
        #expect(tracker.live["a"]?.state == .completed)

        tracker.markSeen("a")
        #expect(tracker.live["a"]?.state == .idle)
        #expect(tracker.live["a"]?.stateSince == t0 + 10)
    }

    /// What the logs of 2026-12-11 showed for four rounds in five: Claude Code stays busy
    /// for some seconds after Stop, and the row went 做完 → 在工作 → 空闲 unread.
    @Test func theBusyTailAfterAStopLeavesTheRoundDone() {
        var tracker = SessionTracker()
        tracker.applyPoll([record("a", busy: true)], at: t0, project: project)
        let at = t0.timeIntervalSince1970 * 1000
        tracker.applyHook(HookEvent(event: "UserPromptSubmit", session: "a", at: at + 1000, prompt: "改一下"))
        tracker.applyHook(HookEvent(event: "Stop", session: "a", at: at + 10_000, reply: "改好了"))
        for seconds in [14.0, 16, 19, 22, 25, 60] {
            tracker.applyPoll([record("a", busy: seconds < 17)], at: t0 + seconds, project: project)
            #expect(tracker.live["a"]?.state == .completed)
        }
        #expect(tracker.live["a"]?.detail == "改好了")
        #expect(tracker.live["a"]?.stateSince == t0 + 10)
    }

    @Test func anIdleSessionCanBeMarkedUnseenAndAllSeenAtOnce() {
        var tracker = SessionTracker()
        tracker.applyPoll([record("a"), record("b"), record("c", busy: true)], at: t0, project: project)
        let at = t0.timeIntervalSince1970 * 1000
        tracker.applyHook(HookEvent(event: "UserPromptSubmit", session: "a", at: at + 1000))
        tracker.applyHook(HookEvent(event: "Stop", session: "a", at: at + 10_000, reply: "改好了"))
        tracker.markSeen("a")
        // "b" never had a hook speak for it; "c" is at work and stays as it is.
        tracker.markUnseen("a", at: t0 + 100)
        tracker.markUnseen("b", at: t0 + 100)
        tracker.markUnseen("c", at: t0 + 100)
        #expect(tracker.live["a"]?.state == .completed)
        #expect(tracker.live["a"]?.stateSince == t0 + 10)
        #expect(tracker.live["b"]?.state == .completed)
        #expect(tracker.live["b"]?.stateSince == t0)
        #expect(tracker.live["c"]?.state == .working)
        // Polling goes on saying idle; the mark stays.
        tracker.applyPoll([record("a"), record("b"), record("c", busy: true)], at: t0 + 200, project: project)
        #expect(tracker.live["b"]?.state == .completed)

        tracker.markAllSeen()
        #expect(tracker.live.values.map(\.state).sorted { $0.rawValue < $1.rawValue } == [.idle, .idle, .working])
    }

    /// Saved by a version before the mark existed: it reads, and a finished round is still done.
    @Test func roundsSavedWithoutTheUnseenMarkStillRead() throws {
        var tracker = SessionTracker()
        tracker.applyPoll([record("a", busy: true)], at: t0, project: project)
        let at = t0.timeIntervalSince1970 * 1000
        tracker.applyHook(HookEvent(event: "UserPromptSubmit", session: "a", at: at + 1000))
        tracker.applyHook(HookEvent(event: "Stop", session: "a", at: at + 10_000))
        var saved = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(tracker.rounds)) as? [String: [String: Any]])
        saved["a"]?["unseenSince"] = nil
        let old = try JSONDecoder().decode([String: HookState].self, from: JSONSerialization.data(withJSONObject: saved))
        #expect(old["a"]?.shown == .completed)
        #expect(old["a"].map(RoundMachine.seen)?.shown == .idle)
    }

    @Test func aNameGivenInLumoFollowsTheSession() {
        var tracker = SessionTracker()
        tracker.applyPoll([record("a")], at: t0, project: project)
        tracker.rename("a", to: "  支付重构 ")
        #expect(tracker.live["a"]?.title == "支付重构")
        #expect(tracker.titles == ["a": "支付重构"])
        // Polling rebuilds the row, not the name.
        tracker.applyPoll([record("a")], at: t0 + 10, project: project)
        #expect(tracker.live["a"]?.alias == "支付重构")
        // Closed, and resumed later with `claude --resume`.
        tracker.applyPoll([], at: t0 + 20, project: project)
        tracker.applyPoll([], at: t0 + 22, project: project)
        #expect(tracker.recent.first?.alias == "支付重构")
        tracker.rename("a", to: "支付重构 v2")
        #expect(tracker.recent.first?.title == "支付重构 v2")
        tracker.applyPoll([record("a")], at: t0 + 30, project: project)
        #expect(tracker.live["a"]?.alias == "支付重构 v2")
        // An empty name gives the session back its own.
        tracker.rename("a", to: " ")
        #expect(tracker.live["a"]?.alias == nil)
        #expect(tracker.live["a"]?.title == "a")
        #expect(tracker.titles.isEmpty)
    }

    @Test func namingASessionBackToItsOwnTitleDropsTheName() {
        var tracker = SessionTracker()
        tracker.applyPoll([record("a")], at: t0, project: project)
        tracker.rename("a", to: "支付重构")
        tracker.rename("a", to: " a ")
        #expect(tracker.titles.isEmpty)
        #expect(tracker.live["a"]?.alias == nil)
    }

    @Test func savedNamesComeBackWithTheirSessions() {
        var tracker = SessionTracker()
        let saved = Session(id: "a", pid: 1, cwd: "/p", project: project("/p"), startedAt: t0,
                            state: .idle, stateSince: t0, endedAt: t0)
        tracker.restore([:], sessions: [saved], titles: ["a": "支付重构"])
        #expect(tracker.recent.first?.title == "支付重构")
    }

    @Test func vanishedSessionMovesToRecent() {
        var tracker = SessionTracker()
        tracker.applyPoll([record("a"), record("b")], at: t0, project: project)
        tracker.applyPoll([record("b")], at: t0 + 10, project: project)
        #expect(tracker.isPendingClosure("a"))
        #expect(tracker.recent.isEmpty)
        tracker.applyPoll([record("b")], at: t0 + 11, project: project)
        #expect(tracker.live["a"] != nil)
        tracker.applyPoll([record("b")], at: t0 + 12, project: project)
        #expect(Array(tracker.live.keys) == ["b"])
        #expect(tracker.recent.map(\.id) == ["a"])
        #expect(tracker.recent.first?.endedAt == t0 + 12)
    }

    @Test func newestEndedComesFirst() {
        var tracker = SessionTracker()
        tracker.applyPoll([record("a"), record("b")], at: t0, project: project)
        tracker.applyPoll([record("b")], at: t0 + 10, project: project)
        tracker.applyPoll([record("b")], at: t0 + 12, project: project)
        tracker.applyPoll([], at: t0 + 20, project: project)
        tracker.applyPoll([], at: t0 + 22, project: project)
        #expect(tracker.recent.map(\.id) == ["b", "a"])
    }

    @Test func forgettingAProjectDropsOnlyItsClosedSessions() {
        var tracker = SessionTracker()
        tracker.applyPoll([record("a", cwd: "/p"), record("b", cwd: "/q"), record("c", cwd: "/p")],
                          at: t0, project: project)
        tracker.applyPoll([record("c", cwd: "/p")], at: t0 + 10, project: project)
        tracker.applyPoll([record("c", cwd: "/p")], at: t0 + 12, project: project)
        #expect(Set(tracker.recent.map(\.id)) == ["a", "b"])

        tracker.forgetClosed(project: "/p")
        #expect(tracker.recent.map(\.id) == ["b"])
        #expect(tracker.live["c"] != nil)
    }

    @Test func recentExpiresAfter24Hours() {
        var tracker = SessionTracker()
        tracker.applyPoll([record("a")], at: t0 - 2, project: project)
        tracker.applyPoll([], at: t0 - 1, project: project)
        tracker.applyPoll([], at: t0 + 1, project: project)
        tracker.applyPoll([], at: t0 + SessionTracker.recentRetention, project: project)
        #expect(tracker.recent.map(\.id) == ["a"])
        tracker.applyPoll([], at: t0 + 1 + SessionTracker.recentRetention, project: project)
        #expect(tracker.recent.isEmpty)
    }

    @Test func reappearingSessionLeavesRecent() {
        var tracker = SessionTracker()
        tracker.applyPoll([record("a")], at: t0, project: project)
        tracker.applyPoll([], at: t0 + 1, project: project)
        tracker.applyPoll([], at: t0 + 3, project: project)
        #expect(tracker.recent.map(\.id) == ["a"])
        tracker.applyPoll([record("a")], at: t0 + 4, project: project)
        #expect(tracker.recent.isEmpty)
        #expect(tracker.live["a"]?.endedAt == nil)
    }

    @Test func incompletePollDoesNotConfirmAClosure() {
        var tracker = SessionTracker()
        tracker.applyPoll([record("a"), record("b")], at: t0, project: project)
        tracker.applyPoll([record("b")], at: t0 + 2, project: project)
        tracker.applyPoll([record("b", busy: true)], at: t0 + 5, isComplete: false, project: project)
        #expect(tracker.live["a"] != nil)
        #expect(tracker.live["b"]?.state == .working)
        tracker.applyPoll([record("b")], at: t0 + 10, project: project)
        #expect(tracker.isPendingClosure("a"))
        tracker.applyPoll([record("a"), record("b")], at: t0 + 11, project: project)
        #expect(!tracker.isPendingClosure("a"))
        #expect(tracker.recent.isEmpty)
    }

    @Test func duplicateIdsKeepFirst() {
        var tracker = SessionTracker()
        tracker.applyPoll([record("a", pid: 1), record("a", pid: 2)], at: t0, project: project)
        #expect(tracker.live["a"]?.pid == 1)
    }
}
