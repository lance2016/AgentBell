import Foundation
import Testing
@testable import BellCore

struct PanelLayoutTests {
    let t0 = Date(timeIntervalSince1970: 1_000_000)

    func session(
        _ id: String,
        root: String,
        state: RoundState = .idle,
        started: TimeInterval = 0,
        since: TimeInterval = 0
    ) -> Session {
        Session(
            id: id, pid: 1, cwd: root, project: ProjectInfo(root: root, branch: "main"),
            name: id, startedAt: t0 + started, state: state, stateSince: t0 + since
        )
    }

    /// Weekly report sessions live on the 周报 page, not as a project of their own.
    @Test func reportSessionsAreNoProject() {
        var report = session("report", root: "/support/周报")
        report.project.weekly = WeeklyCheckout(days: "11月23日 – 11月29日")
        var closedReport = report
        closedReport.endedAt = t0 + 10
        #expect(PanelLayout.groups([session("a", root: "/a"), report]).map(\.id) == ["/a"])
        #expect(PanelLayout.projects(live: [report], recent: [closedReport]).isEmpty)
        #expect(PanelLayout.listed([closedReport, session("b", root: "/b")]).map(\.id) == ["b"])
    }

    @Test func sidebarDoesNotDiscoverGeneratedDirectoriesButHonorsPins() {
        let summary = "/Users/me/Library/Application Support/AgentBell/小结/123"
        let temp = "/private/var/folders/ab/xyz/T"
        let scratchpad = "/private/tmp/claude-501/task/scratchpad"
        let notes = "/Users/me/Documents/Notes"
        let nearby = "/Users/me/Library/Application Support/AgentBell Extras"
        let live = [summary, temp, scratchpad, notes, nearby].map { session($0, root: $0) }
        #expect(Set(PanelLayout.projects(live: live, recent: []).map(\.id)) == Set([notes, nearby]))
        #expect(PanelLayout.projects(live: live, recent: [], pinned: [scratchpad]).first?.id == scratchpad)
    }

    @Test func sidebarListsLiveProjectsThenOnesWithOnlyClosedSessions() {
        var closedA = session("closedA", root: "/a")
        closedA.endedAt = t0 + 50
        var closedD = session("closedD", root: "/d")
        closedD.endedAt = t0 + 60
        let projects = PanelLayout.projects(
            live: [session("idle", root: "/a"), session("wait", root: "/c", state: .waiting)],
            recent: [closedD, closedA]
        )
        #expect(projects.map(\.name) == ["c", "a", "d"])
        #expect(projects[1].live.map(\.id) == ["idle"])
        #expect(projects[1].closed.map(\.id) == ["closedA"])
        #expect(projects[2].live.isEmpty)
        #expect(projects[2].closed.map(\.id) == ["closedD"])
    }

    @Test func waitingProjectFirstThenWorking() {
        let groups = PanelLayout.groups([
            session("idle", root: "/a", started: 0),
            session("work", root: "/b", state: .working, started: 10),
            session("wait", root: "/c", state: .waiting, started: 20),
        ])
        #expect(groups.map(\.name) == ["c", "b", "a"])
    }

    /// A finished round not yet looked at goes above idle ones, however recent they are.
    @Test func finishedSessionsComeBeforeIdleOnes() {
        let groups = PanelLayout.groups([
            session("idle", root: "/a", since: 100),
            session("done", root: "/a", state: .completed, since: 10),
            session("otherIdle", root: "/b", since: 200),
            session("otherDone", root: "/c", state: .completed, since: 20),
        ])
        #expect(groups.map(\.name) == ["a", "c", "b"])
        #expect(groups[0].sessions.map(\.id) == ["done", "idle"])
    }

    /// Done asks for a look; working asks for nothing, so done goes first.
    @Test func finishedSessionsComeBeforeWorkingOnes() {
        let groups = PanelLayout.groups([
            session("work", root: "/a", state: .working, since: 300),
            session("done", root: "/b", state: .completed, since: 10),
            session("doneToo", root: "/c", state: .completed, since: 5),
            session("workToo", root: "/c", state: .working, since: 400),
        ])
        #expect(groups.map(\.name) == ["c", "b", "a"])
        #expect(groups[0].sessions.map(\.id) == ["doneToo", "workToo"])
    }

