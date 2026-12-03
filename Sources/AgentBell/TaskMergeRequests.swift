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
    @ObservationIgnored private var refreshLoop: Task<Void, Never>?
    @ObservationIgnored private var lastAttempts: [UUID: Date] = [:]
    private static let refreshInterval: TimeInterval = 60
    /// A closed MR is rarely reopened: asked about now and then, not every minute.
    private static let closedRefreshInterval: TimeInterval = 600
    private static let refreshBatchSize = 2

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
        // The form ran 推送前检查 on this commit already; publishing refuses any other.
        jobs[id] = Task { [weak self] in
            do {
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

    /// One bounded watcher for the application, independent of task selection or open windows.
    /// Uses the last attempt as well as the last successful check, so errors cannot starve
    /// other tasks and a flaky GitLab host is not retried on every view update.
    func startWatching() {
        guard refreshLoop == nil else { return }
        refreshLoop = Task { [weak self] in
            while !Task.isCancelled {
                guard self != nil else { return }
                self?.refreshBatch(now: .now)
                do { try await Task.sleep(for: .seconds(Self.refreshInterval)) }
                catch { return }
            }
        }
    }

    private func refreshBatch(now: Date) {
        let capacity = max(0, Self.refreshBatchSize - refreshing.count)
        guard capacity > 0 else { return }
        let pending = tasks.tasks.compactMap { task -> (UUID, Date)? in
            guard task.status != .done, let request = task.mergeRequest,
                  request.state != .merged, !refreshing.contains(task.id) else { return nil }
            let checked = max(request.checkedAt ?? request.at, lastAttempts[task.id] ?? .distantPast)
            let interval = request.state == .closed ? Self.closedRefreshInterval : Self.refreshInterval
            guard now.timeIntervalSince(checked) >= interval else { return nil }
            return (task.id, checked)
        }
        for (id, _) in pending.sorted(by: { $0.1 < $1.1 }).prefix(capacity) { refresh(id) }
    }

    func refresh(_ id: UUID) {
        guard !refreshing.contains(id), let mergeRequest = tasks.task(id)?.mergeRequest else { return }
        refreshing.insert(id)
        lastAttempts[id] = .now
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

    /// Forgets the task's MR, to deliver it again from the start. GitLab is not touched:
    /// an MR still open there stays open. A state being asked for meanwhile is dropped.
    func unlink(_ id: UUID) {
        tasks.update(id) { current in
            var next = current
            next.mergeRequest = nil
            return next
        }
        refreshFailures[id] = nil
        lastAttempts[id] = nil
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
