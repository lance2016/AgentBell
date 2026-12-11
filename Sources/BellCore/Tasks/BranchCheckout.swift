import BellSupport
import Foundation

/// Where a session works on a branch. LUMO never switches a checkout's branch: the main
/// checkout stays as the user left it, and other sessions in a folder keep their files.
public enum BranchCheckout {
    public enum Place: Sendable, Equatable {
        /// A checkout already on the branch.
        case existing(String)
        /// The branch, checked out nowhere: it gets a worktree of its own.
        case newWorktree(String)
        /// No branch to go on with: none, one gone or merged since, or a long-lived one such
        /// as main, never worked on directly.
        case newBranch
        /// Not a branch but a detached HEAD's commit, as mid-rebase: the work stays where it is.
        case stay
    }

    /// How the local branch stands against origin's, after a fetch.
    public struct State: Sendable, Equatable {
        public var local = true
        public var remote = false
        public var ahead = 0
        public var behind = 0

        public init(local: Bool = true, remote: Bool = false, ahead: Int = 0, behind: Int = 0) {
            (self.local, self.remote, self.ahead, self.behind) = (local, remote, ahead, behind)
        }
    }

    /// `exists`: the branch is still there, locally or as origin's last fetch left it, and
    /// not merged into the default branch. `isCommit`: the value names a commit instead.
    public static func place(branch: String?, checkouts: [ProjectCheckout], isProtected: Bool,
                             exists: Bool, isCommit: Bool = false) -> Place {
        guard let branch, !isProtected else { return .newBranch }
        if let found = checkouts.first(where: { !$0.isDetached && $0.branch == branch }) {
            return .existing(found.path)
        }
        if isCommit { return .stay }
        return exists ? .newWorktree(branch) : .newBranch
    }

    public static func place(branch: String?, projectRoot: String) async -> Place {
        let checkouts = await ProjectCheckout.list(root: projectRoot)
        var defaultBranch: String?
        var exists = false, isCommit = false
        if let git = try? CommandLineTool.gitExecutable() {
            let read = { (arguments: [String]) in await NewWorktree.read(git, projectRoot, arguments) }
            defaultBranch = await WorkspaceGit.defaultBranch(read)
            if let branch {
                let local = "refs/heads/" + branch, remote = "refs/remotes/origin/" + branch
                if await read(["rev-parse", "-q", "--verify", local]) != nil {
                    exists = await !merged(local, into: defaultBranch, read)
                } else if await read(["rev-parse", "-q", "--verify", remote]) != nil {
                    exists = await !merged(remote, into: defaultBranch, read)
                } else if branch.count == 7, branch.allSatisfy(\.isHexDigit) {
                    isCommit = await read(["rev-parse", "-q", "--verify", branch + "^{commit}"]) != nil
                }
            }
        }
        return place(branch: branch, checkouts: checkouts,
                     isProtected: WorkspaceGit.isProtected(branch, defaultBranch: defaultBranch),
                     exists: exists, isCommit: isCommit)
    }

    /// In origin's default branch already: its MR went in, and later work is new work.
    private static func merged(_ ref: String, into defaultBranch: String?,
                               _ read: (_ arguments: [String]) async -> String?) async -> Bool {
        guard let defaultBranch else { return false }
        return await read(["merge-base", "--is-ancestor", ref, "refs/remotes/origin/" + defaultBranch]) != nil
    }

    /// As origin's last fetch left it: read before asking, so nothing waits on the network.
    /// Nil when git cannot run.
    public static func state(of branch: String, projectRoot: String) async -> State? {
        guard let git = try? CommandLineTool.gitExecutable() else { return nil }
        let read = { (arguments: [String]) in await NewWorktree.read(git, projectRoot, arguments) }
        let local = "refs/heads/" + branch, remote = "refs/remotes/origin/" + branch
        var state = State(local: await read(["rev-parse", "-q", "--verify", local]) != nil,
                          remote: await read(["rev-parse", "-q", "--verify", remote]) != nil)
        if state.local, state.remote,
           let counts = await read(["rev-list", "--left-right", "--count", "\(local)...\(remote)"]) {
            let numbers = counts.split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
            if numbers.count == 2 { (state.ahead, state.behind) = (numbers[0], numbers[1]) }
        }
        return state
    }

    /// What to say before the worktree is made: the branch's standing, when it matters.
    public static func notes(_ branch: String, _ state: State) -> [String] {
        if !state.local { return ["本地没有这个分支，会从 origin/\(branch) 建一个，推送回同一个分支。"] }
        if state.ahead > 0, state.behind > 0 {
            return ["本地的 \(branch) 和 origin 已经分叉：本地多 \(state.ahead) 个提交，origin 多 \(state.behind) 个。"
                + "worktree 用本地分支，推送前要先和 origin 同步。"]
        }
        if state.behind > 0 { return ["本地的 \(branch) 比 origin 落后 \(state.behind) 个提交，worktree 用本地分支。"] }
        return []
    }
}
