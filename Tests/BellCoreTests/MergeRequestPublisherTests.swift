import BellSupport
import Foundation
import Testing
@testable import BellCore

struct MergeRequestPublisherTests {
    private let link = "https://gitlab.example.org/platform/team/robot/-/merge_requests/12"

    @Test func readsUsernamesHoweverTheyAreSeparated() {
        #expect(MergeRequestPublisher.usernames(" @zhang.san, li.si，wang、 zhao ") == ["zhang.san", "li.si", "wang", "zhao"])
        #expect(MergeRequestPublisher.usernames("  ").isEmpty)
    }

    @Test func findsMembersByUsernameOrName() {
        let member = MergeRequestPublisher.Member(username: "tianpei.zu", name: "祖天培")
        #expect(member.matches("TIANPEI"))
        #expect(member.matches("天培"))
        #expect(member.matches(""))
        #expect(!member.matches("huang"))
    }

    @Test func findsTheLinkInWhatGlabPrints() {
        let printed = "Creating merge request for feat/x into main in platform/team/robot\n\n!12 Retry (feat/x)\n \(link)\n"
        #expect(MergeRequestPublisher.mergeRequestURL(in: printed) == link)
        #expect(MergeRequestPublisher.mergeRequestURL(in: "nothing here") == nil)
    }

