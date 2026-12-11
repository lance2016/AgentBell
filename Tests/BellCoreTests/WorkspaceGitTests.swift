import Foundation
import Testing
@testable import BellCore
@testable import BellSupport

struct WorkspaceGitTests {
    @Test func protectsTheDefaultAndLongLivedBranches() {
        #expect(WorkspaceGit.isProtected("main", defaultBranch: "develop"))
        #expect(WorkspaceGit.isProtected("trunk-x", defaultBranch: "trunk-x"))
        #expect(WorkspaceGit.isProtected("release/2.8", defaultBranch: "main"))
        #expect(WorkspaceGit.isProtected(nil, defaultBranch: "main"))
        #expect(!WorkspaceGit.isProtected("fix/builtin-skill-seed-once", defaultBranch: "main"))
    }

    @Test func showsCheckOutputWithoutColorCodesOrBlankRuns() {
        let printed = "\u{1B}[31mERROR\u{1B}[39m: gitstatus failed\n\n\n  \nzsh:1: command not found: pre-commit"
        #expect(WorkspaceGit.readable(printed) == "ERROR: gitstatus failed\n\nzsh:1: command not found: pre-commit")
        #expect(WorkspaceGit.readable("one\n\ntwo") == "one\n\ntwo")
    }

    @Test func namesTheCommandACheckCouldNotFind() {
        #expect(WorkspaceGit.checkFailureMessage("zsh:1: command not found: pre-commit")
                == "推送前检查没通过：找不到命令 pre-commit。没有推送。")
        #expect(WorkspaceGit.checkFailureMessage("ruff check failed") == "推送前检查没通过，没有推送。")
    }

    @Test func readsThePathBetweenTheMarkers() {
        let printed = "welcome!\n__AGENTBELL_PATH__/opt/homebrew/bin:/usr/bin__AGENTBELL_PATH__"
        #expect(LoginShell.path(in: printed) == "/opt/homebrew/bin:/usr/bin")
        #expect(LoginShell.path(in: "no markers") == nil)
    }

    @Test func suggestsTheRepositorysOwnCheck() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("bell-check-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(WorkspaceGit.suggestedCheck(root: root.path) == nil)
        try Data(#"{"scripts":{"lint":"eslint ."}}"#.utf8).write(to: root.appendingPathComponent("package.json"))
        #expect(WorkspaceGit.suggestedCheck(root: root.path) == "npm run lint")
        try Data("repos: []\n".utf8).write(to: root.appendingPathComponent(".pre-commit-config.yaml"))
        #expect(WorkspaceGit.suggestedCheck(root: root.path)?.hasPrefix("pre-commit run --from-ref \"$BASE_SHA\"") == true)
    }

    @Test func pushesANewBranchToItsOwnNameNotItsUpstream() async throws {
        let repo = try await Repository()
        defer { repo.remove() }
        // Branched from origin/main, so its upstream is main: a plain `git push` could go there.
        try await repo.git(["switch", "-q", "-c", "feat/x", "--track", "origin/main"])
        try repo.write("feature\n", to: "app.txt")
        try await repo.git(["commit", "-qam", "feature"])

        let status = try #require(await WorkspaceGit.status(cwd: repo.clone.path))
        #expect(status.sync == .notOnRemote)
        #expect(status.defaultBranch == "main")
        let plan = try await WorkspaceGit.preparePush(cwd: repo.clone.path)
        #expect(!plan.force)
        #expect(plan.refusal == nil)
        #expect(plan.outgoing.map(\.subject) == ["feature"])
        #expect(plan.commandLine == "git push -u origin refs/heads/feat/x:refs/heads/feat/x")

        let mainBefore = try await repo.git(["rev-parse", "main"], in: repo.remote)
        try await WorkspaceGit.push(plan)
        #expect(try await repo.git(["rev-parse", "main"], in: repo.remote) == mainBefore)
        #expect(try await repo.git(["rev-parse", "feat/x"], in: repo.remote) == repo.git(["rev-parse", "HEAD"]))
        #expect(await WorkspaceGit.status(cwd: repo.clone.path)?.sync == .synced)
    }

    @Test func forcePushesAnAmendedCommitWithALease() async throws {
        let repo = try await Repository()
        defer { repo.remove() }
        try await repo.git(["switch", "-q", "-c", "fix/y"])
        try repo.write("long line\n", to: "app.txt")
        try await repo.git(["commit", "-qam", "fix"])
        try await repo.git(["push", "-q", "-u", "origin", "fix/y"])
        try repo.write("short\n", to: "app.txt")
        try await WorkspaceGit.commit(cwd: repo.clone.path, message: "fix", amend: true)

        let status = try #require(await WorkspaceGit.status(cwd: repo.clone.path))
        #expect(status.sync == .diverged(ahead: 1, behind: 1))
        #expect(status.changes == 0)
        let plan = try await WorkspaceGit.preparePush(cwd: repo.clone.path)
        #expect(plan.force)
        #expect(plan.refusal == nil)
        #expect(plan.overwritten.count == 1)
        #expect(plan.commandLine.contains("--force-with-lease=refs/heads/fix/y:\(plan.remoteHead ?? "?")"))

        try await WorkspaceGit.push(plan)
        #expect(await WorkspaceGit.status(cwd: repo.clone.path)?.sync == .synced)
    }

    @Test func doesNotOverwriteWhatOriginGotAfterThePlan() async throws {
        let repo = try await Repository()
        defer { repo.remove() }
        try await repo.git(["switch", "-q", "-c", "fix/z"])
        try repo.write("one\n", to: "app.txt")
        try await repo.git(["commit", "-qam", "one"])
        try await repo.git(["push", "-q", "-u", "origin", "fix/z"])
        try await repo.git(["commit", "-q", "--amend", "-m", "one again"])
        let plan = try await WorkspaceGit.preparePush(cwd: repo.clone.path)
        #expect(plan.force && plan.refusal == nil)

        // Pushed by the same person from elsewhere after the plan was read.
        let other = try await repo.secondClone(email: "mr@example.test")
        try await repo.git(["switch", "-q", "fix/z"], in: other)
        try Data("two\n".utf8).write(to: other.appendingPathComponent("app.txt"))
        try await repo.git(["commit", "-qam", "two"], in: other)
        try await repo.git(["push", "-q", "origin", "fix/z"], in: other)
        let originAfter = try await repo.git(["rev-parse", "fix/z"], in: repo.remote)

        await #expect(throws: WorkspaceGit.Failure.self) { try await WorkspaceGit.push(plan) }
        #expect(try await repo.git(["rev-parse", "fix/z"], in: repo.remote) == originAfter)
    }

    @Test func refusesToDropSomeoneElsesCommits() async throws {
        let repo = try await Repository()
        defer { repo.remove() }
        try await repo.git(["switch", "-q", "-c", "shared"])
        try await repo.git(["push", "-q", "-u", "origin", "shared"])
        let other = try await repo.secondClone(email: "colleague@example.test")
        try await repo.git(["switch", "-q", "shared"], in: other)
        try Data("theirs\n".utf8).write(to: other.appendingPathComponent("app.txt"))
        try await repo.git(["commit", "-qam", "theirs"], in: other)
        try await repo.git(["push", "-q", "origin", "shared"], in: other)
        try repo.write("mine\n", to: "app.txt")
        try await repo.git(["commit", "-qam", "mine"])

        let plan = try await WorkspaceGit.preparePush(cwd: repo.clone.path)
        #expect(plan.force)
        #expect(plan.refusal?.contains("别人的提交") == true)
        await #expect(throws: WorkspaceGit.Failure.self) { try await WorkspaceGit.push(plan) }
    }

    @Test func neverForcePushesMain() async throws {
        let repo = try await Repository()
        defer { repo.remove() }
        try await repo.git(["commit", "-q", "--amend", "-m", "base rewritten"])
        let plan = try await WorkspaceGit.preparePush(cwd: repo.clone.path)
        #expect(plan.force && plan.isProtected)
        #expect(plan.refusal?.contains("不会推送") == true)

        // Even a plan that says nothing against it is checked again when pushing.
        let forced = WorkspaceGit.PushPlan(
            directory: plan.directory, branch: "main", head: plan.head, remoteHead: plan.remoteHead, force: true,
            isProtected: false, behind: 0, outgoing: [], overwritten: [], fetchWarning: nil, refusal: nil
        )
        let before = try await repo.git(["rev-parse", "main"], in: repo.remote)
        await #expect(throws: WorkspaceGit.Failure.self) { try await WorkspaceGit.push(forced) }
        #expect(try await repo.git(["rev-parse", "main"], in: repo.remote) == before)
    }

    @Test func neverPushesMainEvenWhenItIsOnlyAhead() async throws {
        let repo = try await Repository()
        defer { repo.remove() }
        try repo.write("straight to main\n", to: "app.txt")
        try await repo.git(["commit", "-qam", "straight to main"])
        let plan = try await WorkspaceGit.preparePush(cwd: repo.clone.path)
        #expect(!plan.force && plan.isProtected)
        #expect(plan.refusal?.contains("不会推送") == true)

        // A plan that says nothing against it is refused when pushing all the same.
        let forged = WorkspaceGit.PushPlan(
            directory: plan.directory, branch: "main", head: plan.head, remoteHead: plan.remoteHead, force: false,
            isProtected: false, behind: 0, outgoing: [], overwritten: [], fetchWarning: nil, refusal: nil
        )
        let before = try await repo.git(["rev-parse", "main"], in: repo.remote)
        await #expect(throws: WorkspaceGit.Failure.self) { try await WorkspaceGit.push(forged) }
        #expect(try await repo.git(["rev-parse", "main"], in: repo.remote) == before)
    }

    @Test func checksOnlyACleanWorkingTree() async throws {
        let repo = try await Repository()
        defer { repo.remove() }
        let marker = repo.root.appendingPathComponent("ran")
        try repo.write("not committed\n", to: "app.txt")
        let status = try #require(await WorkspaceGit.status(cwd: repo.clone.path))

        let result = try await WorkspaceGit.runCheck("touch '\(marker.path)'", status: status)
        #expect(!result.passed)
        #expect(result.output.contains("app.txt"))
        #expect(!FileManager.default.fileExists(atPath: marker.path))
    }

    @Test func failsACheckThatFixesFilesItLeavesUncommitted() async throws {
        let repo = try await Repository()
        defer { repo.remove() }
        let status = try #require(await WorkspaceGit.status(cwd: repo.clone.path))

        let passing = try await WorkspaceGit.runCheck("true", status: status)
        #expect(passing.passed)
        // Exits 0 like a formatter that rewrites in place, but what is pushed is unchanged.
        #expect(!passing.leftChanges)
        let fixing = try await WorkspaceGit.runCheck("echo fixed > app.txt", status: status)
        #expect(!fixing.passed)
        #expect(fixing.leftChanges)
        #expect(fixing.output.contains("app.txt"))
    }

    @Test func foldsTrackedFixesIntoTheLastCommit() async throws {
        let repo = try await Repository()
        defer { repo.remove() }
        let before = try await repo.git(["rev-list", "--count", "HEAD"])
        try repo.write("fixed\n", to: "app.txt")
        try repo.write("scratch\n", to: "notes.txt")

        try await WorkspaceGit.amendTrackedChanges(cwd: repo.clone.path)
        #expect(try await repo.git(["rev-list", "--count", "HEAD"]) == before)
        #expect(try await repo.git(["log", "-1", "--format=%s"]) == "base")
        #expect(try await repo.git(["show", "HEAD:app.txt"]) == "fixed")
        #expect(try await repo.git(["status", "--porcelain"]) == "?? notes.txt")
    }

    @Test func commitsOnlyTheChangesThatWereShown() async throws {
        let repo = try await Repository()
        defer { repo.remove() }
        let before = try await repo.git(["rev-parse", "HEAD"])
        try repo.write("changed\n", to: "app.txt")
        let shown = try #require(await GitSnapshot.load(cwd: repo.clone.path)?.changes)
        // A file appears after the list was read: nothing is staged or committed.
        try repo.write("scratch\n", to: "notes.txt")
        await #expect(throws: WorkspaceGit.Failure.self) {
            try await WorkspaceGit.commit(cwd: repo.clone.path, message: "fix", amend: false, shown: shown)
        }
        #expect(try await repo.git(["rev-parse", "HEAD"]) == before)
        #expect(try await repo.git(["diff", "--cached", "--name-only"]).isEmpty)

        let fresh = try #require(await GitSnapshot.load(cwd: repo.clone.path)?.changes)
        try await WorkspaceGit.commit(cwd: repo.clone.path, message: "fix", amend: false, shown: fresh)
        #expect(try await repo.git(["rev-parse", "HEAD"]) != before)
        #expect(try await repo.git(["status", "--porcelain"]).isEmpty)
    }

    @Test func seesAMissingPreCommitHook() async throws {
        let repo = try await Repository()
        defer { repo.remove() }
        #expect(await WorkspaceGit.status(cwd: repo.clone.path)?.preCommitHookMissing == false)
        try repo.write("repos: []\n", to: ".pre-commit-config.yaml")
        #expect(await WorkspaceGit.status(cwd: repo.clone.path)?.preCommitHookMissing == true)
        let hook = repo.clone.appendingPathComponent(".git/hooks/pre-commit")
        try Data("#!/bin/sh\n".utf8).write(to: hook)
        #expect(await WorkspaceGit.status(cwd: repo.clone.path)?.preCommitHookMissing == false)
    }

    @Test func switchesBackOnlyWithNothingUncommitted() async throws {
        let repo = try await Repository()
        defer { repo.remove() }
        try await repo.git(["switch", "-q", "-c", "feat/a"])
        try await repo.git(["switch", "-q", "main"])

        try repo.write("changed\n", to: "app.txt")
        await #expect(throws: WorkspaceGit.Failure.self) {
            try await WorkspaceGit.switchBranch("feat/a", cwd: repo.clone.path)
        }
        #expect(try await repo.git(["branch", "--show-current"]) == "main")

        try await repo.git(["checkout", "-q", "--", "app.txt"])
        // Untracked files stay where they are and do not stop the switch.
        try repo.write("scratch\n", to: "notes.txt")
        try await WorkspaceGit.switchBranch("feat/a", cwd: repo.clone.path)
        #expect(try await repo.git(["branch", "--show-current"]) == "feat/a")
    }

    @Test func fastForwardsToWhatOriginGot() async throws {
        let repo = try await Repository()
        defer { repo.remove() }
        try await repo.git(["switch", "-q", "-c", "feat/ff"])
        try await repo.git(["push", "-q", "-u", "origin", "feat/ff"])
        let other = try await repo.secondClone(email: "mr@example.test")
        try await repo.git(["switch", "-q", "feat/ff"], in: other)
        try Data("theirs\n".utf8).write(to: other.appendingPathComponent("app.txt"))
        try await repo.git(["commit", "-qam", "from the other machine"], in: other)
        try await repo.git(["push", "-q", "origin", "feat/ff"], in: other)
        // An untracked file and a change elsewhere stay.
        try repo.write("notes\n", to: "notes.txt")

        try await WorkspaceGit.fastForward(cwd: repo.clone.path)
        #expect(try await repo.git(["log", "-1", "--format=%s"]) == "from the other machine")
        #expect(await WorkspaceGit.status(cwd: repo.clone.path)?.sync == .synced)
        #expect(FileManager.default.fileExists(atPath: repo.clone.appendingPathComponent("notes.txt").path))
    }

    @Test func rebasesOntoTheTargetOnlyWithNothingUncommitted() async throws {
        let repo = try await Repository()
        defer { repo.remove() }
        try await repo.git(["switch", "-q", "-c", "feat/r"])
        try repo.write("mine\n", to: "mine.txt")
        try await repo.git(["add", "mine.txt"])
        try await repo.git(["commit", "-qm", "mine"])
        try await repo.git(["push", "-q", "-u", "origin", "feat/r"])
        let other = try await repo.secondClone(email: "colleague@example.test")
        try Data("theirs\n".utf8).write(to: other.appendingPathComponent("theirs.txt"))
        try await repo.git(["add", "theirs.txt"], in: other)
        try await repo.git(["commit", "-qm", "theirs"], in: other)
        try await repo.git(["push", "-q", "origin", "main"], in: other)

        try repo.write("work in progress\n", to: "app.txt")
        await #expect(throws: WorkspaceGit.Failure.self) { try await WorkspaceGit.rebase(cwd: repo.clone.path, onto: "main") }
        #expect(try await repo.git(["log", "-1", "--format=%s"]) == "mine")
        try await repo.git(["checkout", "-q", "--", "app.txt"])

        #expect(try await WorkspaceGit.rebase(cwd: repo.clone.path, onto: "main") == .done)
        #expect(try await repo.git(["log", "--format=%s", "-3"]) == "mine\ntheirs\nbase")
        // Already pushed: the rewritten commit now splits from origin, all of it the user's own.
        let status = try #require(await WorkspaceGit.status(cwd: repo.clone.path))
        #expect(status.sync == .diverged(ahead: 2, behind: 1))
        #expect(status.rebase == nil)
    }

    @Test func readsConflictsInFilesWithChineseNames() async throws {
        let repo = try await Repository()
        defer { repo.remove() }
        try repo.write("base\n", to: "说明.txt")
        try await repo.git(["add", "说明.txt"])
        try await repo.git(["commit", "-qm", "doc"])
        try await repo.git(["push", "-q", "origin", "main"])
        try await repo.git(["switch", "-q", "-c", "feat/zh"])
        try repo.write("mine\n", to: "说明.txt")
        try await repo.git(["commit", "-qam", "mine"])
        let other = try await repo.secondClone(email: "colleague@example.test")
        try Data("theirs\n".utf8).write(to: other.appendingPathComponent("说明.txt"))
        try await repo.git(["commit", "-qam", "theirs"], in: other)
        try await repo.git(["push", "-q", "origin", "main"], in: other)

        #expect(try await WorkspaceGit.rebase(cwd: repo.clone.path, onto: "main") == .stopped(conflicts: ["说明.txt"]))
        try repo.write("both\n", to: "说明.txt")
        #expect(try await WorkspaceGit.continueRebase(cwd: repo.clone.path) == .done)
    }

    @Test func stopsOnAConflictThenContinuesOnceResolvedOrAborts() async throws {
        let repo = try await Repository()
        defer { repo.remove() }
        try await repo.git(["switch", "-q", "-c", "feat/c"])
        try repo.write("mine\n", to: "app.txt")
        try await repo.git(["commit", "-qam", "mine"])
        let before = try await repo.git(["rev-parse", "HEAD"])
        let other = try await repo.secondClone(email: "colleague@example.test")
        try Data("theirs\n".utf8).write(to: other.appendingPathComponent("app.txt"))
        try await repo.git(["commit", "-qam", "theirs"], in: other)
        try await repo.git(["push", "-q", "origin", "main"], in: other)

        #expect(try await WorkspaceGit.rebase(cwd: repo.clone.path, onto: "main") == .stopped(conflicts: ["app.txt"]))
        let stopped = try #require(await WorkspaceGit.status(cwd: repo.clone.path))
        #expect(stopped.rebase == WorkspaceGit.Rebase(branch: "feat/c", conflicts: ["app.txt"]))
        // Markers still in the file: not continued.
        await #expect(throws: WorkspaceGit.Failure.self) { try await WorkspaceGit.continueRebase(cwd: repo.clone.path) }

        try await WorkspaceGit.abortRebase(cwd: repo.clone.path)
        #expect(try await repo.git(["rev-parse", "HEAD"]) == before)
        #expect(await WorkspaceGit.status(cwd: repo.clone.path)?.rebase == nil)

        _ = try await WorkspaceGit.rebase(cwd: repo.clone.path, onto: "main")
        try repo.write("theirs and mine\n", to: "app.txt")
        #expect(try await WorkspaceGit.continueRebase(cwd: repo.clone.path) == .done)
        #expect(try await repo.git(["log", "--format=%s", "-3"]) == "mine\ntheirs\nbase")
        #expect(try await repo.git(["branch", "--show-current"]) == "feat/c")
    }

    @Test func skipsACommitTheResolutionLeftEmpty() async throws {
        let repo = try await Repository()
        defer { repo.remove() }
        try await repo.git(["switch", "-q", "-c", "feat/e"])
        try repo.write("mine\n", to: "app.txt")
        try await repo.git(["commit", "-qam", "mine"])
        let other = try await repo.secondClone(email: "colleague@example.test")
        try Data("theirs\n".utf8).write(to: other.appendingPathComponent("app.txt"))
        try await repo.git(["commit", "-qam", "theirs"], in: other)
        try await repo.git(["push", "-q", "origin", "main"], in: other)

        _ = try await WorkspaceGit.rebase(cwd: repo.clone.path, onto: "main")
        // Resolved by taking theirs: nothing of the commit is left.
        try repo.write("theirs\n", to: "app.txt")
        #expect(try await WorkspaceGit.continueRebase(cwd: repo.clone.path) == .done)
        #expect(try await repo.git(["log", "--format=%s", "-2"]) == "theirs\nbase")
    }

    @Test func continuingKeepsAFixMadeBesideTheClash() async throws {
        let repo = try await Repository()
        defer { repo.remove() }
        try repo.write("helper\n", to: "helper.txt")
        try await repo.git(["add", "helper.txt"])
        try await repo.git(["commit", "-qm", "helper"])
        try await repo.git(["push", "-q", "origin", "main"])
        try await repo.git(["switch", "-q", "-c", "feat/k"])
        try repo.write("mine\n", to: "app.txt")
        try await repo.git(["commit", "-qam", "mine"])
        let other = try await repo.secondClone(email: "colleague@example.test")
        try Data("theirs\n".utf8).write(to: other.appendingPathComponent("app.txt"))
        try await repo.git(["commit", "-qam", "theirs"], in: other)
        try await repo.git(["push", "-q", "origin", "main"], in: other)

        _ = try await WorkspaceGit.rebase(cwd: repo.clone.path, onto: "main")
        // The clash goes their way; a tracked file beside it was fixed and not staged.
        try repo.write("theirs\n", to: "app.txt")
        try repo.write("helper, fixed\n", to: "helper.txt")
        #expect(try await WorkspaceGit.continueRebase(cwd: repo.clone.path) == .done)
        #expect(try await repo.git(["log", "-1", "--format=%s"]) == "mine")
        #expect(try await repo.git(["show", "HEAD:helper.txt"]) == "helper, fixed")
    }

    private struct Repository {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("bell-push-\(UUID().uuidString)")
        var clone: URL { root.appendingPathComponent("clone") }
        var remote: URL { root.appendingPathComponent("remote.git") }
        let gitURL: URL

        init() async throws {
            let path = try #require(CommandLineTool.gitCandidates.first(where: FileManager.default.isExecutableFile(atPath:)))
            gitURL = URL(fileURLWithPath: path)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try await git(["init", "-q", "--bare", "-b", "main", remote.path], in: root)
            try await git(["init", "-q", "-b", "main", clone.path], in: root)
            try await configure(clone, email: "mr@example.test")
            try await git(["remote", "add", "origin", remote.path])
            try write("initial\n", to: "app.txt")
            try await git(["add", "app.txt"])
            try await git(["commit", "-qm", "base"])
            try await git(["push", "-q", "-u", "origin", "main"])
            try await git(["remote", "set-head", "origin", "main"])
        }

        func secondClone(email: String) async throws -> URL {
            let other = root.appendingPathComponent("other")
            try await git(["clone", "-q", remote.path, other.path], in: root)
            try await configure(other, email: email)
            return other
        }

        private func configure(_ folder: URL, email: String) async throws {
            for setting in [["user.email", email], ["user.name", email], ["commit.gpgsign", "false"]] {
                try await git(["config"] + setting, in: folder)
            }
        }

        @discardableResult
        func git(_ arguments: [String], in folder: URL? = nil) async throws -> String {
            let output = try await ProcessRunner.run(gitURL, arguments: arguments, currentDirectory: folder ?? clone)
            try #require(output.exitCode == 0, "git \(arguments): \(output.standardError)")
            return String(decoding: output.standardOutput, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        func write(_ text: String, to name: String) throws {
            try Data(text.utf8).write(to: clone.appendingPathComponent(name))
        }

        func remove() { try? FileManager.default.removeItem(at: root) }
    }
}
