import BellCore
import BellSupport
import Foundation
import Observation

/// The 数据 page's figures. The ledger is brought up to date off the main thread when the
/// app starts, every six hours after, and when the page opens, so sessions make it in
/// before Claude Code deletes their files even if the page is never looked at.
@MainActor
@Observable
final class StatsStore {
    var period: WeeklyPeriod = .thisWeek {
        didSet { if period != oldValue { rebuild() } }
    }
    private(set) var report: DevReport?
    /// The same stretch of the period before, for the change shown under each figure.
    private(set) var previous: DevReport?
    /// Nil while being counted.
    private(set) var git: GitActivity?
    /// Reading session files. The first time reads them all, which takes a while.
    private(set) var updating = false
    /// Set while the ledger has never been filled: the page says so instead of zeros.
    private(set) var firstRead = false
    /// Why the counts read last could not be kept: the next read starts over.
    private(set) var saveFailure: String?

    @ObservationIgnored private var ledger: StatsLedger?
    @ObservationIgnored private var updatedAt: Date?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var gitTask: Task<Void, Never>?
    /// Commits are counted only for a page someone is looking at.
    @ObservationIgnored private var showing = false
    private static let backgroundInterval: Duration = .seconds(6 * 3600)
    /// Opening the page again within this long shows what is there.
    private static let refreshAfter: TimeInterval = 60
    private let log = AppLog("stats")

    /// The page is on screen: its figures are brought up to date and commits counted.
    func pageAppeared() {
        showing = true
        update()
        if git == nil { collectGit() }
    }

    func pageDisappeared() {
        showing = false
    }

    func startWatching() {
        guard timer == nil else { return }
        timer = Task { [weak self] in
            while !Task.isCancelled {
                self?.update()
                try? await Task.sleep(for: Self.backgroundInterval)
            }
        }
    }

    /// 刷新: reads what changed now, however recently it last did.
    func refresh() {
        guard !updating else { return }
        updatedAt = nil
        update()
    }

    /// Reads the files changed since the last time; shows the saved figures meanwhile.
    func update() {
        guard !updating else { return }
        if let updatedAt, Date().timeIntervalSince(updatedAt) < Self.refreshAfter { return }
        updating = true
        let known = ledger
        Task {
            let saved: StatsLedger
            if let known {
                saved = known
            } else {
                saved = await Task.detached(priority: .utility) { StatsLedger.load() }.value
                ledger = saved
                firstRead = saved.entries.isEmpty
                rebuild()
            }
            let (updated, failure) = await Task.detached(priority: .utility) { () -> (StatsLedger, String?) in
                let updated = StatsScanner.update(saved)
                do {
                    try updated.save()
                    return (updated, nil)
                } catch {
                    return (updated, error.localizedDescription)
                }
            }.value
            if let failure { log.error("ledger not saved: \(failure)") }
            saveFailure = failure
            log.info("ledger updated: \(updated.entries.count) session files")
            ledger = updated
            updatedAt = Date()
            updating = false
            firstRead = false
            rebuild()
        }
    }

    private func rebuild() {
        guard let ledger else { return }
        let now = Date()
        let interval = period.interval(now: now)
        let report = DevReport.build(ledger, interval: interval)
        self.report = report
        previous = DevReport.build(ledger, interval: DevReport.previous(interval, now: now, isMonth: period.isMonth))
        gitTask?.cancel()
        git = nil
        if showing { collectGit() }
    }

    private func collectGit() {
        guard let report else { return }
        let roots = report.projects.map(\.root)
        let interval = period.interval()
        gitTask?.cancel()
        gitTask = Task {
            let activity = await GitActivity.collect(roots: roots, interval: interval)
            guard !Task.isCancelled else { return }
            git = activity
        }
    }
}
