import BellSupport
import Foundation

/// A worktree beside the main checkout, named after the repository and the branch's last
/// part, `robot` and `feat/voice-cut` giving `robot-voice-cut`: a new branch from origin's
/// default branch for new work, or a branch already there that no folder has checked out.
public enum NewWorktree {
    public struct Failure: Error, LocalizedError, Sendable, Equatable {
        public let message: String
        public init(_ message: String) { self.message = message }
        public var errorDescription: String? { message }
    }

    /// Where the worktree for `branch` goes.
    public static func folder(for branch: String, projectRoot: String) -> String {
        let root = URL(fileURLWithPath: projectRoot).standardizedFileURL
        let last = branch.split(separator: "/").last.map(String.init) ?? branch
        let name = String(last.map { $0.isLetter || $0.isNumber || "._-".contains($0) ? $0 : "-" })
        return root.deletingLastPathComponent().appendingPathComponent(root.lastPathComponent + "-" + name).path
    }

    /// What new work starts from: origin's default branch, else the local main or master.
    /// Nil when there is none, as in a repository with no commit.
    public static func startPoint(projectRoot: String) async -> String? {
        guard let git = try? CommandLineTool.gitExecutable() else { return nil }
        let read = { (arguments: [String]) in await Self.read(git, projectRoot, arguments) }
        if await read(["remote", "get-url", "origin"]) != nil, let branch = await WorkspaceGit.defaultBranch(read) {
            return "origin/" + branch
        }
        for name in ["main", "master"] where await read(["rev-parse", "-q", "--verify", "refs/heads/" + name]) != nil {
            return name
        }
        return nil
    }

    /// Fetches `start` first when it is origin's, then adds the worktree on a new branch that
    /// tracks nothing, so a plain `git push` cannot reach the default branch. Returns the
    /// worktree's folder.
    public static func create(branch: String, from start: String, projectRoot: String) async throws -> String {
        let git = try CommandLineTool.gitExecutable()
        let folder = folder(for: branch, projectRoot: projectRoot)
        guard await read(git, projectRoot, ["check-ref-format", "--branch", branch]) != nil else {
            throw Failure("「\(branch)」不能用作分支名。")
        }
        guard await read(git, projectRoot, ["rev-parse", "-q", "--verify", "refs/heads/" + branch]) == nil else {
            throw Failure("分支 \(branch) 已经存在。要接着做，请在列表里选它所在的目录，或者换个分支名。")
        }
        guard !FileManager.default.fileExists(atPath: folder) else {
            throw Failure("目录 \(folder) 已经存在，换个分支名。")
        }
        if start.hasPrefix("origin/") {
            await fetch(git, projectRoot, branch: String(start.dropFirst("origin/".count)))
        }
        try await add(git, projectRoot, ["--no-track", "-b", branch, folder, start])
        return folder
    }

    /// A worktree for a branch that exists, locally or only on origin, and is checked out
    /// nowhere: work on it goes on there and the main checkout keeps its branch. A branch
    /// only on origin is made locally, tracking origin's, so pushes go back to the same MR.
    public static func add(existing branch: String, projectRoot: String) async throws -> String {
        let git = try CommandLineTool.gitExecutable()
        guard let folder = freeFolder(for: branch, projectRoot: projectRoot) else {
            throw Failure("\(folder(for: branch, projectRoot: projectRoot)) 和带编号的同名目录都已经存在。先清理这些目录，再回来继续。")
        }
        if await read(git, projectRoot, ["rev-parse", "-q", "--verify", "refs/heads/" + branch]) != nil {
            try await add(git, projectRoot, [folder, branch])
            return folder
        }
        await fetch(git, projectRoot, branch: branch)
        guard await read(git, projectRoot, ["rev-parse", "-q", "--verify", "refs/remotes/origin/" + branch]) != nil else {
            throw Failure("找不到分支 \(branch)，本地和 origin 上都没有。")
        }
        try await add(git, projectRoot, ["--track", "-b", branch, folder, "origin/" + branch])
        return folder
    }

    /// `folder(for:)`, or the first of `-2` to `-9` after it that is free: the branch's name
    /// is fixed, so a folder taken by another branch with the same last part is gone around.
    public static func freeFolder(for branch: String, projectRoot: String) -> String? {
        let base = folder(for: branch, projectRoot: projectRoot)
        return ([base] + (2...9).map { "\(base)-\($0)" }).first { !FileManager.default.fileExists(atPath: $0) }
    }

    /// Best effort: offline, the work starts from the last fetch.
    static func fetch(_ git: URL, _ projectRoot: String, branch: String) async {
        _ = try? await ProcessRunner.run(
            git, arguments: ["-C", projectRoot, "fetch", "--no-tags", "origin",
                             "+refs/heads/\(branch):refs/remotes/origin/\(branch)"],
            environment: ClaudeCLI.environment(for: git).merging(["GIT_TERMINAL_PROMPT": "0"]) { $1 }, timeout: 20
        )
    }

    private static func add(_ git: URL, _ projectRoot: String, _ arguments: [String]) async throws {
        // A worktree folder deleted by hand stays registered, and git would refuse its branch
        // or folder; pruning drops only registrations whose folder is gone and unlocked.
        _ = await read(git, projectRoot, ["worktree", "prune"])
        // The repository's checkout hooks run as in a terminal.
        let output = try? await ProcessRunner.run(
            git, arguments: ["-C", projectRoot, "worktree", "add"] + arguments,
            environment: await LoginShell.environment(), timeout: 120
        )
        guard let output else { throw Failure("新建 worktree 超时或无法运行 git。") }
        guard output.exitCode == 0 else {
            throw Failure("没能新建 worktree。\n" + WorkspaceGit.combined(output))
        }
    }

    static func read(_ git: URL, _ root: String, _ arguments: [String]) async -> String? {
        guard let output = try? await ProcessRunner.run(git, arguments: ["-C", root] + arguments, timeout: 5),
              output.exitCode == 0 else { return nil }
        return output.printed
    }
}
