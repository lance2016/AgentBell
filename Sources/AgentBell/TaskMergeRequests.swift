import BellCore
import Foundation
import Observation

/// Merge requests being prepared from tasks: the branch checked, then the form filled in
/// and submitted. What is submitted ends up in the task (`mergeRequest`); this holds only
/// the open forms, for this run of the app.
@MainActor
@Observable
final class TaskMergeRequests {
    enum Stage: Equatable {
        case checking(directory: String)
        case ready(MergeRequestPublisher.Check)
        case submitting(MergeRequestPublisher.Check)
        case failed(directory: String, message: String)

        var directory: String {
            switch self {
            case .checking(let directory), .failed(let directory, _): directory
            case .ready(let check), .submitting(let check): check.directory.path
            }
        }
    }

    private(set) var stages: [UUID: Stage] = [:]
    /// Tasks whose MR state is being asked of GitLab.
    private(set) var refreshing: Set<UUID> = []
    /// Why the last ask failed, until the next one.
    private(set) var refreshFailures: [UUID: String] = [:]

    @ObservationIgnored private let tasks: TaskStore
    @ObservationIgnored private var jobs: [UUID: Task<Void, Never>] = [:]

    init(tasks: TaskStore) {
        self.tasks = tasks
    }

    /// Opens the form for the task and checks the branch in `directory`. Only reads.
    func open(_ id: UUID, directory: String) {
        if case .submitting = stages[id] { return }
        jobs.removeValue(forKey: id)?.cancel()
        stages[id] = .checking(directory: directory)
        jobs[id] = Task { [weak self] in
            do {
                let check = try await MergeRequestPublisher.check(directory: URL(fileURLWithPath: directory))
                guard !Task.isCancelled else { return }
                self?.stages[id] = .ready(check)
            } catch where Task.isCancelled {
                // Closed or reopened: nothing to show, and the job slot may be a newer one's.
                return
            } catch {
                self?.stages[id] = .failed(directory: directory, message: error.localizedDescription)
            }
            self?.jobs[id] = nil
        }
    }

    /// Closes the form. A submission already sent runs to its end.
    func close(_ id: UUID) {
        if case .submitting = stages[id] { return }
        jobs.removeValue(forKey: id)?.cancel()
        stages[id] = nil
    }

    func submit(_ id: UUID, draft: MergeRequestPublisher.Draft) {
        guard case .ready(let check) = stages[id] else { return }
        Self.rememberReviewers(draft.reviewers, for: check.project)
        stages[id] = .submitting(check)
        // Not cancelled by closing: a push or an MR half sent is worse than one finished.
        jobs[id] = Task { [weak self] in
            do {
                if draft.pushFirst && check.push != .pushed { try await Self.runProjectCheck(in: check.directory.path) }
                let made = try await MergeRequestPublisher.publish(draft, check: check)
                self?.tasks.update(id) { current in
                    var next = current
                    next.mergeRequest = made
                    return next
                }
                self?.stages[id] = nil
            } catch {
                self?.stages[id] = .failed(directory: check.directory.path, message: error.localizedDescription)
            }
            self?.jobs[id] = nil
        }
    }

    // MARK: - State

    /// Asked when a task's detail opens: only once an MR is submitted, until GitLab says
    /// it is merged, and at most once a minute.
    func refreshIfDue(_ task: DevTask) {
        guard task.status != .done, let mergeRequest = task.mergeRequest, mergeRequest.state != .merged else { return }
        if let checked = mergeRequest.checkedAt, Date().timeIntervalSince(checked) < 60 { return }
        refresh(task.id)
    }

    func refresh(_ id: UUID) {
        guard !refreshing.contains(id), let mergeRequest = tasks.task(id)?.mergeRequest else { return }
        refreshing.insert(id)
        refreshFailures[id] = nil
        Task { [weak self] in
            do {
                let next = try await MergeRequestPublisher.refreshed(mergeRequest)
                self?.tasks.recordMergeRequestState(next, of: id)
            } catch {
                self?.refreshFailures[id] = error.localizedDescription
            }
            self?.refreshing.remove(id)
        }
    }

    /// The repository's 推送前检查, when it has one, before 先推送 sends the branch.
    private static func runProjectCheck(in directory: String) async throws {
        guard let status = await WorkspaceGit.status(cwd: directory),
              let command = ProjectChecks.command(for: status.repositoryKey) else { return }
        let result = try await WorkspaceGit.runCheck(command, status: status)
        guard !result.passed else { return }
        let tail = result.output.split(separator: "\n", omittingEmptySubsequences: false).suffix(30).joined(separator: "\n")
        throw WorkspaceGit.Failure("推送前检查没通过，没有推送，也没有提交 MR。\n\n" + tail)
    }

    // MARK: - Reviewers

    private static let reviewersKey = "mergeRequest.reviewers"
    private static let recentKey = "mergeRequest.recentReviewers"
    private static let recentLimit = 6

    /// What the form starts with: the default reviewers from settings, else the ones
    /// asked last time on the project.
    static func initialReviewers(for project: ReviewProject) -> [String] {
        let defaults = MergeRequestPublisher.usernames(
            UserDefaults.standard.string(forKey: MergeRequestPreference.defaultReviewers) ?? ""
        )
        return defaults.isEmpty ? saved(reviewersKey)[key(project)] ?? [] : defaults
    }

    /// Reviewers asked on the project, latest first, offered with one click.
    static func recentReviewers(for project: ReviewProject) -> [String] {
        saved(recentKey)[key(project)] ?? []
    }

    private static func rememberReviewers(_ reviewers: [String], for project: ReviewProject) {
        var last = saved(reviewersKey)
        last[key(project)] = reviewers
        UserDefaults.standard.set(last, forKey: reviewersKey)
        var recent = saved(recentKey)
        let earlier = (recent[key(project)] ?? []).filter { !reviewers.contains($0) }
        recent[key(project)] = Array((reviewers + earlier).prefix(recentLimit))
        UserDefaults.standard.set(recent, forKey: recentKey)
    }

    private static func saved(_ defaultsKey: String) -> [String: [String]] {
        UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: [String]] ?? [:]
    }

    private static func key(_ project: ReviewProject) -> String { project.host + "/" + project.path }
}

enum MergeRequestPreference {
    /// Usernames as typed, comma separated; empty for none.
    static let defaultReviewers = "mergeRequest.defaultReviewers"
}
