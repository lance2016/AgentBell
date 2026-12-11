import BellSupport
import Foundation
import Testing
@testable import BellCore

struct NewWorktreeTests {
    @Test func foldersSitBesideTheMainCheckoutNamedAfterTheBranch() {
        #expect(NewWorktree.folder(for: "feat/voice-cut", projectRoot: "/work/robot") == "/work/robot-voice-cut")
        #expect(NewWorktree.folder(for: "fix/a/b.c", projectRoot: "/work/robot/") == "/work/robot-b.c")
        #expect(NewWorktree.folder(for: "hotfix", projectRoot: "/work/robot") == "/work/robot-hotfix")
        #expect(NewWorktree.folder(for: "feat/a b~c", projectRoot: "/work/robot") == "/work/robot-a-b-c")
    }

    @Test func startsFromOriginsDefaultBranch() async throws {
        let repo = try await Repository()
        defer { repo.remove() }
        #expect(await NewWorktree.startPoint(projectRoot: repo.clone.path) == "origin/main")
        try await repo.git(["remote", "remove", "origin"])
        #expect(await NewWorktree.startPoint(projectRoot: repo.clone.path) == "main")
    }

    @Test func createsANewUntrackedBranchFromTheLatestOrigin() async throws {
        let repo = try await Repository()
        defer { repo.remove() }
        // origin moves on after the last fetch here.
        try repo.write("second\n", to: "app.txt")
        try await repo.git(["commit", "-qam", "second"])
        try await repo.git(["push", "-q", "origin", "main"])
        let latest = try await repo.git(["rev-parse", "HEAD"])
        try await repo.git(["reset", "-q", "--hard", "HEAD~1"])
        try await repo.git(["update-ref", "refs/remotes/origin/main", "HEAD"])

        let folder = try await NewWorktree.create(branch: "feat/voice-cut", from: "origin/main",
                                                  projectRoot: repo.clone.path)
        let worktree = URL(fileURLWithPath: folder)
        #expect(folder == repo.root.appendingPathComponent("clone-voice-cut").path)
        #expect(try await repo.git(["rev-parse", "--abbrev-ref", "HEAD"], in: worktree) == "feat/voice-cut")
        #expect(try await repo.git(["rev-parse", "HEAD"], in: worktree) == latest)
        #expect(try await repo.git(["config", "--get-regexp", "^branch\\.feat/voice-cut\\."], allowFailure: true).isEmpty)
        let listed = await ProjectCheckout.list(root: repo.clone.path)
        #expect(listed.contains { $0.branch == "feat/voice-cut" && !$0.isDetached })
    }

