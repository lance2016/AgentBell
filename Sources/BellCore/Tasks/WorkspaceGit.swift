import BellSupport
import Foundation

/// A task workspace's branch against origin, and what the task page does with it: commit,
/// push and force push. A push always goes to the branch of the same name on origin
/// (`refs/heads/B:refs/heads/B`), never to whatever upstream the branch tracks, and the
/// default branch and the usual long-lived ones are never pushed at all: their changes
/// come in through merge requests. GitLab's own branch protection lets maintainers push,
/// so this is the floor for them too.
public enum WorkspaceGit {
    public struct Status: Sendable, Equatable {
        public enum Sync: Sendable, Equatable {
            case detached
            case noOrigin
            case notOnRemote
            case synced
            case ahead(Int)
            case behind(Int)
            case diverged(ahead: Int, behind: Int)
        }

        /// The working tree's top folder.
        public var root: String
        /// The common git folder, the same for every worktree of a repository: what
        /// per-repository settings are kept under.
        public var repositoryKey: String
        /// Nil on a detached HEAD.
        public var branch: String?
        /// Nil before the first commit.
        public var head: String?
        public var hasOrigin = false
        /// origin's default branch, as the last fetch left it.
        public var defaultBranch: String?
        /// `refs/remotes/origin/<branch>` as the last fetch left it; nil when origin has
        /// no branch of that name.
        public var remoteHead: String?
        public var ahead = 0
        public var behind = 0
        /// Changed and untracked files.
        public var changes = 0
        /// The repository has `.pre-commit-config.yaml` but no pre-commit hook installed,
        /// so commits here are not checked.
        public var preCommitHookMissing = false
        /// A rebase stopped part way; `branch` is nil meanwhile.
        public var rebase: Rebase?

        public var sync: Sync {
            guard branch != nil else { return .detached }
            guard hasOrigin else { return .noOrigin }
            guard remoteHead != nil else { return .notOnRemote }
            switch (ahead, behind) {
            case (0, 0): return .synced
            case (_, 0): return .ahead(ahead)
            case (0, _): return .behind(behind)
            default: return .diverged(ahead: ahead, behind: behind)
            }
        }

        public var isProtected: Bool { WorkspaceGit.isProtected(branch, defaultBranch: defaultBranch) }
    }

    /// A rebase git stopped part way, as it left it in the checkout's git folder.
    public struct Rebase: Sendable, Equatable {
        /// The branch being rebased; nil when it was started on a detached HEAD.
        public var branch: String?
        /// Files git could not merge, from the checkout's top folder.
        public var conflicts: [String]

        public init(branch: String?, conflicts: [String]) {
            self.branch = branch
            self.conflicts = conflicts
        }
    }

    public enum RebaseOutcome: Sendable, Equatable {
        case done
        /// Stopped on a commit whose changes clash with the target's: these files.
        case stopped(conflicts: [String])
    }

    public struct Commit: Sendable, Equatable, Identifiable {
        public let hash: String
        public let subject: String
        public let author: String
        public let email: String
        public var id: String { hash }
    }

    /// What 推送 will do, read (after a fetch) before anything is sent.
    public struct PushPlan: Sendable, Equatable {
        public let directory: String
        public let branch: String
        /// The commit pushed; the push is refused when the branch has moved since.
        public let head: String
        /// origin's commit the force push expects to replace (the lease).
        public let remoteHead: String?
        public let force: Bool
        public let isProtected: Bool
        /// How many of origin's commits the branch lacks: all those a force push drops.
        public let behind: Int
        /// Local commits origin does not have, newest first, at most `listLimit`.
        public let outgoing: [Commit]
        /// origin's commits a force push drops, newest first.
        public let overwritten: [Commit]
        /// Set when origin could not be reached: the plan is from the last fetch.
        public let fetchWarning: String?
        /// Why nothing can be pushed from here; nil when it can.
        public let refusal: String?

