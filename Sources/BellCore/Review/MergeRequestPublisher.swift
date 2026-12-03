import Foundation

/// Submits a task's summary as a GitLab merge request with `glab`. `check` only reads:
/// the branch, whether it is committed and pushed, the signed-in user and any open MR
/// from the branch. `baseState` fetches the target to tell whether a rebase is needed.
/// `publish` checks both again, and pushes only when the draft asks it to.
public enum MergeRequestPublisher {
    public enum PushState: Sendable, Equatable {
        case pushed
        /// Commits on the local branch that origin does not have yet.
        case ahead(Int)
        /// No branch of that name on origin.
        case notOnRemote
    }

    /// The branch against origin's copy of the target it is merged into.
    public enum BaseState: Sendable, Equatable {
        /// Holds every commit of the target: nothing to rebase.
        case upToDate
        /// The target has this many commits the branch lacks: rebase onto it first.
        case behind(Int)
    }

    /// Someone on the GitLab project, to pick as assignee or reviewer.
    public struct Member: Sendable, Equatable, Hashable, Identifiable {
        public let username: String
        /// The display name, such as 祖天培.
        public let name: String
        public var id: String { username }

        public init(username: String, name: String) {
            self.username = username
            self.name = name
        }

        /// By username or display name, ignoring case and width.
        public func matches(_ query: String) -> Bool {
            let term = query.trimmingCharacters(in: .whitespaces)
            return term.isEmpty || username.localizedStandardContains(term) || name.localizedStandardContains(term)
        }
    }

    /// Where the branch stands, read before anything is sent.
    public struct Check: Sendable, Equatable {
        public let directory: URL
        public let project: ReviewProject
        public let branch: String
        /// The commit checked; publishing refuses another.
        public let head: String
        /// The project's default branch, the usual target.
        public let defaultTarget: String
        /// The signed-in GitLab user, the default assignee.
        public let username: String
        /// The open MR already made from this branch; submitting updates it.
        public let existing: TaskMergeRequest?
        /// Tracked files changed but not committed; untracked files do not count.
        public let hasUncommittedChanges: Bool
        public let push: PushState
        public let lastCommitAt: Date
        /// Active project members, inherited ones too, by display name. Empty when GitLab
        /// would not list them: usernames can still be typed.
        public let members: [Member]
    }

    public struct Draft: Sendable, Equatable {
        public var title: String
        public var description: String
        public var targetBranch: String
        public var assignees: [String]
        public var reviewers: [String]
        /// Push the branch to origin first when it is not up to date there.
        public var pushFirst: Bool

        public init(title: String, description: String, targetBranch: String,
                    assignees: [String], reviewers: [String], pushFirst: Bool) {
            self.title = title
            self.description = description
            self.targetBranch = targetBranch
            self.assignees = assignees
            self.reviewers = reviewers
            self.pushFirst = pushFirst
        }
    }

    /// GitLab usernames from what people type: commas, spaces or 、 between, `@` optional.
    public static func usernames(_ text: String) -> [String] {
        text.split(whereSeparator: { $0 == "," || $0 == "，" || $0 == "、" || $0.isWhitespace })
            .map { $0.hasPrefix("@") ? String($0.dropFirst()) : String($0) }
            .filter { !$0.isEmpty }
    }

    // MARK: - Check

    public static func check(directory: URL) async throws -> Check {
        try await check(directory: directory, glab: ReviewRunner.locateGlab())
    }

