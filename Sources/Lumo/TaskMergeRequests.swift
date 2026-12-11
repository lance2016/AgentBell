import BellCore
import Foundation
import Observation

/// Merge requests being prepared from tasks, one per repository: the branch checked, then
/// the form filled in and submitted. What is submitted ends up in the repository's
/// delivery (`TaskDelivery.mergeRequest`); this holds only the open forms, for this run
/// of the app.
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

    private(set) var stages: [DeliveryKey: Stage] = [:]
    private(set) var deliveryProgress: [DeliveryKey: MergeRequestPublisher.DeliveryProgress] = [:]
    private(set) var deliveryFailures: [DeliveryKey: MergeRequestPublisher.DeliveryFailure] = [:]
    private(set) var savedDrafts: [DeliveryKey: MergeRequestPublisher.Draft] = [:]
    /// The workspace each saved draft was typed for: its target branch only fits there.
    private(set) var draftDirectories: [DeliveryKey: String] = [:]
    @ObservationIgnored private var pendingChecks: [DeliveryKey: MergeRequestPublisher.Check] = [:]
    @ObservationIgnored private var deliveryDirectories: [DeliveryKey: String] = [:]
    /// Tasks whose MR state is being asked of GitLab.
    private(set) var refreshing: Set<DeliveryKey> = []
    /// Why the last ask failed, until the next one.
    private(set) var refreshFailures: [DeliveryKey: String] = [:]

    @ObservationIgnored private let tasks: TaskStore
    @ObservationIgnored private var jobs: [DeliveryKey: Task<Void, Never>] = [:]
    @ObservationIgnored private var refreshLoop: Task<Void, Never>?
    @ObservationIgnored private var lastAttempts: [DeliveryKey: Date] = [:]
    private static let refreshInterval: TimeInterval = 60
    /// A closed MR is rarely reopened: asked about now and then, not every minute.
    private static let closedRefreshInterval: TimeInterval = 600
    private static let refreshBatchSize = 2

    init(tasks: TaskStore) {
        self.tasks = tasks
    }

    /// The task's open form, if any: one at a time, in the sheet over the task.
    func openForm(of id: UUID) -> (key: DeliveryKey, stage: Stage)? {
        stages.first { $0.key.task == id }.map { ($0.key, $0.value) }
    }

    /// Whether GitLab could not be asked about one of the task's MRs last time.
    func refreshFailed(for id: UUID) -> Bool {
        refreshFailures.keys.contains { $0.task == id }
    }

    /// Opens the form for the task and checks the branch in `directory`. Only reads.
    /// One form per task at a time: another repository's, still open, is closed first,
    /// and one being sent keeps the sheet until it ends.
    func open(_ key: DeliveryKey, directory requestedDirectory: String) {
        if case .submitting = stages[key] { return }
        if let other = stages.keys.first(where: { $0.task == key.task && $0 != key }) {
            if case .submitting = stages[other] { return }
            close(other)
        }
        jobs.removeValue(forKey: key)?.cancel()
        // Opening the sheet lets the user check the last operation even if the
        // local worktree or a normal branch preflight is no longer available.
        if let pendingCheck = pendingChecks[key] {
            stages[key] = .ready(pendingCheck)
            return
        }
        let directory = requestedDirectory
        if deliveryDirectories[key] != directory {
            deliveryFailures[key] = nil
        }
        stages[key] = .checking(directory: directory)
        jobs[key] = Task { [weak self] in
            do {
                let check = try await MergeRequestPublisher.check(directory: URL(fileURLWithPath: directory))
                guard !Task.isCancelled else { return }
                self?.stages[key] = .ready(check)
            } catch where Task.isCancelled {
                // Closed or reopened: nothing to show, and the job slot may be a newer one's.
                return
            } catch {
                self?.stages[key] = .failed(directory: directory, message: error.localizedDescription)
            }
            self?.jobs[key] = nil
        }
    }

    /// Keeps what was typed in the form before it is checked again, which rebuilds it.
    func keepDraft(_ key: DeliveryKey, _ draft: MergeRequestPublisher.Draft, directory: String) {
        savedDrafts[key] = draft
        draftDirectories[key] = directory
    }

    /// Closes the form, keeping what was typed in `directory`'s form when given, for the
    /// next time it opens. A submission already sent runs to its end.
    func close(_ key: DeliveryKey, keeping draft: MergeRequestPublisher.Draft? = nil, typedIn directory: String? = nil) {
        if case .submitting = stages[key] { return }
        if let draft, let directory { keepDraft(key, draft, directory: directory) }
        jobs.removeValue(forKey: key)?.cancel()
        stages[key] = nil
        deliveryProgress[key] = nil
    }

    func submit(_ key: DeliveryKey, draft: MergeRequestPublisher.Draft) {
        guard case .ready(let check) = stages[key] else { return }
        let previous = deliveryFailures[key]
        let pending = previous?.pending
        savedDrafts[key] = draft
        draftDirectories[key] = check.directory.path
        deliveryDirectories[key] = check.directory.path
        deliveryProgress[key] = .checking
        deliveryFailures[key] = nil
        stages[key] = .submitting(check)
        // Do not cancel after a write has started: the server may have done it.
        jobs[key] = Task { [weak self] in
            do {
                let made = try await MergeRequestPublisher.publish(draft, check: check, pending: pending) { [weak self] progress in
                    await self?.showProgress(progress, for: key)
                }
                Self.rememberReviewers(draft.reviewers, for: check.project)
                self?.confirmed(made, for: key)
            } catch let failure as MergeRequestPublisher.DeliveryFailure {
                self?.deliveryFailures[key] = failure
                self?.pendingChecks[key] = failure.pending == nil ? nil : check
                self?.stages[key] = .ready(check)
            } catch {
                self?.deliveryFailures[key] = MergeRequestPublisher.DeliveryFailure(
                    message: error.localizedDescription, pushConfirmed: previous?.pushConfirmed == true, pending: pending
                )
                self?.pendingChecks[key] = pending == nil ? nil : check
                self?.stages[key] = .ready(check)
            }
            self?.deliveryProgress[key] = nil
            self?.jobs[key] = nil
        }
    }

    func verify(_ key: DeliveryKey) {
        guard case .ready(let check) = stages[key], let pending = deliveryFailures[key]?.pending else { return }
        deliveryProgress[key] = .confirming
        stages[key] = .submitting(check)
        jobs[key] = Task { [weak self] in
            do {
                if let made = try await MergeRequestPublisher.verify(pending) {
                    Self.rememberReviewers(pending.draft.reviewers, for: check.project)
                    self?.confirmed(made, for: key)
                } else {
                    self?.waiting("GitLab 暂未显示本次 MR。可以稍后再核对；只有重新提交时才会尝试创建。", pending: pending, check: check, key: key)
                }
            } catch {
                self?.waiting(error.localizedDescription, pending: pending, check: check, key: key)
            }
            self?.deliveryProgress[key] = nil
            self?.jobs[key] = nil
        }
    }

    private func waiting(_ message: String, pending: MergeRequestPublisher.PendingDelivery,
                         check: MergeRequestPublisher.Check, key: DeliveryKey) {
        deliveryFailures[key] = .init(message: message, pushConfirmed: true, pending: pending)
        stages[key] = .ready(check)
    }

    /// Kept on the repository's delivery, with the other repositories' MRs its
    /// description links to (`DevTask.mergeRequestDescription`).
    private func confirmed(_ request: TaskMergeRequest, for key: DeliveryKey) {
        tasks.update(key.task) { current in
            var made = request
            made.companions = current.companionMergeRequests(of: key.repository).map(\.request.url)
            return current.updatingDelivery(key.repository) { delivery in
                var next = delivery
                next.mergeRequest = made
                return next
            }
        }
        savedDrafts[key] = nil
        draftDirectories[key] = nil
        pendingChecks[key] = nil
        deliveryDirectories[key] = nil
        deliveryFailures[key] = nil
        refreshFailures[key] = nil
        lastAttempts[key] = nil
        stages[key] = nil
    }

    private func showProgress(_ progress: MergeRequestPublisher.DeliveryProgress, for key: DeliveryKey) {
        deliveryProgress[key] = progress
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
        let pending = tasks.tasks.filter { !$0.status.isClosed }.flatMap { task in
            task.deliveries.compactMap { delivery -> (DeliveryKey, Date)? in
                let key = DeliveryKey(task: task.id, repository: delivery.repository)
                guard let request = delivery.mergeRequest, request.state != .merged,
                      !refreshing.contains(key) else { return nil }
                let checked = max(request.checkedAt ?? request.at, lastAttempts[key] ?? .distantPast)
                let interval = request.state == .closed ? Self.closedRefreshInterval : Self.refreshInterval
                guard now.timeIntervalSince(checked) >= interval else { return nil }
                return (key, checked)
            }
        }
        for (key, _) in pending.sorted(by: { $0.1 < $1.1 }).prefix(capacity) { refresh(key) }
    }

    func refresh(_ key: DeliveryKey) {
        guard !refreshing.contains(key),
              let mergeRequest = tasks.task(key.task)?.delivery(key.repository).mergeRequest else { return }
        refreshing.insert(key)
        lastAttempts[key] = .now
        refreshFailures[key] = nil
        Task { [weak self] in
            do {
                let next = try await MergeRequestPublisher.refreshed(mergeRequest)
                self?.tasks.recordMergeRequestState(next, of: key)
            } catch {
                if self?.tasks.task(key.task)?.delivery(key.repository).mergeRequest?.url == mergeRequest.url {
                    self?.refreshFailures[key] = error.localizedDescription
                }
            }
            self?.refreshing.remove(key)
        }
    }

    /// Forgets the task's MR, to deliver it again from the start. GitLab is not touched:
    /// an MR still open there stays open. A state being asked for meanwhile is dropped.
    func unlink(_ key: DeliveryKey) {
        tasks.update(key.task) { current in
            current.updatingDelivery(key.repository) { delivery in
                var next = delivery
                next.mergeRequest = nil
                return next
            }
        }
        refreshFailures[key] = nil
        lastAttempts[key] = nil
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