    /// The sidebar opens on the topmost pinned project, whoever waits elsewhere; without
    /// one, on the project looked at last; without that, on the first.
    @Test func opensOnThePinnedProjectFirst() {
        let projects = PanelLayout.projects(
            live: [session("wait", root: "/a", state: .waiting), session("idle", root: "/b"),
                   session("other", root: "/c")],
            recent: [], pinned: ["/gone", "/c", "/b"]
        )
        #expect(PanelLayout.openingProject(projects, pinned: ["/gone", "/c", "/b"], last: "/a") == "/c")
        #expect(PanelLayout.openingProject(projects, pinned: ["/gone"], last: "/b") == "/b")
        // The first listed, which pinning put on top.
        #expect(PanelLayout.openingProject(projects, pinned: [], last: "/gone") == "/c")
        #expect(PanelLayout.openingProject([], pinned: ["/a"], last: "/a") == nil)
    }

    @Test func pinsStayAboveOtherProjectsInBothLayouts() {
        let live = [
            session("wait", root: "/a", state: .waiting),
            session("work", root: "/b", state: .working),
            session("idle", root: "/c"),
        ]
        var closed = session("closed", root: "/d")
        closed.endedAt = t0
        let pinned = ["/c", "/d", "/missing", "/c"]
        #expect(PanelLayout.groups(live, pinned: pinned).map(\.id) == ["/c", "/a", "/b"])
        #expect(PanelLayout.projects(live: live, recent: [closed], pinned: pinned).map(\.id) == ["/c", "/d", "/a", "/b"])
    }

    @Test func insideGroupWaitingThenWorkingThenMostRecentlyActive() {
        let groups = PanelLayout.groups([
            session("quietLong", root: "/a", started: 0, since: 10),
            session("quietLately", root: "/a", started: 30, since: 80),
            session("work", root: "/a", state: .working, started: 0, since: 20),
            session("waitNew", root: "/a", state: .waiting, started: 5, since: 100),
            session("waitOld", root: "/a", state: .waiting, started: 40, since: 50),
        ])
        #expect(groups[0].sessions.map(\.id) == ["waitOld", "waitNew", "work", "quietLately", "quietLong"])
    }

    @Test func workingRoundsStartedLatelyComeFirst() {
        let groups = PanelLayout.groups([
            session("early", root: "/a", state: .working, since: 10),
            session("late", root: "/a", state: .background, since: 90),
        ])
        #expect(groups[0].sessions.map(\.id) == ["late", "early"])
    }

    @Test func quietProjectsByMostRecentActivity() {
        let groups = PanelLayout.groups([
            session("stale", root: "/a", started: 0, since: 10),
            session("fresh", root: "/b", started: 50, since: 90),
        ])
        #expect(groups.map(\.name) == ["b", "a"])
    }