    static func check(directory: URL, glab: URL?) async throws -> Check {
        let git = try ReviewRunner.gitExecutable()
        func run(_ arguments: [String], _ failure: String, timeout: TimeInterval = 10) async throws -> String {
            ReviewRunner.string(try await ReviewRunner.runGit(git, directory, arguments, failure: failure, timeout: timeout))
        }
        _ = try await run(["rev-parse", "--show-toplevel"], "这个工作区已经不是 Git 仓库了。")
        let branch = try await run(["rev-parse", "--abbrev-ref", "HEAD"], "无法读取当前分支。")
        guard !branch.isEmpty, branch != "HEAD" else {
            throw ReviewFailure("工作区不在任何分支上（detached HEAD），请先切到要提交的分支。")
        }
        guard let project = try await ReviewRunner.originProject(git, directory) else {
            throw ReviewFailure("origin 不是可识别的 GitLab 地址。")
        }
        guard let glab else {
            throw ReviewFailure("提交 MR 需要 GitLab CLI（glab）。安装后请登录 \(project.host)。")
        }
        let uncommitted = try await run(["status", "--porcelain", "--untracked-files=no"], "无法读取工作区状态。")
        let head = try await run(["rev-parse", "HEAD"], "无法读取当前提交。")
        let committed = try await run(["log", "-1", "--format=%ct"], "无法读取最近一次提交。")
        let remote = try await run(["ls-remote", "--heads", "origin", "refs/heads/" + branch],
                                   "无法连接 origin。请检查公司网络和 Git 权限。", timeout: 20)
        let push = try await pushState(git, directory, branch: branch, head: head,
                                       remote: remote.split(whereSeparator: \.isWhitespace).first.map(String.init))

        let user = try await api(User.self, glab, project, "user", in: directory)
        let info = try await api(Project.self, glab, project, "projects/\(project.apiPath)", in: directory)
        let open = try await api(
            [MergeRequest].self, glab, project,
            "projects/\(project.apiPath)/merge_requests?state=opened&source_branch=\(encoded(branch))", in: directory
        )
        let members = await self.members(glab, project, in: directory)
        let existing = open.first.map {
            TaskMergeRequest(url: $0.web_url, sourceBranch: $0.source_branch, targetBranch: $0.target_branch, at: Date())
        }
        return Check(
            directory: directory, project: project, branch: branch, head: head, defaultTarget: info.default_branch ?? "main",
            username: user.username, existing: existing, hasUncommittedChanges: !uncommitted.isEmpty, push: push,
            lastCommitAt: Date(timeIntervalSince1970: TimeInterval(committed) ?? 0), members: members
        )
    }

