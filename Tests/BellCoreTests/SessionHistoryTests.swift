import Foundation
import Testing
@testable import BellCore

struct SessionHistoryTests {
    let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }()

    /// A fresh `~/.claude/projects` stand-in.
    func projectsFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("history-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func write(_ lines: [String], to folder: URL, session: String, modified: Date) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(session + ".jsonl")
        try (lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: file.path)
    }

    func prompt(_ text: String, cwd: String) -> String {
        #"{"type":"user","cwd":"\#(cwd)","message":{"role":"user","content":"\#(text)"}}"#
    }

    @Test func scanFindsEachFolderWithItsCwdNewestFirst() throws {
        let root = try projectsFolder()
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        let robot = root.appendingPathComponent("-w-robot")
        try write([#"{"type":"ai-title","aiTitle":"串口"}"#, prompt("调串口", cwd: "/w/robot")],
                  to: robot, session: "a", modified: t0)
        try write([prompt("加日志", cwd: "/w/robot")], to: robot, session: "b", modified: t0 + 60)
        // A subagent's transcript sits in a folder under its session; it is no session of its own.
        try write([prompt("子任务", cwd: "/w/robot")], to: robot.appendingPathComponent("b/subagents"),
                  session: "agent-1", modified: t0)
        // A folder whose files never say where they ran is skipped.
        try write([#"{"type":"summary"}"#], to: root.appendingPathComponent("-w-unknown"), session: "c", modified: t0)

        let folders = SessionHistory.scan(root)
        #expect(folders.count == 1)
        #expect(folders.first?.cwd == "/w/robot")
        #expect(folders.first?.files.map(\.id) == ["b", "a"])
        #expect(folders.first?.files.first?.modifiedAt == t0 + 60)
    }

    @Test func foldersGroupUnderTheirProjectAndSkipWhatIsNoProject() {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        let file = { (id: String, at: Date) in
            SessionHistory.File(id: id, url: URL(fileURLWithPath: "/x/\(id).jsonl"), modifiedAt: at)
        }
        let folders = [
            SessionHistory.Folder(cwd: "/w/robot", files: [file("a", t0)]),
            // A worktree of the same repository joins it.
            SessionHistory.Folder(cwd: "/w/robot-wt", files: [file("b", t0 + 10)]),
            SessionHistory.Folder(cwd: "/w/review", files: [file("c", t0)]),
            SessionHistory.Folder(cwd: "/w/gone", files: [file("d", t0)]),
            SessionHistory.Folder(cwd: "/w/pet", files: [file("e", t0 + 5)]),
        ]
        let lookup = { (cwd: String) -> ProjectInfo in
            switch cwd {
            case "/w/robot-wt": ProjectInfo(root: "/w/robot", branch: "fix", worktree: cwd)
            case "/w/review": ProjectInfo(root: "/w/robot", branch: nil, worktree: cwd,
                                          review: ReviewCheckout())
            default: ProjectInfo(root: cwd, branch: "main")
            }
        }
        let projects = SessionHistory.projects(folders, lookup: lookup, exists: { $0 != "/w/gone" })
        #expect(projects.map(\.id) == ["/w/robot", "/w/pet"])
        #expect(projects.first?.entries.map(\.file.id) == ["b", "a"])
        #expect(projects.first?.entries.first?.project.worktree == "/w/robot-wt")
        #expect(projects.first?.latest == t0 + 10)
    }

    @Test func aFileReadsAsAnEndedSession() throws {
        let root = try projectsFolder()
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        let folder = root.appendingPathComponent("-w-robot")
        try write([prompt("调串口", cwd: "/w/robot"), #"{"type":"ai-title","aiTitle":"串口调试"}"#],
                  to: folder, session: "a", modified: t0)
        try write([#"{"type":"permission-mode","permissionMode":"default"}"#], to: folder, session: "empty", modified: t0)
        let project = ProjectInfo(root: "/w/robot", branch: "main")
        let entry = { (id: String) in
            SessionHistory.Entry(file: SessionHistory.File(id: id, url: folder.appendingPathComponent(id + ".jsonl"),
                                                           modifiedAt: t0),
                                 cwd: "/w/robot", project: project)
        }

        let session = try #require(SessionHistory.session(entry("a")))
        #expect(session.id == "a")
        #expect(session.isEnded)
        #expect(session.endedAt == t0)
        #expect(session.title == "串口调试")
        #expect(session.cwd == "/w/robot")
        // Opened and left without a prompt: nothing to come back to.
        #expect(SessionHistory.session(entry("empty")) == nil)
    }

    /// One 已关闭 list: what AgentBell saw close and what only the files hold, by date.
    @Test func closedSessionsMergeNewestFirstAndSeenOnesStandForTheirFile() {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        let project = ProjectInfo(root: "/w/robot", branch: "main")
        let seen = { (id: String, ended: Date) in
            Session(id: id, pid: 1, cwd: "/w/robot", project: project, startedAt: t0, state: .idle,
                    stateSince: t0, endedAt: ended)
        }
        let saved = { (id: String, at: Date) in
            SessionHistory.Entry(file: SessionHistory.File(id: id, url: URL(fileURLWithPath: "/x/\(id).jsonl"),
                                                           modifiedAt: at),
                                 cwd: "/w/robot", project: project)
        }
        let closed = SessionHistory.closed(
            seen: [seen("a", t0 + 300), seen("b", t0 + 100)],
            // "a" closed while AgentBell watched; its file is the same session.
            saved: [saved("a", t0 + 290), saved("c", t0 + 200), saved("d", t0)]
        )
        #expect(closed.map(\.id) == ["a", "c", "b", "d"])
        #expect(closed.first?.saved == nil)
        #expect(closed[1].saved?.file.id == "c")
    }

    @Test func daysReadAsPeopleSayThem() {
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 10))!
        let day = { (d: Int, month: Int) in calendar.date(from: DateComponents(year: 2026, month: month, day: d, hour: 21))! }
        #expect(SessionHistory.dayTitle(day(30, 11), now: now, calendar: calendar) == "今天")
        #expect(SessionHistory.dayTitle(day(29, 11), now: now, calendar: calendar) == "昨天")
        #expect(SessionHistory.dayTitle(day(27, 11), now: now, calendar: calendar) == "11月27日 周五")
        #expect(SessionHistory.dayTitle(day(2, 11), now: now, calendar: calendar) == "11月2日 周一")
    }
}