    @Test func refusesTakenOrInvalidNames() async throws {
        let repo = try await Repository()
        defer { repo.remove() }
        try await repo.git(["branch", "feat/taken"])
        await #expect(throws: NewWorktree.Failure.self) {
            try await NewWorktree.create(branch: "feat/taken", from: "main", projectRoot: repo.clone.path)
        }
        await #expect(throws: NewWorktree.Failure.self) {
            try await NewWorktree.create(branch: "feat/bad..name", from: "main", projectRoot: repo.clone.path)
        }
        try FileManager.default.createDirectory(at: repo.root.appendingPathComponent("clone-there"),
                                                withIntermediateDirectories: true)
        await #expect(throws: NewWorktree.Failure.self) {
            try await NewWorktree.create(branch: "feat/there", from: "main", projectRoot: repo.clone.path)
        }
        #expect(try await repo.git(["branch", "--list", "feat/there"]).isEmpty)
    }

    @Test func continuesAnExistingLocalBranchInItsOwnWorktree() async throws {
        let repo = try await Repository()
        defer { repo.remove() }
        try await repo.git(["switch", "-q", "-c", "fix/ask"])
        try repo.write("fix\n", to: "app.txt")
        try await repo.git(["commit", "-qam", "fix"])
        let tip = try await repo.git(["rev-parse", "HEAD"])
        try await repo.git(["switch", "-q", "main"])

        #expect(await BranchCheckout.place(branch: "fix/ask", projectRoot: repo.clone.path) == .newWorktree("fix/ask"))
        let folder = try await NewWorktree.add(existing: "fix/ask", projectRoot: repo.clone.path)
        let worktree = URL(fileURLWithPath: folder)
        #expect(folder == repo.root.appendingPathComponent("clone-ask").path)
        #expect(try await repo.git(["rev-parse", "--abbrev-ref", "HEAD"], in: worktree) == "fix/ask")
        #expect(try await repo.git(["rev-parse", "HEAD"], in: worktree) == tip)
        // The main checkout keeps its branch.
        #expect(try await repo.git(["branch", "--show-current"]) == "main")
        guard case .existing(let found) = await BranchCheckout.place(branch: "fix/ask", projectRoot: repo.clone.path) else {
            Issue.record("expected the new worktree")
            return
        }
        // git names the folder by its real path, /private/var for /var.
        #expect(URL(fileURLWithPath: found).resolvingSymlinksInPath() == worktree.resolvingSymlinksInPath())
        #expect(await BranchCheckout.place(branch: "main", projectRoot: repo.clone.path) == .newBranch)
    }

    @Test func makesABranchOnlyOnOriginTrackingIt() async throws {
        let repo = try await Repository()
        defer { repo.remove() }
        try await repo.git(["switch", "-q", "-c", "fix/remote"])
        try repo.write("remote\n", to: "app.txt")
        try await repo.git(["commit", "-qam", "remote"])
        try await repo.git(["push", "-q", "origin", "fix/remote"])
        let tip = try await repo.git(["rev-parse", "HEAD"])
        try await repo.git(["switch", "-q", "main"])
        try await repo.git(["branch", "-q", "-D", "fix/remote"])

        let state = try #require(await BranchCheckout.state(of: "fix/remote", projectRoot: repo.clone.path))
        #expect(state == .init(local: false, remote: true))
        let folder = try await NewWorktree.add(existing: "fix/remote", projectRoot: repo.clone.path)
        let worktree = URL(fileURLWithPath: folder)
        #expect(try await repo.git(["rev-parse", "HEAD"], in: worktree) == tip)
        #expect(try await repo.git(["rev-parse", "--abbrev-ref", "@{upstream}"], in: worktree) == "origin/fix/remote")
    }

    @Test func refusesAMissingBranchOrATakenFolder() async throws {
        let repo = try await Repository()
        defer { repo.remove() }
        await #expect(throws: NewWorktree.Failure.self) {
            try await NewWorktree.add(existing: "fix/nowhere", projectRoot: repo.clone.path)
        }
        #expect(await BranchCheckout.place(branch: "fix/nowhere", projectRoot: repo.clone.path) == .newBranch)
    }

    @Test func goesAroundAFolderTakenByAnotherBranch() async throws {
        let repo = try await Repository()
        defer { repo.remove() }
        try await repo.git(["branch", "fix/login"])
        try FileManager.default.createDirectory(at: repo.root.appendingPathComponent("clone-login"),
                                                withIntermediateDirectories: true)
        let folder = try await NewWorktree.add(existing: "fix/login", projectRoot: repo.clone.path)
        #expect(folder == repo.root.appendingPathComponent("clone-login-2").path)
    }

    @Test func aWorktreeDeletedByHandNoLongerHoldsItsBranch() async throws {
        let repo = try await Repository()
        defer { repo.remove() }
        try await repo.git(["switch", "-q", "-c", "fix/gone"])
        try repo.write("work\n", to: "app.txt")
        try await repo.git(["commit", "-qam", "work"])
        try await repo.git(["switch", "-q", "main"])
        let first = try await NewWorktree.add(existing: "fix/gone", projectRoot: repo.clone.path)
        try FileManager.default.removeItem(atPath: first)

        #expect(await BranchCheckout.place(branch: "fix/gone", projectRoot: repo.clone.path) == .newWorktree("fix/gone"))
        let again = try await NewWorktree.add(existing: "fix/gone", projectRoot: repo.clone.path)
        #expect(again == first)
    }

    @Test func aMergedBranchOrADetachedCommitIsNotContinued() async throws {
        let repo = try await Repository()
        defer { repo.remove() }
        try await repo.git(["switch", "-q", "-c", "fix/merged"])
        try repo.write("merged\n", to: "app.txt")
        try await repo.git(["commit", "-qam", "merged"])
        try await repo.git(["switch", "-q", "main"])
        try await repo.git(["merge", "-q", "--ff-only", "fix/merged"])
        try await repo.git(["push", "-q", "origin", "main"])
        #expect(await BranchCheckout.place(branch: "fix/merged", projectRoot: repo.clone.path) == .newBranch)

        let commit = String(try await repo.git(["rev-parse", "HEAD"]).prefix(7))
        #expect(await BranchCheckout.place(branch: commit, projectRoot: repo.clone.path) == .stay)
    }

    @Test func readsHowTheLocalBranchStandsAgainstOrigin() async throws {
        let repo = try await Repository()
        defer { repo.remove() }
        try await repo.git(["switch", "-q", "-c", "fix/split"])
        try repo.write("pushed\n", to: "app.txt")
        try await repo.git(["commit", "-qam", "pushed"])
        try await repo.git(["push", "-q", "-u", "origin", "fix/split"])
        try await repo.git(["reset", "-q", "--hard", "HEAD~1"])
        try repo.write("rewritten\n", to: "app.txt")
        try await repo.git(["commit", "-qam", "rewritten"])
        try await repo.git(["switch", "-q", "main"])

        #expect(await BranchCheckout.state(of: "fix/split", projectRoot: repo.clone.path)
            == .init(local: true, remote: true, ahead: 1, behind: 1))
    }

    @Test func detachedCheckoutsAreMarked() {
        let output = "worktree /work/robot\0HEAD 1111111aaaa\0branch refs/heads/main\0\0"
            + "worktree /reviews/robot\0HEAD 6f010a4bbbb\0detached\0\0"
        let checkouts = ProjectCheckout.parse(Data(output.utf8))
        #expect(checkouts.map(\.isDetached) == [false, true])
        #expect(checkouts.map(\.branch) == ["main", "6f010a4"])
    }

    private struct Repository {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("bell-worktree-\(UUID().uuidString)")
            .resolvingSymlinksInPath()
        var clone: URL { root.appendingPathComponent("clone") }
        var remote: URL { root.appendingPathComponent("remote.git") }
        let gitURL: URL

        init() async throws {
            let path = try #require(CommandLineTool.gitCandidates.first(where: FileManager.default.isExecutableFile(atPath:)))
            gitURL = URL(fileURLWithPath: path)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try await git(["init", "-q", "--bare", "-b", "main", remote.path], in: root)
            try await git(["init", "-q", "-b", "main", clone.path], in: root)
            for setting in [["user.email", "dev@example.test"], ["user.name", "dev"], ["commit.gpgsign", "false"]] {
                try await git(["config"] + setting)
            }
            try await git(["remote", "add", "origin", remote.path])
            try write("initial\n", to: "app.txt")
            try await git(["add", "app.txt"])
            try await git(["commit", "-qm", "base"])
            try await git(["push", "-q", "-u", "origin", "main"])
            try await git(["remote", "set-head", "origin", "main"])
        }

        @discardableResult
        func git(_ arguments: [String], in folder: URL? = nil, allowFailure: Bool = false) async throws -> String {
            let output = try await ProcessRunner.run(gitURL, arguments: arguments, currentDirectory: folder ?? clone)
            if !allowFailure { try #require(output.exitCode == 0, "git \(arguments): \(output.standardError)") }
            return String(decoding: output.standardOutput, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        func write(_ text: String, to name: String) throws {
            try Data(text.utf8).write(to: clone.appendingPathComponent(name))
        }

        func remove() { try? FileManager.default.removeItem(at: root) }
    }
}
