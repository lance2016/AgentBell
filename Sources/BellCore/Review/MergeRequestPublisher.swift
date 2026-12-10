import BellSupport
import Foundation

/// Submits a task's summary as a GitLab merge request with `glab`. `check` only reads:
/// the branch, whether it is committed and pushed, the signed-in user and any open MR
/// from the branch. `baseState` fetches the target to tell whether a rebase is needed.
/// `publish` checks both again, and pushes only when the draft asks it to. A long-lived
/// branch is never the source (`sourceRefusal`): nothing is pushed or sent from it.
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
        try await check(directory: directory, glab: CommandLineTool.locateGlab())
    }

    static func check(directory: URL, glab: URL?) async throws -> Check {
        let git = try CommandLineTool.gitExecutable()
        func run(_ arguments: [String], _ failure: String, timeout: TimeInterval = 10) async throws -> String {
            ReviewRunner.string(try await ReviewRunner.runGit(git, directory, arguments, failure: failure, timeout: timeout))
        }
        _ = try await run(["rev-parse", "--show-toplevel"], "这个工作区已经不是 Git 仓库了。")
        let branch = try await run(["rev-parse", "--abbrev-ref", "HEAD"], "无法读取当前分支。")
        guard !branch.isEmpty, branch != "HEAD" else {
            throw UserFacingError("工作区不在任何分支上（detached HEAD），请先切到要提交的分支。")
        }
        guard let project = try await ReviewRunner.originProject(git, directory) else {
            throw UserFacingError("origin 不是可识别的 GitLab 地址。")
        }
        guard let glab else {
            throw UserFacingError(CommandLineTool.glabMissing(host: project.host))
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
        let sameProject = open.filter {
            belongs($0.web_url, to: project) && $0.source_branch == branch && $0.isFromSameProject
        }
        guard sameProject.count <= 1 else {
            throw UserFacingError("这个分支在 GitLab 上有多个打开的 MR。请先在 GitLab 上确认要更新哪一个。")
        }
        let existing = sameProject.first.map {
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
            throw UserFacingError("origin 上的 \(branch) 有本地没有的提交：可能是你修改过已经推送的提交，也可能是别人推的。请先在任务的工作区里点推送按钮查看（会先拉取 origin 的最新状态），自己的旧版本可以覆盖，别人的提交要先在终端合并，再提交 MR。")
        }
        return .ahead(count)
    }

    // MARK: - Base

    /// Fetches the target from origin, then counts its commits the branch lacks. The fetch
    /// only moves `origin/<target>`; nothing local changes.
    public static func baseState(directory: URL, target: String) async throws -> BaseState {
        let git = try CommandLineTool.gitExecutable()
        let tracking = "refs/remotes/origin/" + target
        _ = try await ReviewRunner.runGit(
            git, directory, ["fetch", "--no-tags", "origin", "+refs/heads/\(target):\(tracking)"],
            failure: "无法从 origin 拉取 \(target)。请检查目标分支名、公司网络和 Git 权限。", timeout: 60
        )
        let counted = ReviewRunner.string(try await ReviewRunner.runGit(
            git, directory, ["rev-list", "--count", "HEAD..\(tracking)"], failure: "无法比较当前分支和 \(target)。"
        ))
        guard let behind = Int(counted) else { throw UserFacingError("无法比较当前分支和 \(target)。") }
        return behind == 0 ? .upToDate : .behind(behind)
    }

    /// What to run in the workspace to rebase onto the target.
    public static func rebaseCommand(target: String) -> String {
        "git fetch origin \(target) && git rebase origin/\(target)"
    }

    // MARK: - Publish

    public enum DeliveryProgress: Sendable, Equatable {
        case checking, pushing, pushed, sending, confirming
    }

    /// The write may have reached GitLab. Keep its scope and the exact snapshot so
    /// a user retry reads it back before attempting another write.
    public struct PendingDelivery: Sendable, Equatable {
        public let draft: Draft
        fileprivate let project: ReviewProject
        fileprivate let branch: String
        fileprivate let existingURL: String?
        fileprivate let existingAlreadyMatched: Bool
        fileprivate let username: String
        fileprivate let sentAt: Date
    }

    public struct DeliveryFailure: LocalizedError, Sendable, Equatable {
        public let message: String
        public let pushConfirmed: Bool
        public let pending: PendingDelivery?
        public var errorDescription: String? { message }

        public init(message: String, pushConfirmed: Bool, pending: PendingDelivery?) {
            self.message = message
            self.pushConfirmed = pushConfirmed
            self.pending = pending
        }
    }

    public static func publish(_ draft: Draft, check: Check, pending: PendingDelivery? = nil,
                               progress: @Sendable (DeliveryProgress) async -> Void = { _ in }) async throws -> TaskMergeRequest {
        try await publish(draft, check: check, glab: CommandLineTool.locateGlab(), now: Date(),
                          pending: pending, progress: progress)
    }

    static func publish(_ draft: Draft, check: Check, glab: URL?, now: Date, pending: PendingDelivery? = nil,
                        progress: @Sendable (DeliveryProgress) async -> Void = { _ in }) async throws -> TaskMergeRequest {
        guard let glab else {
            throw UserFacingError(CommandLineTool.glabMissing(host: check.project.host))
        }
        if let pending {
            await progress(.confirming)
            do {
                if let request = try await reconcile(pending, glab: glab, directory: check.directory, now: now) {
                    return request
                }
            } catch {
                throw DeliveryFailure(message: error.localizedDescription, pushConfirmed: true, pending: pending)
            }
        }

        await progress(.checking)
        let git = try CommandLineTool.gitExecutable()
        let head = ReviewRunner.string(try await ReviewRunner.runGit(
            git, check.directory, ["rev-parse", "HEAD"], failure: "无法读取当前提交。"
        ))
        let branch = ReviewRunner.string(try await ReviewRunner.runGit(
            git, check.directory, ["rev-parse", "--abbrev-ref", "HEAD"], failure: "无法读取当前分支。"
        ))
        guard head == check.head, branch == check.branch else {
            throw UserFacingError("检查之后分支上有了新的提交或切换了分支，请重新检查后再提交。")
        }
        // Before anything is fetched, pushed or sent: the form checks the same.
        if let refusal = sourceRefusal(branch: branch, target: draft.targetBranch, defaultBranch: check.defaultTarget) {
            throw UserFacingError(refusal)
        }
        if case .behind(let count) = try await baseState(directory: check.directory, target: draft.targetBranch) {
            throw UserFacingError("\(check.branch) 落后 origin/\(draft.targetBranch) \(count) 个提交，需要先 rebase：\n"
                                + rebaseCommand(target: draft.targetBranch))
        }
        // A preflight read prevents a stale form from making a second create. An MR
        // found unexpectedly is not evidence that this particular delivery succeeded.
        let known = try await matchingRequests(glab, project: check.project, source: check.branch,
                                               target: draft.targetBranch, openOnly: true, in: check.directory)
        let expected = check.existing?.url
        if let existing = check.existing, existing.targetBranch != draft.targetBranch {
            let oldTarget = try await matchingRequests(glab, project: check.project, source: check.branch,
                                                       target: existing.targetBranch, openOnly: true, in: check.directory)
            guard oldTarget.count == 1, oldTarget.first?.web_url == expected, known.isEmpty else {
                throw UserFacingError("GitLab 上的 MR 已变化。没有发起提交，请重新检查分支和目标后再试。")
            }
        } else if known.count > 1 || known.first?.web_url != expected {
            throw UserFacingError("GitLab 上的 MR 已变化。没有发起提交，请重新检查分支和目标后再试。")
        }

        // Re-read the remote branch rather than reusing the form's possibly stale
        // push status. A retry after a successful push needn't push the same SHA again.
        let remote = ReviewRunner.string(try await ReviewRunner.runGit(
            git, check.directory, ["ls-remote", "--heads", "origin", "refs/heads/" + check.branch],
            failure: "无法确认远端分支状态，请检查公司网络和 Git 权限。", timeout: 20
        )).split(whereSeparator: \.isWhitespace).first.map(String.init)
        if remote != head {
            guard draft.pushFirst else { throw UserFacingError("分支还没推送到 origin，勾选「先推送」后再提交。") }
            await progress(.pushing)
            let ref = "refs/heads/" + check.branch
            _ = try await ReviewRunner.runGit(
                git, check.directory, ["push", "origin", "\(head):\(ref)"],
                failure: "推送未确认，尚未提交 MR。请检查远端分支、Git 权限和公司网络后再试。", timeout: 90
            )
            // Pushing the tested SHA instead of a mutable ref does not set an
            // upstream automatically. Keep the original workflow where possible.
            _ = try? await ReviewRunner.runGit(git, check.directory,
                ["branch", "--set-upstream-to=origin/" + check.branch, "--", check.branch], failure: "")
        }
        await progress(.pushed)

        // Use the tested commit for the push and recheck the local ref and the
        // remote before sending. A worktree can change while fetch/push is running.
        do {
            let liveHead = ReviewRunner.string(try await ReviewRunner.runGit(
                git, check.directory, ["rev-parse", "refs/heads/" + check.branch], failure: "无法确认分支当前提交。"
            ))
            guard liveHead == check.head else {
                throw UserFacingError("分支在推送期间变了。本次尚未提交 MR，请重新检查。")
            }
        } catch {
            throw DeliveryFailure(message: error.localizedDescription, pushConfirmed: true, pending: nil)
        }

        let attempt = PendingDelivery(draft: draft, project: check.project, branch: check.branch,
                                      existingURL: expected, existingAlreadyMatched: known.first?.matches(draft) == true,
                                      username: check.username, sentAt: now)
        await progress(.sending)
        var environment = ClaudeCLI.environment(for: glab)
        environment["NO_COLOR"] = "1"
        let output = try? await ProcessRunner.run(
            glab, arguments: arguments(for: draft, check: check), environment: environment,
            timeout: 60, currentDirectory: check.directory
        )
        if let output, output.exitCode == 0 {
            let printed = ReviewRunner.string(output.standardOutput) + "\n" + output.standardError
            if let url = mergeRequestURL(in: printed) ?? expected,
               belongs(url, to: check.project) {
                var request = TaskMergeRequest(url: url, sourceBranch: check.branch, targetBranch: draft.targetBranch, at: now)
                request.state = .opened
                return request
            }
        }
        // GitLab answered no: said along with the result check, which still runs because
        // a write that failed late may have landed.
        let refused = output.flatMap { $0.exitCode == 0 ? nil : WorkspaceGit.combined($0) }.flatMap { $0.isEmpty ? nil : $0 }
        await progress(.confirming)
        do {
            if let request = try await reconcile(attempt, glab: glab, directory: check.directory, now: .now) {
                return request
            }
        } catch {
            throw DeliveryFailure(message: error.localizedDescription, pushConfirmed: true, pending: attempt)
        }
        let message = refused.map { "GitLab 没有创建 MR，glab 的回复：\n\($0)\n重试前会再次向 GitLab 核对，不会直接重复创建。" }
            ?? "暂未查到本次 MR。重试前会再次向 GitLab 核对，不会直接重复创建。"
        throw DeliveryFailure(message: message, pushConfirmed: true, pending: attempt)
    }

    /// Why no MR can be made from `branch` into `target`: a long-lived branch as the source
    /// (`WorkspaceGit.isProtected`), or the same branch on both sides.
    public static func sourceRefusal(branch: String, target: String, defaultBranch: String) -> String? {
        if WorkspaceGit.isProtected(branch, defaultBranch: defaultBranch) {
            return "不能从 \(branch) 发起 MR：它是默认分支或长期分支，麦麦不会推送它，也不会用它当源分支。"
                + "请先在新分支上提交（git switch -c feat/…），再提交 MR。"
        }
        if branch == target { return "源分支和目标分支是同一个分支（\(branch)），GitLab 不会创建这样的 MR。" }
        return nil
    }

    /// Read-only result check, even when local validation no longer passes.
    public static func verify(_ pending: PendingDelivery) async throws -> TaskMergeRequest? {
        guard let glab = CommandLineTool.locateGlab() else {
            throw UserFacingError(CommandLineTool.glabMissing())
        }
        return try await reconcile(pending, glab: glab, directory: FileManager.default.homeDirectoryForCurrentUser, now: .now)
    }

    private static func belongs(_ url: String, to project: ReviewProject) -> Bool {
        guard case .mergeRequest(let parsed?, _) = try? ReviewRequest.parse(url) else { return false }
        return parsed == project
    }

    private static func matchingRequests(_ glab: URL, project: ReviewProject, source: String, target: String,
                                         openOnly: Bool, in directory: URL) async throws -> [MergeRequest] {
        let state = openOnly ? "opened" : "all"
        let path = "projects/\(project.apiPath)/merge_requests?state=\(state)"
            + "&source_branch=\(encoded(source))&target_branch=\(encoded(target))&per_page=100"
        let list = try await api([MergeRequest].self, glab, project, path, in: directory)
        return list.filter {
            belongs($0.web_url, to: project) && $0.source_branch == source && $0.target_branch == target
            && ($0.isFromSameProject)
        }
    }

    private static func reconcile(_ attempt: PendingDelivery, glab: URL, directory: URL,
                                  now: Date) async throws -> TaskMergeRequest? {
        let list = try await matchingRequests(glab, project: attempt.project, source: attempt.branch,
                                             target: attempt.draft.targetBranch, openOnly: false, in: directory)
        let candidates: [MergeRequest]
        if let url = attempt.existingURL {
            candidates = list.filter { $0.web_url == url }
        } else {
            // Ignore older closed requests for the same branch pair, but don't
            // assume an open request means this request succeeded.
            candidates = list.filter {
                let recent = $0.created_at.flatMap(gitLabDate).map { $0 >= attempt.sentAt.addingTimeInterval(-2) } ?? false
                return recent || $0.state == "opened" || $0.state == "locked"
            }
        }
        guard !candidates.isEmpty else {
            if attempt.existingURL != nil {
                throw UserFacingError("查不到原来的 MR，无法确认是否更新。请在 GitLab 上核对，暂不会再次提交。")
            }
            return nil
        }
        guard candidates.count == 1, let found = candidates.first, found.matches(attempt.draft),
              attempt.existingURL == nil
                ? found.author?.username == attempt.username
                  && (found.created_at.flatMap(gitLabDate).map { $0 >= attempt.sentAt.addingTimeInterval(-2) } ?? false)
                : !attempt.existingAlreadyMatched else {
            throw UserFacingError("GitLab 有同分支的 MR，但无法确认是本次提交的结果。请在 GitLab 上核对，暂不会再次提交。")
        }
        var request = TaskMergeRequest(url: found.web_url, sourceBranch: found.source_branch,
                                       targetBranch: found.target_branch, at: attempt.sentAt)
        request.checkedAt = now
        request.mergedAt = found.merged_at.flatMap(gitLabDate)
        switch found.state {
        case "opened", "locked": request.state = .opened
        case "closed": request.state = .closed
        case "merged": request.state = .merged
        default: request.checkedAt = nil
        }
        return request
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
            throw UserFacingError("MR 链接不是可识别的 GitLab 地址。")
        }
        guard let glab = CommandLineTool.locateGlab() else {
            throw UserFacingError(CommandLineTool.glabMissing(host: project.host))
        }
        let output = try? await ProcessRunner.run(
            glab, arguments: ["api", "--hostname", project.host, "projects/\(project.apiPath)/merge_requests/\(iid)"],
            environment: ClaudeCLI.environment(for: glab), timeout: 25,
            currentDirectory: FileManager.default.homeDirectoryForCurrentUser
        )
        guard let output, output.exitCode == 0, let (state, mergedAt) = state(fromAPI: output.standardOutput) else {
            log.error("glab api for MR !\(iid) failed: \(output?.standardError.split(whereSeparator: \.isNewline).last ?? "")")
            throw UserFacingError("查不到 MR 状态。请检查公司网络和 glab 登录状态（\(project.host)）。")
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
        let source_project_id: Int?
        let target_project_id: Int?
        let title: String?
        let description: String?
        let created_at: String?
        let merged_at: String?
        let state: String?
        let author: User?
        let assignees: [User]?
        let reviewers: [User]?

        var isFromSameProject: Bool {
            source_project_id == nil || target_project_id == nil || source_project_id == target_project_id
        }

        func matches(_ draft: Draft) -> Bool {
            title == draft.title && description == draft.description
                && (draft.assignees.isEmpty || Set(assignees?.map(\.username) ?? []) == Set(draft.assignees))
                && (draft.reviewers.isEmpty || Set(reviewers?.map(\.username) ?? []) == Set(draft.reviewers))
        }
    }

    private static func api<T: Decodable>(_ type: T.Type, _ glab: URL, _ project: ReviewProject, _ path: String,
                                          in directory: URL) async throws -> T {
        let output = try? await ProcessRunner.run(
            glab, arguments: ["api", "--hostname", project.host, path],
            environment: ClaudeCLI.environment(for: glab), timeout: 25, currentDirectory: directory
        )
        guard let output, output.exitCode == 0, let value = try? JSONDecoder().decode(T.self, from: output.standardOutput) else {
            log.error("glab api \(path) failed: \(output?.standardError.split(whereSeparator: \.isNewline).last ?? "")")
            throw UserFacingError("无法读取 GitLab 信息。请检查公司网络和 glab 登录状态（\(project.host)）。")
        }
        return value
    }

    private static func encoded(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? value
    }

    private static let log = AppLog("merge-request")
}