        public var arguments: [String] {
            let ref = "refs/heads/" + branch
            var arguments = ["push", "-u"]
            if force, let remoteHead { arguments.append("--force-with-lease=\(ref):\(remoteHead)") }
            return arguments + ["origin", "\(ref):\(ref)"]
        }

        /// origin has commits by someone else that a force push would drop: they are taken
        /// in by rebasing onto origin's copy instead.
        public var needsRebase: Bool { force && !isProtected && refusal != nil }

        /// The command as it would be typed, shown before it runs.
        public var commandLine: String { "git " + arguments.joined(separator: " ") }
    }

    /// A step that failed, with what the command printed.
    public struct Failure: Error, LocalizedError, Sendable, Equatable {
        public let message: String
        public let output: String

        public init(_ message: String, output: String = "") {
            self.message = message
            self.output = output
        }

        public var errorDescription: String? { message }
    }

    public static let listLimit = 20
    /// Never pushed, whatever origin's default branch is.
    static let longLived: Set<String> = ["main", "master", "develop", "dev", "trunk"]

    public static func isProtected(_ branch: String?, defaultBranch: String?) -> Bool {
        guard let branch else { return true }
        return branch == defaultBranch || longLived.contains(branch) || branch.hasPrefix("release")
    }

    // MARK: - Status

