import BellCore
import Foundation
import Observation

/// 待我审查: the open MRs naming the user as a reviewer. GitLab is asked at launch, every
/// hour, when the list is opened after a while, and when the user asks.
@MainActor
@Observable
final class AssignedReviewStore {
    enum Phase: Equatable {
        case idle
        case checking
        case failed(String)
    }

    private(set) var requests: [AssignedMergeRequest] = []
    private(set) var phase: Phase = .idle
    private(set) var checkedAt: Date?
    /// MRs that showed up since the last check and wait on the user.
    @ObservationIgnored var onNew: (([AssignedMergeRequest]) -> Void)?
    /// The saved reports, which tell what the user has reviewed.
    @ObservationIgnored var records: () -> [ReviewRecord] = { [] }
    /// The reviews running or failed in this run, newest first: a row says it is under way.
    @ObservationIgnored var jobs: () -> [(id: String, request: ReviewRequest, running: Bool)] = { [] }
    /// The MRs marked handled, by link, at the commit they were marked at.
    private(set) var handled: [String: String]

    static let interval = Duration.seconds(3600)
    /// Opening the list asks again when the last answer is older than this.
    static let staleAfter: TimeInterval = 15 * 60
    /// The MRs listed last time, so only new ones are announced; none before the first check.
    private static let seenKey = "assigned.seen"
    static let handledKey = "assigned.handled"

    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        handled = defaults.dictionary(forKey: Self.handledKey) as? [String: String] ?? [:]
    }

    func start() {
        refresh()
        timer = Task { [weak self] in
            while true {
                do { try await Task.sleep(for: Self.interval) } catch { return }
                self?.refresh()
            }
        }
    }

    func standing(of request: AssignedMergeRequest) -> ReviewStanding {
        AssignedReviews.standing(of: request, in: records(), jobs: jobs(), handledHead: handled[request.url])
    }

    /// Folds the MR away until the author pushes again, as after reviewing it on GitLab.
    func setHandled(_ request: AssignedMergeRequest, _ isHandled: Bool) {
        var changed = handled
        changed[request.url] = isHandled ? request.head : nil
        saveHandled(changed)
    }

    private func saveHandled(_ changed: [String: String]) {
        guard changed != handled else { return }
        handled = changed
        defaults.set(changed, forKey: Self.handledKey)
    }

    /// What the 待我审查 tab counts.
    var waitingCount: Int { requests.filter { AssignedReviews.waits($0, standing: standing(of: $0)) }.count }

    func refresh() {
        guard phase != .checking else { return }
        phase = .checking
        Task {
            do {
                let (found, usernames) = try await AssignedReviews.fetch()
                // Advertised to colleagues, who find their MRs' people by it.
                if UserDefaults.standard.stringArray(forKey: PeerExchange.Key.gitlabUsernames) != usernames {
                    UserDefaults.standard.set(usernames, forKey: PeerExchange.Key.gitlabUsernames)
                }
                apply(found)
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    /// Asks GitLab now and returns the MRs that wait on the user, for 早报.
    func fetchWaiting() async throws -> [AssignedMergeRequest] {
        let (found, _) = try await AssignedReviews.fetch()
        apply(found)
        return found.filter { AssignedReviews.waits($0, standing: standing(of: $0)) }
    }

    func refreshIfStale() {
        if let checkedAt, Date().timeIntervalSince(checkedAt) < Self.staleAfter { return }
        refresh()
    }

    private func apply(_ found: [AssignedMergeRequest]) {
        let seen = UserDefaults.standard.stringArray(forKey: Self.seenKey).map(Set.init)
        requests = found
        checkedAt = Date()
        phase = .idle
        // An MR no longer listed has been merged or closed: its mark goes with it.
        saveHandled(handled.filter { url, _ in found.contains { $0.url == url } })
        UserDefaults.standard.set(found.map(\.url), forKey: Self.seenKey)
        guard let seen else { return }
        let new = found.filter { !seen.contains($0.url) && AssignedReviews.waits($0, standing: standing(of: $0)) }
        if !new.isEmpty { onNew?(new) }
    }
}