    /// A few pages at most: a project with more members than that is searched by typing
    /// the username.
    private static func members(_ glab: URL, _ project: ReviewProject, in directory: URL) async -> [Member] {
        var found: [Member] = []
        for page in 1...5 {
            guard let batch = try? await api(
                [ProjectMember].self, glab, project,
                "projects/\(project.apiPath)/members/all?per_page=100&page=\(page)", in: directory
            ) else { break }
            found += batch.filter { $0.state == "active" && $0.username != "root" }
                .map { Member(username: $0.username, name: $0.name) }
            if batch.count < 100 { break }
        }
        var seen: Set<String> = []
        return found.filter { seen.insert($0.username).inserted }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static func pushState(_ git: URL, _ directory: URL, branch: String, head: String,
                                  remote: String?) async throws -> PushState {
        guard let remote else { return .notOnRemote }
        if remote == head { return .pushed }
        // Fails as well when origin's commit is not here at all: both mean pull first.
        guard (try? await ReviewRunner.runGit(git, directory, ["merge-base", "--is-ancestor", remote, head], failure: "")) != nil,
              let count = Int(ReviewRunner.string(try await ReviewRunner.runGit(
                  git, directory, ["rev-list", "--count", "\(remote)..\(head)"], failure: "无法比较本地和 origin 的提交。"
              ))) else {
            throw ReviewFailure("origin 上的 \(branch) 有本地没有的提交：可能是你修改过已经推送的提交，也可能是别人推的。请先在任务的工作区里点推送按钮查看（会先拉取 origin 的最新状态），自己的旧版本可以覆盖，别人的提交要先在终端合并，再提交 MR。")
        }
        return .ahead(count)
    }

    // MARK: - Base

    /// Fetches the target from origin, then counts its commits the branch lacks. The fetch
    /// only moves `origin/<target>`; nothing local changes.
    public static func baseState(directory: URL, target: String) async throws -> BaseState {
        let git = try ReviewRunner.gitExecutable()
        let tracking = "refs/remotes/origin/" + target
        _ = try await ReviewRunner.runGit(
            git, directory, ["fetch", "--no-tags", "origin", "+refs/heads/\(target):\(tracking)"],
            failure: "无法从 origin 拉取 \(target)。请检查目标分支名、公司网络和 Git 权限。", timeout: 60
        )
        let counted = ReviewRunner.string(try await ReviewRunner.runGit(
            git, directory, ["rev-list", "--count", "HEAD..\(tracking)"], failure: "无法比较当前分支和 \(target)。"
        ))
        guard let behind = Int(counted) else { throw ReviewFailure("无法比较当前分支和 \(target)。") }
        return behind == 0 ? .upToDate : .behind(behind)
    }

    /// What to run in the workspace to rebase onto the target.
    public static func rebaseCommand(target: String) -> String {
        "git fetch origin \(target) && git rebase origin/\(target)"
    }

    // MARK: - Publish

    public static func publish(_ draft: Draft, check: Check) async throws -> TaskMergeRequest {
        try await publish(draft, check: check, glab: ReviewRunner.locateGlab(), now: Date())
    }

    static func publish(_ draft: Draft, check: Check, glab: URL?, now: Date) async throws -> TaskMergeRequest {
        guard let glab else {
            throw ReviewFailure("提交 MR 需要 GitLab CLI（glab）。安装后请登录 \(check.project.host)。")
        }
        let head = ReviewRunner.string(try await ReviewRunner.runGit(
            try ReviewRunner.gitExecutable(), check.directory, ["rev-parse", "HEAD"], failure: "无法读取当前提交。"
        ))
        guard head == check.head else {
            throw ReviewFailure("检查之后分支上有了新的提交或切换了分支，请重新检查后再提交。")
        }
        if case .behind(let count) = try await baseState(directory: check.directory, target: draft.targetBranch) {
            throw ReviewFailure("\(check.branch) 落后 origin/\(draft.targetBranch) \(count) 个提交，需要先 rebase：\n"
                                + rebaseCommand(target: draft.targetBranch))
        }
        if check.push != .pushed {
            guard draft.pushFirst else { throw ReviewFailure("分支还没推送到 origin，勾选「先推送」后再提交。") }
            let ref = "refs/heads/" + check.branch
            _ = try await ReviewRunner.runGit(
                try ReviewRunner.gitExecutable(), check.directory, ["push", "-u", "origin", "\(ref):\(ref)"],
                failure: "推送失败。请检查 origin 的 Git 权限和公司网络。", timeout: 90
            )
        }
        var environment = ClaudeCLI.environment(for: glab)
        environment["NO_COLOR"] = "1"
        let output = try? await ProcessRunner.run(
            glab, arguments: arguments(for: draft, check: check), environment: environment,
            timeout: 60, currentDirectory: check.directory
        )
        guard let output, output.exitCode == 0 else {
            let detail = output?.standardError.split(whereSeparator: \.isNewline).last.map(String.init) ?? ""
            log.error("glab mr failed with \(output.map { "\($0.exitCode)" } ?? "no exit"): \(detail)")
            let verb = check.existing == nil ? "创建" : "更新"
            throw ReviewFailure("\(verb) MR 失败" + (detail.isEmpty ? "。请检查公司网络和 glab 登录状态。" : "：\(detail)"))
        }
        let printed = ReviewRunner.string(output.standardOutput) + "\n" + output.standardError
        guard let url = mergeRequestURL(in: printed) ?? check.existing?.url else {
            throw ReviewFailure("MR 已提交，但 glab 没有给出链接。请到 GitLab 上查看。")
        }
        return TaskMergeRequest(url: url, sourceBranch: check.branch, targetBranch: draft.targetBranch, at: now)
    }

    /// Every value is passed as `--flag=value`, so a title starting with `-` stays a title.
    static func arguments(for draft: Draft, check: Check) -> [String] {
        var arguments: [String]
        if let number = check.existing?.number {
            arguments = ["mr", "update", String(number)]
        } else {
            arguments = ["mr", "create", "--source-branch=\(check.branch)"]
        }
        arguments += [
            "--repo=https://\(check.project.host)/\(check.project.path)",
            "--target-branch=\(draft.targetBranch)",
            "--title=\(draft.title)",
            "--description=\(draft.description)",
            "--yes"
        ]
        // Left out when empty: on an update that keeps the people already on it.
        if !draft.assignees.isEmpty { arguments.append("--assignee=\(draft.assignees.joined(separator: ","))") }
        if !draft.reviewers.isEmpty { arguments.append("--reviewer=\(draft.reviewers.joined(separator: ","))") }
        return arguments
    }

    static func mergeRequestURL(in text: String) -> String? {
        text.firstMatch(of: #/https?:\/\/[^\s]+\/-\/merge_requests\/\d+/#).map { String($0.output) }
    }

    // MARK: - State

    /// Asks GitLab where the MR stands: the MR with its state, merge time and the time
    /// asked filled in. Only reads.
    public static func refreshed(_ mergeRequest: TaskMergeRequest) async throws -> TaskMergeRequest {
        guard case .mergeRequest(let project?, let iid) = try? ReviewRequest.parse(mergeRequest.url) else {
            throw ReviewFailure("MR 链接不是可识别的 GitLab 地址。")
        }
        guard let glab = ReviewRunner.locateGlab() else {
            throw ReviewFailure("查 MR 状态需要 GitLab CLI（glab）。安装后请登录 \(project.host)。")
        }
        let output = try? await ProcessRunner.run(
            glab, arguments: ["api", "--hostname", project.host, "projects/\(project.apiPath)/merge_requests/\(iid)"],
            environment: ClaudeCLI.environment(for: glab), timeout: 25,
            currentDirectory: FileManager.default.homeDirectoryForCurrentUser
        )
        guard let output, output.exitCode == 0, let (state, mergedAt) = state(fromAPI: output.standardOutput) else {
            log.error("glab api for MR !\(iid) failed: \(output?.standardError.split(whereSeparator: \.isNewline).last ?? "")")
            throw ReviewFailure("查不到 MR 状态。请检查公司网络和 glab 登录状态（\(project.host)）。")
        }
        var next = mergeRequest
        next.state = state
        next.mergedAt = mergedAt
        next.checkedAt = Date()
        return next
    }

    /// The state and merge time from GitLab's MR JSON; nil when it is not one.
    static func state(fromAPI data: Data) -> (TaskMergeRequest.State, Date?)? {
        guard let body = try? JSONDecoder().decode(MergeRequestState.self, from: data) else { return nil }
        let state: TaskMergeRequest.State
        switch body.state {
        case "opened", "locked": state = .opened
        case "merged": state = .merged
        case "closed": state = .closed
        default: return nil
        }
        return (state, body.merged_at.flatMap(gitLabDate))
    }

    private static func gitLabDate(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }

    // MARK: - GitLab API

    private struct MergeRequestState: Decodable {
        let state: String
        let merged_at: String?
    }
    private struct User: Decodable { let username: String }
    private struct ProjectMember: Decodable {
        let username: String
        let name: String
        let state: String?
    }
    private struct Project: Decodable { let default_branch: String? }
    private struct MergeRequest: Decodable {
        let web_url: String
        let source_branch: String
        let target_branch: String
    }

    private static func api<T: Decodable>(_ type: T.Type, _ glab: URL, _ project: ReviewProject, _ path: String,
                                          in directory: URL) async throws -> T {
        let output = try? await ProcessRunner.run(
            glab, arguments: ["api", "--hostname", project.host, path],
            environment: ClaudeCLI.environment(for: glab), timeout: 25, currentDirectory: directory
        )
        guard let output, output.exitCode == 0, let value = try? JSONDecoder().decode(T.self, from: output.standardOutput) else {
            log.error("glab api \(path) failed: \(output?.standardError.split(whereSeparator: \.isNewline).last ?? "")")
            throw ReviewFailure("无法读取 GitLab 信息。请检查公司网络和 glab 登录状态（\(project.host)）。")
        }
        return value
    }

    private static func encoded(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? value
    }

    private static let log = AppLog("merge-request")
}