    /// Nil when `cwd` is not in a repository or git cannot be found. Reads only local
    /// state: origin is as the last fetch left it.
    public static func status(cwd: String) async -> Status? {
        guard let git = try? CommandLineTool.gitExecutable() else { return nil }
        let directory = URL(fileURLWithPath: cwd)
        func read(_ arguments: [String]) async -> String? {
            guard let output = await run(git, directory, ["--no-optional-locks"] + arguments, timeout: 5),
                  output.exitCode == 0 else { return nil }
            return output.printed
        }
        guard let paths = await read(["rev-parse", "--path-format=absolute", "--show-toplevel",
                                      "--git-common-dir", "--git-path", "hooks/pre-commit",
                                      "--git-path", "rebase-merge", "--git-path", "rebase-apply"])?
                .components(separatedBy: "\n"), paths.count == 5,
              let porcelain = await read(["status", "--porcelain=v2", "--branch", "-z"]) else { return nil }
        var status = Status(root: paths[0], repositoryKey: paths[1])
        var conflicts: [String] = []
        // NUL-separated, so paths come as they are, not quoted; a rename (`2 …`) is followed
        // by its old path as an entry of its own.
        var entries = porcelain.split(separator: "\0").makeIterator()
        while let line = entries.next() {
            if line.hasPrefix("2 ") { _ = entries.next() }
            if line.hasPrefix("u ") {
                // `u XY sub m1 m2 m3 mW h1 h2 h3 path`: the path may hold spaces.
                let fields = line.split(separator: " ", maxSplits: 10, omittingEmptySubsequences: false)
                if fields.count == 11 { conflicts.append(String(fields[10])) }
            }
            if line.hasPrefix("# branch.head ") {
                let name = String(line.dropFirst("# branch.head ".count))
                status.branch = name == "(detached)" ? nil : name
            } else if line.hasPrefix("# branch.oid ") {
                let oid = String(line.dropFirst("# branch.oid ".count))
                status.head = oid == "(initial)" ? nil : oid
            } else if !line.hasPrefix("#") {
                status.changes += 1
            }
        }
        let manager = FileManager.default
        status.preCommitHookMissing = manager.fileExists(atPath: paths[0] + "/.pre-commit-config.yaml")
            && !manager.fileExists(atPath: paths[2])
        // `git am` uses rebase-apply too, with an `applying` file in it.
        if let folder = [paths[3], paths[4]].first(where: {
            manager.fileExists(atPath: $0) && !manager.fileExists(atPath: $0 + "/applying")
        }) {
            let head = (try? String(contentsOfFile: folder + "/head-name", encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            status.rebase = Rebase(branch: head.flatMap { $0.hasPrefix("refs/heads/") ? String($0.dropFirst(11)) : nil },
                                   conflicts: conflicts)
        }
        status.hasOrigin = await read(["remote", "get-url", "origin"]) != nil
        guard status.hasOrigin else { return status }
        status.defaultBranch = await defaultBranch(read)
        if let branch = status.branch {
            status.remoteHead = await read(["rev-parse", "-q", "--verify", "refs/remotes/origin/" + branch])
        }
        if status.head != nil, let branch = status.branch, status.remoteHead != nil,
           let counts = await read(["rev-list", "--left-right", "--count", "HEAD...refs/remotes/origin/" + branch]) {
            let numbers = counts.split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
            if numbers.count == 2 { (status.ahead, status.behind) = (numbers[0], numbers[1]) }
        }
        return status
    }

    /// `origin/HEAD` when the clone set it, else main or master when origin has one.
    static func defaultBranch(_ read: (_ arguments: [String]) async -> String?) async -> String? {
        if let head = await read(["symbolic-ref", "-q", "--short", "refs/remotes/origin/HEAD"]),
           head.hasPrefix("origin/") {
            return String(head.dropFirst("origin/".count))
        }
        for name in ["main", "master"] where await read(["rev-parse", "-q", "--verify", "refs/remotes/origin/" + name]) != nil {
            return name
        }
        return nil
    }

    // MARK: - Commit

    /// The last commit's message, to start an amend from.
    public static func lastMessage(cwd: String) async -> String {
        guard let git = try? CommandLineTool.gitExecutable(),
              let output = await run(git, URL(fileURLWithPath: cwd), ["log", "-1", "--format=%B"], timeout: 5),
              output.exitCode == 0 else { return "" }
        return output.printed
    }

    /// Stages everything (`git add -A`) and commits it, running the repository's commit
    /// hooks with the login shell's PATH. Returns what the hooks printed. With `shown`, the
    /// changes the user was shown: when the workspace's changes are no longer those,
    /// nothing is staged or committed, so what is committed is what was listed.
    @discardableResult
    public static func commit(cwd: String, message: String, amend: Bool,
                              shown: [GitSnapshot.FileChange]? = nil) async throws -> String {
        let git = try CommandLineTool.gitExecutable()
        let directory = URL(fileURLWithPath: cwd)
        if let shown {
            guard let now = await GitSnapshot.load(cwd: cwd)?.changes else {
                throw Failure("读取工作区改动失败，没有提交。")
            }
            guard sameChanges(now, shown) else {
                throw Failure("改动在这期间有了变化，没有提交。清单已经更新，看一眼再提交。")
            }
        }
        let environment = await LoginShell.environment()
        let staged = await run(git, directory, ["add", "-A"], environment: environment, timeout: 30)
        guard let staged, staged.exitCode == 0 else {
            throw Failure("暂存改动失败。", output: staged.map(combined) ?? "")
        }
        // Cancelled while staging: the commit is not started.
        try Task.checkCancellation()
        let arguments = ["commit"] + (amend ? ["--amend"] : []) + ["-m", message]
        // Commit hooks such as pre-commit may set up their tools the first time: minutes.
        guard let output = await run(git, directory, arguments, environment: environment, timeout: 600) else {
            throw Failure("提交超时或无法运行 git。")
        }
        let printed = combined(output)
        guard output.exitCode == 0 else {
            throw Failure("提交没成功，提交钩子或 git 报了错。", output: printed)
        }
        return printed
    }

    /// The same files with the same kind of change, in any order.
    static func sameChanges(_ left: [GitSnapshot.FileChange], _ right: [GitSnapshot.FileChange]) -> Bool {
        func listed(_ changes: [GitSnapshot.FileChange]) -> [String] {
            changes.map { "\($0.kind) \($0.path)" }.sorted()
        }
        return listed(left) == listed(right)
    }

    /// Folds what a check fixed in place into the last commit, message kept: tracked files
    /// only (`git add -u`), so nothing new comes along. Commit hooks run as in a terminal.
    public static func amendTrackedChanges(cwd: String) async throws {
        let git = try CommandLineTool.gitExecutable()
        let directory = URL(fileURLWithPath: cwd)
        let environment = await LoginShell.environment()
        let staged = await run(git, directory, ["add", "-u"], environment: environment, timeout: 30)
        guard let staged, staged.exitCode == 0 else {
            throw Failure("暂存改动失败。", output: staged.map(combined) ?? "")
        }
        try Task.checkCancellation()
        guard let output = await run(git, directory, ["commit", "--amend", "--no-edit"],
                                     environment: environment, timeout: 600) else {
            throw Failure("提交超时或无法运行 git。")
        }
        guard output.exitCode == 0 else {
            throw Failure("并入上一次提交没成功，提交钩子或 git 报了错。", output: combined(output))
        }
    }

    // MARK: - Switch

    /// Checks out the branch a session worked on. Refused while tracked files have
    /// uncommitted changes: they would come along to the other branch.
    public static func switchBranch(_ branch: String, cwd: String) async throws {
        guard let changes = await uncommittedChanges(root: cwd) else {
            throw Failure("读取工作区改动失败，没有切换分支。")
        }
        guard changes.isEmpty else {
            throw Failure("工作区有未提交的改动，没有切换分支。先提交或暂存这些改动：", output: changes)
        }
        let git = try CommandLineTool.gitExecutable()
        guard let output = await run(git, URL(fileURLWithPath: cwd), ["switch", branch], timeout: 30) else {
            throw Failure("切换超时或无法运行 git。")
        }
        guard output.exitCode == 0 else {
            throw Failure("没能切换到 \(branch)。", output: combined(output))
        }
    }

    // MARK: - Push

    /// Fetches the branch from origin, then says what a push would send and, when the
    /// branches have split, what a force push would drop. Sends nothing.
    public static func preparePush(cwd: String) async throws -> PushPlan {
        let git = try CommandLineTool.gitExecutable()
        let directory = URL(fileURLWithPath: cwd)
        guard let before = await status(cwd: cwd) else { throw Failure("这个目录已经不是 Git 仓库了。") }
        guard let branch = before.branch else { throw Failure("工作区不在任何分支上（detached HEAD），先切到要推送的分支。") }
        guard before.hasOrigin else { throw Failure("仓库没有 origin，不知道推到哪里。") }
        guard before.head != nil else { throw Failure("分支上还没有提交。") }

        let ref = "refs/heads/" + branch
        let tracking = "refs/remotes/origin/" + branch
        var fetchWarning: String?
        let fetched = await run(git, directory, ["fetch", "--no-tags", "origin", "+\(ref):\(tracking)"],
                                environment: interactionFree(git), timeout: 30)
        if let fetched, fetched.exitCode != 0, fetched.standardError.contains("couldn't find remote ref") {
            // Deleted on origin: forget the stale copy so it is pushed as new.
            _ = await run(git, directory, ["update-ref", "-d", tracking], timeout: 5)
        } else if fetched?.exitCode != 0 {
            fetchWarning = "连不上 origin，下面是上次拉取时的状态。推送时 origin 若已变化，强制推送会失败而不会覆盖。"
        }
        guard let status = await status(cwd: cwd), status.branch == branch, let head = status.head else {
            throw Failure("读取分支状态失败，请重试。")
        }

        let outgoing: [Commit]
        var overwritten: [Commit] = []
        var refusal: String?
        if status.remoteHead != nil {
            outgoing = await commits(git, directory, ["\(tracking)..HEAD"])
            if status.behind > 0 { overwritten = await commits(git, directory, ["HEAD..\(tracking)"], limit: nil) }
            refusal = pushRefusal(status, overwritten: overwritten, email: await userEmail(git, directory))
            overwritten = Array(overwritten.prefix(listLimit))
        } else {
            outgoing = await commits(git, directory, ["HEAD", "--not", "--remotes=origin"])
            refusal = status.isProtected ? protectedRefusal(branch) : nil
        }
        return PushPlan(
            directory: cwd, branch: branch, head: head, remoteHead: status.remoteHead,
            force: status.ahead > 0 && status.behind > 0, isProtected: status.isProtected, behind: status.behind,
            outgoing: outgoing, overwritten: overwritten, fetchWarning: fetchWarning, refusal: refusal
        )
    }

    static func protectedRefusal(_ branch: String) -> String {
        "\(branch) 是默认分支或长期分支，LUMO 不会推送它。请在新分支上提交（git switch -c feat/…），再提 MR 合进来。"
    }

    /// Why the branch cannot be pushed from here: a long-lived branch, nothing to send,
    /// origin ahead, or a force push that would drop someone else's commits.
    static func pushRefusal(_ status: Status, overwritten: [Commit], email: String?) -> String? {
        let branch = status.branch ?? ""
        if status.isProtected { return protectedRefusal(branch) }
        switch status.sync {
        case .synced:
            return "本地和 origin/\(branch) 一致，没有要推送的提交。"
        case .behind(let count):
            return "origin/\(branch) 比本地多 \(count) 个提交，本地没有新提交要推送。"
        case .diverged:
            let others = overwritten.filter { email == nil || $0.email.caseInsensitiveCompare(email ?? "") != .orderedSame }
            if !others.isEmpty {
                let authors = Array(Set(others.map(\.author))).sorted().joined(separator: "、")
                return "origin/\(branch) 上有 \(others.count) 个别人的提交（\(authors)），强制推送会把它们丢掉。先变基到 origin/\(branch)，把它们接进来再推送。"
            }
            return nil
        default:
            return nil
        }
    }

    /// Pushes what the plan showed. Refused when the branch moved since the plan was made.
    @discardableResult
    public static func push(_ plan: PushPlan) async throws -> String {
        guard plan.refusal == nil else { throw Failure(plan.refusal ?? "") }
        guard let now = await status(cwd: plan.directory), now.branch == plan.branch, now.head == plan.head else {
            throw Failure("分支在这期间有了变化（新提交或切换了分支），没有推送。请重新打开推送。")
        }
        // Checked again here, so no plan can push a long-lived branch.
        if now.isProtected { throw Failure(protectedRefusal(plan.branch)) }
        let git = try CommandLineTool.gitExecutable()
        let environment = await LoginShell.environment().merging(["GIT_TERMINAL_PROMPT": "0"]) { $1 }
        guard let output = await run(git, URL(fileURLWithPath: plan.directory), plan.arguments,
                                     environment: environment, timeout: 120) else {
            throw Failure("推送超时或无法运行 git。")
        }
        let printed = combined(output)
        guard output.exitCode == 0 else {
            if printed.contains("stale info") || printed.contains("(fetch first)") {
                throw Failure("origin/\(plan.branch) 在这期间有了新提交，没有覆盖。请重新打开推送看看。", output: printed)
            }
            throw Failure("推送失败。", output: printed)
        }
        return printed
    }

    // MARK: - Fast forward and rebase

    /// Fetches the branch from origin and moves it up to origin's copy, when only origin
    /// has new commits. Uncommitted changes stay; git refuses when one is in a file the
    /// new commits change.
    public static func fastForward(cwd: String) async throws {
        let git = try CommandLineTool.gitExecutable()
        guard let status = await status(cwd: cwd), let branch = status.branch else {
            throw Failure("工作区不在任何分支上，没有拉取。")
        }
        let tracking = try await fetch(git, cwd: cwd, branch: branch)
        let output = await run(git, URL(fileURLWithPath: cwd), ["merge", "--ff-only", tracking],
                               environment: await rewriting(), timeout: 120)
        guard let output, output.exitCode == 0 else {
            throw Failure("没能拉取 origin/\(branch)。", output: output.map(combined) ?? "")
        }
    }

    /// Fetches `target` from origin, then replays the branch's own commits on top of it.
    /// Refused with uncommitted changes to tracked files: a stash put back with clashes
    /// would leave markers in the tree and the changes in the shared stash list. A clash
    /// stops the rebase on the commit, as in a terminal: continued or aborted later.
    public static func rebase(cwd: String, onto target: String) async throws -> RebaseOutcome {
        let git = try CommandLineTool.gitExecutable()
        guard let status = await status(cwd: cwd) else { throw Failure("这个目录已经不是 Git 仓库了。") }
        guard status.rebase == nil else { throw Failure("上一次变基还没结束，先继续或放弃它。") }
        guard status.branch != nil else { throw Failure("工作区不在任何分支上，没有变基。") }
        guard let changed = await uncommittedChanges(root: status.root) else { throw Failure("读取工作区改动失败，没有变基。") }
        guard changed.isEmpty else {
            throw Failure("工作区有未提交的改动，先提交再变基：", output: changed)
        }
        let tracking = try await fetch(git, cwd: cwd, branch: target)
        let output = await run(git, URL(fileURLWithPath: cwd), ["rebase", tracking],
                               environment: await rewriting(), timeout: 300)
        return try await outcome(output, cwd: cwd, failure: "变基没成功。")
    }

    /// Takes up a stopped rebase once its clashes are resolved: every change to tracked
    /// files is staged, as fixes beside the clashes belong to the commit too, and the rebase
    /// goes on, keeping each commit's message. A commit left with nothing of its own, as when
    /// the resolution took the target's side, is dropped; nothing unstaged is left to lose.
    public static func continueRebase(cwd: String) async throws -> RebaseOutcome {
        let git = try CommandLineTool.gitExecutable()
        guard let status = await status(cwd: cwd), let rebase = status.rebase else { return .done }
        let marked = rebase.conflicts.filter { hasConflictMarkers(status.root + "/" + $0) }
        guard marked.isEmpty else {
            throw Failure("这些文件里还有冲突标记，处理完再继续：", output: marked.joined(separator: "\n"))
        }
        let directory = URL(fileURLWithPath: status.root)
        let environment = await rewriting()
        for arguments in [rebase.conflicts.isEmpty ? nil : ["add", "--"] + rebase.conflicts, ["add", "-u"]] {
            guard let arguments else { continue }
            let staged = await run(git, directory, arguments, timeout: 30)
            guard let staged, staged.exitCode == 0 else {
                throw Failure("暂存解决好的文件失败。", output: staged.map(combined) ?? "")
            }
        }
        let nothingStaged = await run(git, directory, ["diff", "--cached", "--quiet"], timeout: 10)?.exitCode == 0
        let arguments = nothingStaged ? ["rebase", "--skip"] : ["rebase", "--continue"]
        let output = await run(git, directory, arguments, environment: environment, timeout: 300)
        return try await outcome(output, cwd: cwd, failure: "继续变基没成功。")
    }

    /// What a Claude session is asked to do with the rebase stopped in `directory`. The
    /// session may have been started elsewhere, so the folder is named.
    public static func conflictPrompt(directory: String) -> String {
        "\(directory) 里的变基停在了冲突上。请到这个目录用 git status 看冲突文件，读两边的提交弄清各自想改什么，"
            + "合成同时保留两边意图的版本；拿不准怎么合时先停下来问我。每个文件解决后 git add，"
            + "再运行 GIT_EDITOR=true git rebase --continue，直到变基结束。不要推送，也不要 git rebase --abort。"
            + "最后简短说说每个文件是怎么合的。"
    }

    /// Puts the branch back where it was before the rebase.
    public static func abortRebase(cwd: String) async throws {
        let git = try CommandLineTool.gitExecutable()
        let output = await run(git, URL(fileURLWithPath: cwd), ["rebase", "--abort"],
                               environment: await rewriting(), timeout: 60)
        guard let output, output.exitCode == 0 else {
            throw Failure("没能放弃变基。", output: output.map(combined) ?? "")
        }
    }

    /// Done, or stopped on clashes git left in the checkout; anything else is a failure.
    private static func outcome(_ output: ProcessOutput?, cwd: String, failure: String) async throws -> RebaseOutcome {
        if output?.exitCode == 0, await status(cwd: cwd)?.rebase == nil { return .done }
        if let rebase = await status(cwd: cwd)?.rebase, !rebase.conflicts.isEmpty {
            return .stopped(conflicts: rebase.conflicts)
        }
        throw Failure(failure, output: output.map(combined) ?? "")
    }

    /// `refs/remotes/origin/<branch>` once fetched.
    private static func fetch(_ git: URL, cwd: String, branch: String) async throws -> String {
        let tracking = "refs/remotes/origin/" + branch
        let fetched = await run(git, URL(fileURLWithPath: cwd),
                                ["fetch", "--no-tags", "origin", "+refs/heads/\(branch):\(tracking)"], timeout: 60)
        guard let fetched, fetched.exitCode == 0 else {
            throw Failure("没能从 origin 拉取 \(branch)，检查网络和 Git 权限后重试。", output: fetched.map(combined) ?? "")
        }
        return tracking
    }

    /// The login shell's environment, with no editor or password prompt to wait on: a
    /// rebase keeps each commit's message.
    private static func rewriting() async -> [String: String] {
        await LoginShell.environment().merging(["GIT_EDITOR": "true", "GIT_TERMINAL_PROMPT": "0"]) { $1 }
    }

    /// Read as bytes, so a file in another encoding is checked too.
    static func hasConflictMarkers(_ path: String) -> Bool {
        guard let data = FileManager.default.contents(atPath: path) else { return false }
        return data.split(separator: 0x0A, omittingEmptySubsequences: false).contains {
            $0.starts(with: Data("<<<<<<< ".utf8)) || $0.starts(with: Data(">>>>>>> ".utf8))
        }
    }

    // MARK: - Checks

    /// Runs the repository's own check in its top folder with the login shell, with
    /// `BASE_SHA` set to where the branch left origin's default branch, as GitLab CI
    /// scripts usually name it. The check reads the working tree but what is pushed is the
    /// commits, so it runs only on a tree with no uncommitted change to tracked files, and
    /// fails when it leaves such changes behind, as formatters that fix in place do:
    /// `leftChanges` then, the changes being the check's own.
    public static func runCheck(_ command: String, status: Status) async throws
        -> (passed: Bool, output: String, leftChanges: Bool) {
        guard let before = await uncommittedChanges(root: status.root) else {
            return (false, "读取工作区改动失败，没有运行检查。", false)
        }
        if !before.isEmpty {
            return (false, "工作区有未提交的改动，没有运行检查。检查读的是工作区里的文件，推上去的是已提交的版本，"
                + "两者不一致时结果不可信。先提交或撤销这些改动：\n" + before, false)
        }
        var extra: [String: String] = [:]
        if let base = await baseCommit(status) { extra["BASE_SHA"] = base }
        let output = try await LoginShell.run(command, in: URL(fileURLWithPath: status.root),
                                              environment: extra, timeout: 600)
        let printed = combined(output)
        let after = await uncommittedChanges(root: status.root) ?? ""
        guard after.isEmpty else {
            return (false, printed + "\n\n检查自动修改了下面的文件，这些修改还没提交。推上去的仍是修改前的版本，CI 会失败。"
                + "先提交这些修改再推送：\n" + after, true)
        }
        return (output.exitCode == 0, printed, false)
    }

    /// Staged and unstaged changes to tracked files, one `git status --porcelain` line each;
    /// nil when git cannot be read.
    static func uncommittedChanges(root: String) async -> String? {
        guard let git = try? CommandLineTool.gitExecutable(),
              let output = await run(git, URL(fileURLWithPath: root),
                                     ["--no-optional-locks", "status", "--porcelain", "--untracked-files=no"], timeout: 5),
              output.exitCode == 0 else { return nil }
        return output.printed
    }

    static func baseCommit(_ status: Status) async -> String? {
        guard let target = status.defaultBranch, let git = try? CommandLineTool.gitExecutable(),
              let output = await run(git, URL(fileURLWithPath: status.root),
                                     ["merge-base", "HEAD", "refs/remotes/origin/" + target], timeout: 5),
              output.exitCode == 0 else { return nil }
        return output.printed
    }

    /// `pre-commit install` in the repository, so every commit there runs its checks.
    public static func installPreCommitHook(root: String) async throws {
        let output = try await LoginShell.run("pre-commit install", in: URL(fileURLWithPath: root), timeout: 120)
        guard output.exitCode == 0 else {
            if output.exitCode == 127 || output.standardError.contains("command not found") {
                throw Failure("本机没有 pre-commit。先在终端运行 brew install pre-commit（或 pipx install pre-commit），再点安装。")
            }
            throw Failure("安装 pre-commit 钩子失败。", output: combined(output))
        }
    }

    /// The command suggested for a repository from the files at its top: its pre-commit
    /// config the way GitLab CI usually runs it, else a lint target or script.
    public static func suggestedCheck(root: String) -> String? {
        let manager = FileManager.default
        if manager.fileExists(atPath: root + "/.pre-commit-config.yaml") {
            return #"pre-commit run --from-ref "$BASE_SHA" --to-ref HEAD --show-diff-on-failure"#
        }
        if let makefile = try? String(contentsOfFile: root + "/Makefile", encoding: .utf8),
           makefile.split(separator: "\n").contains(where: { $0.hasPrefix("lint:") }) {
            return "make lint"
        }
        if let package = try? Data(contentsOf: URL(fileURLWithPath: root + "/package.json")),
           let json = try? JSONSerialization.jsonObject(with: package) as? [String: Any],
           (json["scripts"] as? [String: Any])?["lint"] != nil {
            return "npm run lint"
        }
        return nil
    }

    // MARK: - Helpers

    /// At most `limit` commits, newest first; all of them with nil.
    private static func commits(_ git: URL, _ directory: URL, _ range: [String], limit: Int? = listLimit) async -> [Commit] {
        let arguments = ["log"] + (limit.map { ["-n", String($0)] } ?? []) + ["--format=%h%x1f%s%x1f%an%x1f%ae"] + range
        guard let output = await run(git, directory, arguments, timeout: 10), output.exitCode == 0 else { return [] }
        return output.printed.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: "\u{1F}", omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 4 else { return nil }
            return Commit(hash: fields[0], subject: fields[1], author: fields[2], email: fields[3])
        }
    }

    private static func userEmail(_ git: URL, _ directory: URL) async -> String? {
        guard let output = await run(git, directory, ["config", "user.email"], timeout: 5), output.exitCode == 0 else { return nil }
        let email = output.printed
        return email.isEmpty ? nil : email
    }

    private static func interactionFree(_ git: URL) -> [String: String] {
        ClaudeCLI.environment(for: git).merging(["GIT_TERMINAL_PROMPT": "0"]) { $1 }
    }

    private static func run(_ git: URL, _ directory: URL, _ arguments: [String],
                            environment: [String: String]? = nil, timeout: TimeInterval) async -> ProcessOutput? {
        try? await ProcessRunner.run(git, arguments: ["-C", directory.path] + arguments,
                                     environment: environment ?? interactionFree(git), timeout: timeout)
    }

    static func combined(_ output: ProcessOutput) -> String {
        let text = [output.printed,
                    output.standardError.trimmingCharacters(in: .whitespacesAndNewlines)]
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        return readable(text)
    }

    /// Terminal output as plain text: color codes dropped, runs of blank lines kept to one.
    static func readable(_ text: String) -> String {
        text.replacing(#/\u{1B}\[[0-9;]*[A-Za-z]/#, with: "")
            .replacing(#/\n[ \t]*(\n[ \t]*)+\n/#, with: "\n\n")
    }

    /// Why a check failed, naming the command it could not find, if that was the reason.
    public static func checkFailureMessage(_ output: String) -> String {
        guard let missing = CommandLineTool.missingCommand(in: output) else { return "推送前检查没通过，没有推送。" }
        return "推送前检查没通过：找不到命令 \(missing)。没有推送。"
    }
}