    @Test func overallStatus() {
        #expect(PanelLayout.overallStatus([]) == .idle)
        #expect(PanelLayout.overallStatus([session("a", root: "/p")]) == .idle)
        #expect(PanelLayout.overallStatus([session("a", root: "/p", state: .working)]) == .working)
        #expect(PanelLayout.overallStatus([
            session("a", root: "/p", state: .waiting),
            session("b", root: "/p", state: .waiting),
            session("c", root: "/p", state: .failed),
        ]) == .waiting(count: 2))
        #expect(PanelLayout.overallStatus([session("a", root: "/p", state: .failed)]) == .failed)
    }

    @Test func nextAttentionIsLongestWaitingThenFailure() {
        #expect(PanelLayout.nextAttention([session("idle", root: "/p")]) == nil)
        let failed = session("failed", root: "/p", state: .failed, since: 1)
        #expect(PanelLayout.nextAttention([failed, session("work", root: "/p", state: .working)])?.id == "failed")
        let picked = PanelLayout.nextAttention([
            failed,
            session("newer", root: "/a", state: .waiting, since: 30),
            session("older", root: "/b", state: .waiting, since: 10),
        ])
        #expect(picked?.id == "older")
    }

    /// A click on the mascot goes to the session behind what it shows.
    @Test func mascotClickFollowsWhatTheMascotShows() {
        #expect(PanelLayout.mascotClick([session("idle", root: "/p")], celebrating: false) == .toggle)
        let waiting = session("wait", root: "/a", state: .waiting, since: 10)
        let done = session("done", root: "/b", state: .completed, since: 50)
        let work = session("work", root: "/c", state: .working, since: 40)
        #expect(PanelLayout.mascotClick([done, work, waiting], celebrating: true) == .jump("wait"))
        #expect(PanelLayout.mascotClick([work, done], celebrating: true) == .jump("done"))
        #expect(PanelLayout.mascotClick([work, done], celebrating: false) == .show("work"))
    }

    @Test func mascotClickPicksTheLatestFinishedAndBusySession() {
        let olderDone = session("olderDone", root: "/a", state: .completed, since: 10)
        let newerDone = session("newerDone", root: "/b", state: .completed, since: 20)
        #expect(PanelLayout.mascotClick([newerDone, olderDone], celebrating: true) == .jump("newerDone"))
        let work = session("work", root: "/a", state: .working, since: 10)
        let background = session("bg", root: "/b", state: .background, since: 20)
        #expect(PanelLayout.mascotClick([work, background], celebrating: false) == .show("bg"))
        var ended = session("ended", root: "/c", state: .completed, since: 30)
        ended.endedAt = t0 + 40
        #expect(PanelLayout.mascotClick([ended], celebrating: true) == .toggle)
    }
}

struct CopyTests {
    @Test func statusLabelsUseTheSuppliedDisplayName() {
        #expect(Copy.statusItemLabel(.idle, appName: "CodeMarten") == "CodeMarten")
        #expect(Copy.statusItemLabel(.working, appName: "CodeMarten") == "CodeMarten，有会话在工作")
        #expect(Copy.statusItemLabel(.waiting(count: 2), appName: "CodeMarten") == "CodeMarten，2 个会话等你")
        #expect(Copy.statusItemLabel(.failed, appName: "CodeMarten") == "CodeMarten，有会话出错")
    }

    let t0 = Date(timeIntervalSince1970: 1_000_000)

    func session(_ state: RoundState) -> Session {
        Session(id: "x", pid: 1, cwd: "/p", project: ProjectInfo(root: "/p", branch: nil),
                startedAt: t0, state: state, stateSince: t0)
    }

    @Test func header() {
        #expect(Copy.header([]) == nil)
        #expect(Copy.header([session(.idle), session(.interrupted)]) == nil)
        #expect(Copy.header([session(.idle), session(.completed)]) == "1 个做完")
        #expect(Copy.header([session(.working), session(.completed), session(.waiting)])
                == "1 个待确认 · 1 个做完 · 1 个在工作")
        #expect(Copy.header([session(.waiting), session(.failed), session(.background)]) == "1 个待确认 · 1 个出错 · 1 个在工作")
        #expect(Copy.header([session(.working), session(.working)]) == "2 个在工作")
    }

    @Test func elapsed() {
        #expect(Copy.elapsed(0) == "刚刚")
        #expect(Copy.elapsed(59) == "刚刚")
        #expect(Copy.elapsed(180) == "3 分")
        #expect(Copy.elapsed(3600) == "1 小时")
        #expect(Copy.elapsed(3900) == "1 小时 5 分")
        #expect(Copy.elapsed(-5) == "刚刚")
    }

    @Test func endedOverridesState() {
        var ended = session(.working)
        ended.endedAt = t0
        #expect(Copy.statusWord(ended) == "已结束")
        #expect(Copy.statusWord(session(.failed)) == "出错了")
    }
}