    @Test func createsOrUpdatesWithValuesThatCannotBecomeFlags() throws {
        let project = try #require(ReviewProject(remote: "git@gitlab.example.org:platform/team/robot.git"))
        let draft = MergeRequestPublisher.Draft(title: "-rf", description: "## 改了什么", targetBranch: "main",
                                                assignees: ["me"], reviewers: [], pushFirst: false)
        let fresh = check(project: project, existing: nil)
        #expect(MergeRequestPublisher.arguments(for: draft, check: fresh) == [
            "mr", "create", "--source-branch=feat/x", "--repo=https://gitlab.example.org/platform/team/robot",
            "--target-branch=main", "--title=-rf", "--description=## 改了什么", "--yes", "--assignee=me"
        ])
        let open = TaskMergeRequest(url: link, sourceBranch: "feat/x", targetBranch: "main", at: Date())
        let update = MergeRequestPublisher.arguments(for: draft, check: check(project: project, existing: open))
        #expect(update.prefix(3) == ["mr", "update", "12"])
        #expect(!update.contains { $0.hasPrefix("--source-branch") })
    }

    @Test func refusesAProtectedSourceOrTheSameBranchOnBothSides() {
        let refusal = { MergeRequestPublisher.sourceRefusal(branch: $0, target: $1, defaultBranch: "develop") }
        #expect(refusal("main", "main")?.contains("不能从 main 发起 MR") == true)
        #expect(refusal("main", "feat/x")?.contains("不能从 main 发起 MR") == true)
        #expect(refusal("develop", "main") != nil)
        #expect(refusal("release/artc", "main") != nil)
        #expect(refusal("feat/x", "feat/x")?.contains("同一个分支") == true)
        #expect(refusal("feat/x", "main") == nil)
    }

    @Test func neverPushesMainOrMakesAnMRFromIt() async throws {
        let repo = try await Repository()
        defer { repo.remove() }
        try repo.write("straight to main\n", to: "app.txt")
        try await repo.git(["commit", "-qam", "straight to main"])
        let calls = repo.root.appendingPathComponent("calls.txt")
        let glab = try repo.fakeGlab("""
        if [ "$1" = api ]; then
          case "$4" in
            user) printf '%s' '{"username":"me"}' ;;
            'projects/platform%2Fteam%2Frobot') printf '%s' '{"default_branch":"main"}' ;;
            *) printf '[]' ;;
          esac
          exit 0
        fi
        printf '%s\\n' "$@" >> '\(calls.path)'
        """)
        let check = try await MergeRequestPublisher.check(directory: repo.clone, glab: glab)
        #expect(check.branch == "main")
        #expect(check.push == .ahead(1))
        let draft = MergeRequestPublisher.Draft(title: "TTS", description: "x", targetBranch: "main",
                                                assignees: [], reviewers: [], pushFirst: true)
        let before = try await repo.git(["rev-parse", "main"], in: repo.root.appendingPathComponent("remote.git"))
        let error = await #expect(throws: UserFacingError.self) {
            try await MergeRequestPublisher.publish(draft, check: check, glab: glab, now: Date())
        }
        #expect(error?.message.contains("不能从 main 发起 MR") == true)
        #expect(try await repo.git(["rev-parse", "main"], in: repo.root.appendingPathComponent("remote.git")) == before)
        #expect(!FileManager.default.fileExists(atPath: calls.path))
    }

    @Test func saysWhatGitLabAnsweredWhenItMadeNoMR() async throws {
        let repo = try await Repository()
        defer { repo.remove() }
        try await repo.git(["switch", "-q", "-c", "feat/x"])
        try await repo.git(["push", "-q", "origin", "feat/x"])
        let glab = try repo.fakeGlab("""
        if [ "$1" = api ]; then
          case "$4" in
            user) printf '%s' '{"username":"me"}' ;;
            'projects/platform%2Fteam%2Frobot') printf '%s' '{"default_branch":"main"}' ;;
            *) printf '[]' ;;
          esac
          exit 0
        fi
        printf '%s\\n' 'POST merge_requests: 422 {message: [Branch conflict]}' >&2
        exit 1
        """)
        let check = try await MergeRequestPublisher.check(directory: repo.clone, glab: glab)
        let draft = MergeRequestPublisher.Draft(title: "TTS", description: "x", targetBranch: "main",
                                                assignees: [], reviewers: [], pushFirst: false)
        let failure = await #expect(throws: MergeRequestPublisher.DeliveryFailure.self) {
            try await MergeRequestPublisher.publish(draft, check: check, glab: glab, now: Date())
        }
        #expect(failure?.message.contains("422") == true)
        #expect(failure?.pending != nil)
    }

    @Test func checksTheBranchThenPushesAndCreatesTheMR() async throws {
        let repo = try await Repository()
        defer { repo.remove() }
        try await repo.git(["switch", "-c", "feat/x"])
        try repo.write("retry\n", to: "app.txt")
        try await repo.git(["commit", "-am", "feature"])
        try repo.write("not committed\n", to: "app.txt")
        let calls = repo.root.appendingPathComponent("calls.txt")
        let glab = try repo.fakeGlab("""
        if [ "$1" = api ]; then
          case "$4" in
            user) printf '%s' '{"username":"me"}' ;;
            'projects/platform%2Fteam%2Frobot') printf '%s' '{"default_branch":"develop"}' ;;
            'projects/platform%2Fteam%2Frobot/merge_requests?'*) printf '[]' ;;
            'projects/platform%2Fteam%2Frobot/members/all?per_page=100&page=1')
              printf '%s' '[{"username":"root","name":"Administrator","state":"active"},{"username":"tianpei.zu","name":"祖天培","state":"active"},{"username":"gone","name":"离职","state":"blocked"},{"username":"max.huang","name":"黄波浪","state":"active"}]' ;;
            *) exit 10 ;;
          esac
          exit 0
        fi
        for argument in "$@"; do printf '%s\\n' "$argument" >> '\(calls.path)'; done
        printf '%s\\n' '!12 Retry (feat/x)' ' \(link)'
        """)

        let dirty = try await MergeRequestPublisher.check(directory: repo.clone, glab: glab)
        #expect(dirty.branch == "feat/x")
        #expect(dirty.username == "me")
        #expect(dirty.defaultTarget == "develop")
        #expect(dirty.existing == nil)
        #expect(dirty.hasUncommittedChanges)
        #expect(dirty.push == .notOnRemote)
        #expect(dirty.members.map(\.username) == ["max.huang", "tianpei.zu"])

        try await repo.git(["checkout", "app.txt"])
        let check = try await MergeRequestPublisher.check(directory: repo.clone, glab: glab)
        #expect(!check.hasUncommittedChanges)
        var draft = MergeRequestPublisher.Draft(title: "Retry", description: "## 改了什么\n重试", targetBranch: "main",
                                                assignees: ["me"], reviewers: ["li.si", "wang"], pushFirst: false)
        await #expect(throws: UserFacingError.self) {
            try await MergeRequestPublisher.publish(draft, check: check, glab: glab, now: Date())
        }

        draft.pushFirst = true
        let made = try await MergeRequestPublisher.publish(draft, check: check, glab: glab, now: Date())
        #expect(made.url == link)
        #expect(made.sourceBranch == "feat/x")
        #expect(made.targetBranch == "main")
        let pushed = try await repo.git(["ls-remote", "--heads", "origin", "refs/heads/feat/x"])
        #expect(!pushed.isEmpty)
        let arguments = try String(contentsOf: calls, encoding: .utf8)
        #expect(arguments.contains("--reviewer=li.si,wang\n"))
        #expect(arguments.contains("--assignee=me\n"))
        #expect(arguments.contains("--description=## 改了什么\n重试\n"))

        try repo.write("more\n", to: "app.txt")
        try await repo.git(["commit", "-am", "more"])
        let ahead = try await MergeRequestPublisher.check(directory: repo.clone, glab: glab)
        #expect(ahead.push == .ahead(1))
    }

    @Test func refusesABranchThatOriginHasMovedOn() async throws {
        let repo = try await Repository()
        defer { repo.remove() }
        try await repo.git(["switch", "-c", "feat/x"])
        try await repo.git(["push", "-q", "origin", "feat/x"])
        // Someone else pushes to the same branch from their own clone.
        let other = repo.root.appendingPathComponent("other")
        try await repo.git(["clone", "-q", "-b", "feat/x", repo.root.appendingPathComponent("remote.git").path, other.path], in: repo.root)
        try Data("theirs\n".utf8).write(to: other.appendingPathComponent("app.txt"))
        try await repo.git(["-c", "user.email=o@example.test", "-c", "user.name=O", "commit", "-qam", "theirs"], in: other)
        try await repo.git(["push", "-q", "origin", "feat/x"], in: other)
        try repo.write("mine\n", to: "app.txt")
        try await repo.git(["commit", "-qam", "mine"])
        let glab = try repo.fakeGlab("exit 10")

        let error = await #expect(throws: UserFacingError.self) {
            try await MergeRequestPublisher.check(directory: repo.clone, glab: glab)
        }
        #expect(error?.message.contains("本地没有的提交") == true)
    }

    @Test func tellsWhetherTheBranchNeedsARebaseOntoTheTarget() async throws {
        let repo = try await Repository()
        defer { repo.remove() }
        try await repo.git(["switch", "-c", "feat/x"])
        try repo.write("mine\n", to: "mine.txt")
        try await repo.git(["add", "mine.txt"])
        try await repo.git(["commit", "-qm", "mine"])
        #expect(try await MergeRequestPublisher.baseState(directory: repo.clone, target: "main") == .upToDate)

        try await repo.pushToMain(fromOther: "theirs\n")
        #expect(try await MergeRequestPublisher.baseState(directory: repo.clone, target: "main") == .behind(1))
        await #expect(throws: UserFacingError.self) {
            try await MergeRequestPublisher.baseState(directory: repo.clone, target: "no-such-branch")
        }

        try await repo.git(["rebase", "-q", "origin/main"])
        #expect(try await MergeRequestPublisher.baseState(directory: repo.clone, target: "main") == .upToDate)
    }

    @Test func refusesToPublishWhenBehindTheTargetOrMovedSinceTheCheck() async throws {
        let repo = try await Repository()
        defer { repo.remove() }
        try await repo.git(["switch", "-c", "feat/x"])
        try repo.write("mine\n", to: "mine.txt")
        try await repo.git(["add", "mine.txt"])
        try await repo.git(["commit", "-qm", "mine"])
        try await repo.git(["push", "-q", "origin", "feat/x"])
        let glab = try repo.fakeGlab("""
        if [ "$1" = api ]; then
          case "$4" in
            user) printf '%s' '{"username":"me"}' ;;
            'projects/platform%2Fteam%2Frobot') printf '%s' '{"default_branch":"main"}' ;;
            *) printf '[]' ;;
          esac
          exit 0
        fi
        printf '%s\n' ' \(link)'
        """)
        let draft = MergeRequestPublisher.Draft(title: "Retry", description: "x", targetBranch: "main",
                                                assignees: [], reviewers: [], pushFirst: false)

        try await repo.pushToMain(fromOther: "theirs\n")
        let behind = try await MergeRequestPublisher.check(directory: repo.clone, glab: glab)
        let rebaseError = await #expect(throws: UserFacingError.self) {
            try await MergeRequestPublisher.publish(draft, check: behind, glab: glab, now: Date())
        }
        #expect(rebaseError?.message.contains("变基到 origin/main") == true)

        try await repo.git(["rebase", "-q", "origin/main"])
        try await repo.git(["push", "-qf", "origin", "feat/x"])
        let check = try await MergeRequestPublisher.check(directory: repo.clone, glab: glab)
        try repo.write("later\n", to: "mine.txt")
        try await repo.git(["commit", "-qam", "later"])
        let movedError = await #expect(throws: UserFacingError.self) {
            try await MergeRequestPublisher.publish(draft, check: check, glab: glab, now: Date())
        }
        #expect(movedError?.message.contains("新的提交") == true)

        try await repo.git(["reset", "-q", "--hard", "HEAD~1"])
        let made = try await MergeRequestPublisher.publish(draft, check: check, glab: glab, now: Date())
        #expect(made.url == link)
    }

    @Test func recoversCreatedMRWhenGlabLosesTheReply() async throws {
        let repo = try await Repository()
        defer { repo.remove() }
        try await repo.git(["switch", "-c", "feat/x"])
        let now = Date()
        let stamp = ISO8601DateFormatter().string(from: now)
        let flag = repo.root.appendingPathComponent("sent").path
        let glab = try repo.fakeGlab("""
        if [ "$1" = api ]; then
          case "$4" in
            user) printf '%s' '{"username":"me"}';;
            'projects/platform%2Fteam%2Frobot') printf '%s' '{"default_branch":"main"}';;
            *state=all*)
              [ -e '\(flag)' ] || exit 12
              printf '%s' '[{"web_url":"\(link)","source_branch":"feat/x","target_branch":"main","source_project_id":4,"target_project_id":4,"title":"Retry","description":"Body","state":"opened","author":{"username":"me"},"created_at":"\(stamp)"}]';;
            *) printf '[]';;
          esac
          exit 0
        fi
        touch '\(flag)'
        exit 1
        """)
        let check = try await MergeRequestPublisher.check(directory: repo.clone, glab: glab)
        let progress = ProgressLog()
        let result = try await MergeRequestPublisher.publish(recoveryDraft, check: check, glab: glab, now: now) {
            await progress.record($0)
        }
        #expect(result.url == link)
        #expect(result.state == .opened)
        #expect(await progress.events == [.checking, .pushing, .pushed, .sending, .confirming])
        #expect(!(try await repo.git(["ls-remote", "--heads", "origin", "refs/heads/feat/x"])).isEmpty)
    }

    @Test func checksGitLabAgainBeforeRetryAndDoesNotCreateTwice() async throws {
        let repo = try await Repository()
        defer { repo.remove() }
        try await repo.git(["switch", "-c", "feat/x"])
        let now = Date()
        let stamp = ISO8601DateFormatter().string(from: now)
        let visibility = repo.root.appendingPathComponent("visible")
        let writes = repo.root.appendingPathComponent("writes")
        let glab = try repo.fakeGlab("""
        if [ "$1" = api ]; then
          case "$4" in
            user) printf '%s' '{"username":"me"}';;
            'projects/platform%2Fteam%2Frobot') printf '%s' '{"default_branch":"main"}';;
            *state=all*)
              if [ -e '\(visibility.path)' ]; then
                printf '%s' '[{"web_url":"\(link)","source_branch":"feat/x","target_branch":"main","title":"Retry","description":"Body","state":"opened","author":{"username":"me"},"created_at":"\(stamp)"}]'
              else
                printf '[]'
              fi ;;
            *) printf '[]';;
          esac
          exit 0
        fi
        echo write >> '\(writes.path)'
        exit 1
        """)
        let check = try await MergeRequestPublisher.check(directory: repo.clone, glab: glab)
        let failure = await #expect(throws: MergeRequestPublisher.DeliveryFailure.self) {
            try await MergeRequestPublisher.publish(recoveryDraft, check: check, glab: glab, now: now)
        }
        let pending = try #require(failure?.pending)
        #expect(failure?.pushConfirmed == true)
        try Data().write(to: visibility)
        let result = try await MergeRequestPublisher.publish(recoveryDraft, check: check, glab: glab, now: now, pending: pending)
        #expect(result.url == link)
        #expect(try String(contentsOf: writes, encoding: .utf8) == "write\n")
    }

    @Test func doesNotTreatUnchangedPreexistingMRAsSuccessfulUpdate() async throws {
        let repo = try await Repository()
        defer { repo.remove() }
        try await repo.git(["switch", "-c", "feat/x"])
        let writes = repo.root.appendingPathComponent("writes")
        let glab = try repo.fakeGlab("""
        if [ "$1" = api ]; then
          case "$4" in
            user) printf '%s' '{"username":"me"}';;
            'projects/platform%2Fteam%2Frobot') printf '%s' '{"default_branch":"main"}';;
            *merge_requests* ) printf '%s' '[{"web_url":"\(link)","source_branch":"feat/x","target_branch":"main","title":"Retry","description":"Body","state":"opened"}]';;
            *) printf '[]';;
          esac
          exit 0
        fi
        echo write >> '\(writes.path)'
        exit 1
        """)
        let check = try await MergeRequestPublisher.check(directory: repo.clone, glab: glab)
        #expect(check.existing?.url == link)
        let failure = await #expect(throws: MergeRequestPublisher.DeliveryFailure.self) {
            try await MergeRequestPublisher.publish(recoveryDraft, check: check, glab: glab, now: .now)
        }
        let pending = try #require(failure?.pending)
        #expect(failure?.message.contains("无法确认") == true)
        await #expect(throws: MergeRequestPublisher.DeliveryFailure.self) {
            try await MergeRequestPublisher.publish(recoveryDraft, check: check, glab: glab, now: .now, pending: pending)
        }
        #expect(try String(contentsOf: writes, encoding: .utf8) == "write\n")
    }

    private var recoveryDraft: MergeRequestPublisher.Draft {
        .init(title: "Retry", description: "Body", targetBranch: "main", assignees: [], reviewers: [], pushFirst: true)
    }

    private actor ProgressLog {
        var events: [MergeRequestPublisher.DeliveryProgress] = []
        func record(_ event: MergeRequestPublisher.DeliveryProgress) { events.append(event) }
    }

    // MARK: - Helpers

    private func check(project: ReviewProject, existing: TaskMergeRequest?) -> MergeRequestPublisher.Check {
        MergeRequestPublisher.Check(
            directory: URL(fileURLWithPath: "/tmp"), project: project, branch: "feat/x", head: "abc", defaultTarget: "main",
            username: "me", existing: existing, hasUncommittedChanges: false, push: .pushed, lastCommitAt: Date(),
            members: []
        )
    }

    /// A clone on `main` with one commit, whose GitLab origin points at a local bare repository.
    private struct Repository {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("bell-mr-\(UUID().uuidString)")
        var clone: URL { root.appendingPathComponent("clone") }
        let gitURL: URL

        init() async throws {
            let path = try #require(CommandLineTool.gitCandidates.first(where: FileManager.default.isExecutableFile(atPath:)))
            gitURL = URL(fileURLWithPath: path)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let remote = root.appendingPathComponent("remote.git")
            let origin = "https://gitlab.example.org/platform/team/robot.git"
            try await git(["init", "-q", "--bare", remote.path], in: root)
            try await git(["init", "-q", "-b", "main", clone.path], in: root)
            for setting in [["user.email", "mr@example.test"], ["user.name", "MR Test"], ["commit.gpgsign", "false"],
                            ["url.\(remote.path).insteadOf", origin]] {
                try await git(["config"] + setting)
            }
            try await git(["remote", "add", "origin", origin])
            try write("initial\n", to: "app.txt")
            try await git(["add", "app.txt"])
            try await git(["commit", "-qm", "base"])
            try await git(["push", "-q", "origin", "main"])
        }

        @discardableResult
        func git(_ arguments: [String], in folder: URL? = nil) async throws -> String {
            let directory = folder ?? clone
            let output = try await ProcessRunner.run(gitURL, arguments: arguments, currentDirectory: directory)
            try #require(output.exitCode == 0, "git \(arguments): \(output.standardError)")
            return String(decoding: output.standardOutput, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        func write(_ text: String, to name: String) throws {
            try Data(text.utf8).write(to: clone.appendingPathComponent(name))
        }

        func fakeGlab(_ body: String) throws -> URL {
            let url = root.appendingPathComponent("glab")
            try Data("#!/bin/sh\n\(body)\n".utf8).write(to: url)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
            return url
        }

        /// Someone else's commit on origin's `main`, from a clone of their own.
        func pushToMain(fromOther text: String) async throws {
            let other = root.appendingPathComponent("other-\(UUID().uuidString)")
            try await git(["clone", "-q", "-b", "main", root.appendingPathComponent("remote.git").path, other.path], in: root)
            try Data(text.utf8).write(to: other.appendingPathComponent("theirs.txt"))
            try await git(["add", "theirs.txt"], in: other)
            try await git(["-c", "user.email=o@example.test", "-c", "user.name=O", "commit", "-qm", "theirs"], in: other)
            try await git(["push", "-q", "origin", "main"], in: other)
        }

        func remove() { try? FileManager.default.removeItem(at: root) }
    }
}
