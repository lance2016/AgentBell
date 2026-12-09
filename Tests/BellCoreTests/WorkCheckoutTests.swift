import Foundation
import Testing
@testable import BellCore

struct WorkCheckoutTests {
    typealias Sandbox = ProjectInfoTests.Sandbox

    /// `app` on main, with linked worktrees `app/.claude/worktrees/one` and `two`.
    func repository() throws -> Sandbox {
        let box = try Sandbox()
        try box.write("app/.git/HEAD", "ref: refs/heads/main\n")
        for name in ["one", "two"] {
            try box.write("app/.git/worktrees/\(name)/HEAD", "ref: refs/heads/feat/\(name)\n")
            try box.write("app/.claude/worktrees/\(name)/.git", "gitdir: \(box.path("app/.git/worktrees/\(name)"))\n")
        }
        try box.mkdir("outside")
        return box
    }

    func line(cwd: String) -> String {
        json(["type": "user", "cwd": cwd, "message": ["role": "user", "content": "ok"]])
    }

    func edit(_ tool: String = "Edit", file: String, cwd: String) -> String {
        json(["type": "assistant", "cwd": cwd, "message": ["role": "assistant", "content": [
            ["type": "tool_use", "name": tool, "input": ["file_path": file]],
        ]]])
    }

    func json(_ object: [String: Any]) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }

    func scan(_ box: Sandbox, _ lines: [String], after previous: WorkCheckout.Scan? = nil,
              launch: String = "app") throws -> WorkCheckout.Scan? {
        let url = URL(fileURLWithPath: box.path("session.jsonl"))
        try lines.map { $0 + "\n" }.joined().write(to: url, atomically: true, encoding: .utf8)
        return WorkCheckout.scan(url, launch: ProjectInfo.lookup(cwd: box.path(launch)), after: previous)
    }

    @Test func followsACdIntoAWorktreeAndIgnoresTheShellResettingToTheLaunchFolder() throws {
        let box = try repository()
        let app = box.path("app"), one = box.path("app/.claude/worktrees/one")
        let result = try scan(box, [
            line(cwd: app),
            line(cwd: one),
            line(cwd: "\(one)/Sources"),
            line(cwd: app),
            line(cwd: box.path("outside")),
        ])
        #expect(result?.checkout == one)
    }

    @Test func aFileWrittenInTheLaunchCheckoutMovesBackAndOneInAWorktreeMovesThere() throws {
        let box = try repository()
        let app = box.path("app"), two = box.path("app/.claude/worktrees/two")
        let lines = [
            edit("Write", file: "\(two)/Sources/New.swift", cwd: app),
            edit(file: "\(app)/README.md", cwd: app),
        ]
        #expect(try scan(box, Array(lines.prefix(1)))?.checkout == two)
        #expect(try scan(box, lines)?.checkout == nil)
        // Reading a file is not working there.
        #expect(try scan(box, [edit("Read", file: "\(two)/a.swift", cwd: app)])?.checkout == nil)
    }

    @Test func aFileWrittenElsewhereCountsWhileTheShellStaysInAWorktree() throws {
        let box = try repository()
        let app = box.path("app"), one = box.path("app/.claude/worktrees/one")
        let two = box.path("app/.claude/worktrees/two")
        // The shell stays in `one`; the files are written by absolute path.
        #expect(try scan(box, [line(cwd: one), edit(file: "\(app)/Fix.swift", cwd: one), line(cwd: one)])?.checkout == nil)
        #expect(try scan(box, [line(cwd: one), edit(file: "\(two)/Fix.swift", cwd: one), line(cwd: one)])?.checkout == two)
        // Going back into `one` later is a move again.
        #expect(try scan(box, [line(cwd: one), edit(file: "\(app)/Fix.swift", cwd: one), line(cwd: app), line(cwd: one)])?.checkout == one)
    }

    @Test func claudeCodesOwnWorktreeMoveDropsWhatCameBefore() throws {
        let box = try repository()
        let app = box.path("app"), one = box.path("app/.claude/worktrees/one")
        let state = #"{"type":"worktree-state","worktreeSession":null,"sessionId":"s"}"#
        // Launched in `one` with EnterWorktree: the lines before it were in `app`.
        #expect(try scan(box, [line(cwd: app), state, line(cwd: one)], launch: "app/.claude/worktrees/one")?.checkout == nil)
        // Back out with ExitWorktree: the session is in `app` again, whatever came before.
        let reordered = #"{"sessionId":"s","worktreeSession":null, "type": "worktree-state"}"#
        #expect(try scan(box, [line(cwd: one), reordered, line(cwd: app)])?.checkout == nil)
    }

    @Test func picksUpWhereTheLastScanStoppedAndWaitsForAWholeLine() throws {
        let box = try repository()
        let app = box.path("app"), one = box.path("app/.claude/worktrees/one")
        let first = try scan(box, [line(cwd: app)])
        #expect(first?.checkout == nil)

        let url = URL(fileURLWithPath: box.path("session.jsonl"))
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        let partial = line(cwd: one)
        try handle.write(contentsOf: Data(partial.prefix(20).utf8))
        let waiting = WorkCheckout.scan(url, launch: ProjectInfo.lookup(cwd: app), after: first)
        #expect(waiting == first)
        try handle.write(contentsOf: Data((partial.dropFirst(20) + "\n").utf8))
        try handle.close()
        let next = WorkCheckout.scan(url, launch: ProjectInfo.lookup(cwd: app), after: waiting)
        #expect(next?.checkout == one)

        // Rewritten shorter: followed again from the start.
        let restarted = try scan(box, [line(cwd: app)], after: WorkCheckout.Scan(checkout: one, offset: 1_000_000))
        #expect(restarted?.checkout == nil)
    }

    @Test func outsideARepositoryNothingMoves() throws {
        let box = try repository()
        try box.mkdir("plain")
        #expect(try scan(box, [line(cwd: box.path("app/.claude/worktrees/one"))], launch: "plain")?.checkout == nil)
    }

    @Test func aSessionInAMovedToCheckoutTakesItsProjectAndBranchFromThere() {
        var tracker = SessionTracker()
        let record = AgentRecord(sessionId: "a", pid: 1, cwd: "/repo", name: "a", startedAt: 0, status: "idle")
        var summary = TranscriptSummary(modifiedAt: Date(timeIntervalSince1970: 0))
        summary.branch = "main"
        let projects = [
            "/repo": ProjectInfo(root: "/repo", branch: "main"),
            "/repo/wt": ProjectInfo(root: "/repo", branch: "feat/x", worktree: "/repo/wt"),
        ]
        func poll(_ checkout: String?) {
            tracker.applyPoll([record], at: Date(timeIntervalSince1970: 1), project: { projects[$0]! },
                              transcript: { _ in summary }, checkout: { _ in checkout })
        }

        poll("/repo/wt")
        let moved = tracker.live["a"]
        #expect(moved?.cwd == "/repo")
        #expect(moved?.workDirectory == "/repo/wt")
        #expect(moved?.project.worktree == "/repo/wt")
        // The stamps still say main; the checkout's own branch wins.
        #expect(moved?.workBranch == "feat/x")

        poll(nil)
        #expect(tracker.live["a"]?.project.worktree == nil)
        #expect(tracker.live["a"]?.workBranch == "main")
    }
}
