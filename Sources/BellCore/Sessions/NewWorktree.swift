import BellSupport
import Foundation

/// A worktree made from 新建会话 for new work: a new branch from origin's default branch,
/// in a folder beside the main checkout named after the repository and the branch's last
/// part, `robot` and `feat/voice-cut` giving `robot-voice-cut`.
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
            let name = String(start.dropFirst("origin/".count))
            // Best effort: offline, the work starts from the last fetch.
            _ = try? await ProcessRunner.run(
                git, arguments: ["-C", projectRoot, "fetch", "--no-tags", "origin",
                                 "+refs/heads/\(name):refs/remotes/origin/\(name)"],
                environment: ClaudeCLI.environment(for: git).merging(["GIT_TERMINAL_PROMPT": "0"]) { $1 }, timeout: 20
            )
        }
        // The repository's checkout hooks run as in a terminal.
        let output = try? await ProcessRunner.run(
            git, arguments: ["-C", projectRoot, "worktree", "add", "--no-track", "-b", branch, folder, start],
            environment: await LoginShell.environment(), timeout: 120
        )
        guard let output else { throw Failure("新建 worktree 超时或无法运行 git。") }
        guard output.exitCode == 0 else {
            throw Failure("没能新建 worktree。\n" + WorkspaceGit.combined(output))
        }
        return folder
    }

    private static func read(_ git: URL, _ root: String, _ arguments: [String]) async -> String? {
        guard let output = try? await ProcessRunner.run(git, arguments: ["-C", root] + arguments, timeout: 5),
              output.exitCode == 0 else { return nil }
        return ReviewRunner.string(output.standardOutput)
    }
}
