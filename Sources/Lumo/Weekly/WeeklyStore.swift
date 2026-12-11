import AppKit
import BellCore
import BellSupport
import BellUI
import Observation

enum WeeklyPreference {
    static let template = "weekly.promptTemplate"
    static let monthlyTemplate = "weekly.monthlyTemplate"
    static let model = "weekly.model"
    /// What 按要求重写 last asked for, offered again.
    static let reviseRequest = "weekly.reviseRequest"
    private static let excludedKey = "weekly.excludedProjects"
    private static let offSourcesKey = "weekly.offSources"

    /// The material sources ticked in the form; all of them until one is unticked.
    static var sources: Set<ReportSource> {
        get {
            let off = Set(UserDefaults.standard.stringArray(forKey: offSourcesKey) ?? [])
            return Set(ReportSource.allCases.filter { !off.contains($0.rawValue) })
        }
        set {
            let off = ReportSource.allCases.filter { !newValue.contains($0) }.map(\.rawValue)
            UserDefaults.standard.set(off, forKey: offSourcesKey)
        }
    }

    /// Project folders left out of reports. Kept across weeks: a project not meant for
    /// the report usually stays that way.
    static var excludedProjects: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: excludedKey) ?? []) }
        set { UserDefaults.standard.set(newValue.sorted(), forKey: excludedKey) }
    }
}

/// The weekly reports: those still being written or failed in this run, and those saved.
/// Owned by the app, not the window, so closing it loses nothing.
@MainActor
@Observable
final class WeeklyStore {
    struct Job: Identifiable {
        enum Stage: Equatable {
            case collecting
            case writing
            case failed(String)
        }

        let id: String
        let period: WeeklyPeriod
        let interval: DateInterval
        let model: ClaudeModel
        let startedAt: Date
        var material: WeeklyMaterial?
        var stage: Stage

        var title: String { "\(period.kind) \(WeeklyPeriod.days(interval))" }
        var running: Bool { stage == .collecting || stage == .writing }
    }

    private(set) var jobs: [Job] = []
    private(set) var records: [WeeklyRecord] = []
    /// A report ended: its id, and whether it failed.
    @ObservationIgnored var onFinish: ((_ id: String, _ title: String, _ body: String, _ failed: Bool) -> Void)?

    @ObservationIgnored let archive = WeeklyArchive()
    @ObservationIgnored private let sessions: SessionStore
    @ObservationIgnored private var runs: [String: Task<Void, Never>] = [:]

    init(sessions: SessionStore) {
        self.sessions = sessions
    }

    func reload() {
        records = archive.load()
    }

    func job(_ id: String) -> Job? { jobs.first { $0.id == id } }
    func record(_ id: String) -> WeeklyRecord? { records.first { $0.id == id } }

    /// Reads the week's sessions off the main thread: a week of transcripts is hundreds of MB.
    nonisolated static func collect(_ interval: DateInterval) async -> WeeklyMaterial {
        await Task.detached(priority: .userInitiated) { WeeklyMaterial.collect(in: interval) }.value
    }

    /// Starts a report and returns its id. `material` is what the form already read, if
    /// any, with every project: the ones left out are dropped when the report starts.
    @discardableResult
    func start(_ period: WeeklyPeriod, model: ClaudeModel, material: WeeklyMaterial?) -> String {
        let job = Job(id: UUID().uuidString, period: period, interval: period.interval(), model: model,
                      startedAt: Date(), material: material, stage: .collecting)
        jobs.insert(job, at: 0)
        run(job)
        return job.id
    }

    /// Starts a failed report again, reading the sessions afresh.
    func retry(_ id: String) {
        guard let index = jobs.firstIndex(where: { $0.id == id }), !jobs[index].running else { return }
        jobs[index].stage = .collecting
        jobs[index].material = nil
        run(jobs[index])
    }

    func cancel(_ id: String) {
        runs.removeValue(forKey: id)?.cancel()
        jobs.removeAll { $0.id == id }
    }

    /// Removes reports and failed jobs. A saved report goes with its session's folder.
    func delete(_ ids: Set<String>) {
        jobs.removeAll { ids.contains($0.id) && !$0.running }
        var problems: [String] = []
        for record in records where ids.contains(record.id) {
            do {
                try archive.delete(record)
                WeeklyRunner.discardWorkspace(URL(fileURLWithPath: record.workspace))
            } catch {
                problems.append(record.folder.lastPathComponent)
            }
        }
        reload()
        if !problems.isEmpty {
            let alert = NSAlert()
            alert.messageText = "部分周报无法删除"
            alert.informativeText = problems.joined(separator: "\n")
            alert.runModal()
        }
    }

    private func run(_ job: Job) {
        let templateKey = job.period.isMonth ? WeeklyPreference.monthlyTemplate : WeeklyPreference.template
        let template = UserDefaults.standard.string(forKey: templateKey)
            ?? (job.period.isMonth ? WeeklyRunner.monthlyTemplate : WeeklyRunner.defaultTemplate)
        let claude = sessions.claude
        let days = WeeklyPeriod.days(job.interval)
        let sources = WeeklyPreference.sources
        let excluded = WeeklyPreference.excludedProjects
        let tasks = Self.tasks(sessions.tasks.tasks, excluding: excluded)
        let reviews = Self.reviews(in: job.interval)
        let reports = job.period.isMonth ? archive.load().compactMap { record in
            archive.report(record).map { (record: record, text: $0) }
        } : []
        runs[job.id] = Task { [weak self] in
            do {
                guard case .ready(let executable) = claude else {
                    throw UserFacingError("找不到 Claude Code。请先在 \(AppBrand.displayName) 通用设置选择可用的 Claude。")
                }
                let read: WeeklyMaterial
                if let material = job.material {
                    read = material
                } else {
                    read = await Self.collect(job.interval)
                }
                try Task.checkCancellation()
                let material = read.excluding(excluded)
                let text: String
                let context: String
                if job.period.isMonth {
                    let monthly = MonthlyMaterial(interval: job.interval, sessions: material, tasks: tasks,
                                                  reviews: reviews, reports: reports)
                    guard !monthly.isEmpty(for: sources) else { throw Self.nothing(days, read: read, sources: sources) }
                    text = monthly.rendered(sources: sources)
                    context = MonthlyMaterial.context
                } else {
                    let report = ReportMaterial(interval: job.interval, sessions: material, tasks: tasks, reviews: reviews)
                    guard !report.isEmpty(for: sources) else { throw Self.nothing(days, read: read, sources: sources) }
                    text = report.rendered(sources: sources)
                    context = ReportMaterial.context
                }
                self?.update(job.id) {
                    $0.material = material
                    $0.stage = .writing
                }
                let prompt = WeeklyRunner.prompt(template: template, period: job.period, days: days)
                let outcome = try await WeeklyRunner.run(
                    material: text, prompt: prompt, days: days, claude: executable, model: job.model,
                    context: context, kind: job.period.kind
                )
                try Task.checkCancellation()
                self?.finish(job, material: material, outcome: outcome)
            } catch where Task.isCancelled {
                // Stopped by the user: `cancel` already took it off the list.
            } catch {
                self?.fail(job, error.localizedDescription)
            }
        }
    }

    private static func nothing(_ days: String, read: WeeklyMaterial, sources: Set<ReportSource>) -> UserFacingError {
        if sources.isEmpty { return UserFacingError("没有勾选素材来源，没有可写的内容。") }
        if read.sessionCount > 0 && sources == [.sessions] {
            return UserFacingError("\(days) 的项目都没有勾选，没有可写的内容。")
        }
        return UserFacingError("\(days) 没有找到会话记录、开发记录或审查记录。")
    }

    /// Tasks left out with their projects: those whose every workspace is in one.
    nonisolated static func tasks(_ tasks: [DevTask], excluding roots: Set<String>) -> [DevTask] {
        tasks.filter { task in task.sessions.isEmpty || task.sessions.contains { !roots.contains($0.projectRoot) } }
    }

    /// The reviews run in the period, with their reports.
    static func reviews(in interval: DateInterval) -> [ReviewedWork] {
        let archive = ReviewArchive(root: ReviewPreference.reportsRoot)
        return archive.load().filter { interval.contains($0.finishedAt) }.compactMap { record in
            archive.report(record).map { ReviewedWork(record: record, report: $0) }
        }
    }

    private func finish(_ job: Job, material: WeeklyMaterial, outcome: WeeklyOutcome) {
        runs[job.id] = nil
        let record = WeeklyRecord(id: job.id, period: job.period, interval: job.interval, model: job.model,
                                  material: material, outcome: outcome, startedAt: job.startedAt)
        do {
            _ = try archive.save(record, report: outcome.report)
        } catch {
            WeeklyRunner.discardWorkspace(outcome.workspace)
            fail(job, "\(job.period.kind)已写好，但无法保存到「\(archive.root.path)」：\(error.localizedDescription)")
            return
        }
        jobs.removeAll { $0.id == job.id }
        reload()
        onFinish?(job.id, "\(job.period.kind)写好了", "\(job.title) · \(material.sessionCount) 个会话", false)
    }

    private static let log = AppLog("weekly")

    private func fail(_ job: Job, _ message: String) {
        Self.log.error("\(job.period.kind) failed: \(message)")
        runs[job.id] = nil
        update(job.id) { $0.stage = .failed(message) }
        onFinish?(job.id, "\(job.period.kind)没写成", message, true)
    }

    private func update(_ id: String, _ change: (inout Job) -> Void) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        change(&jobs[index])
    }

    /// 按要求重写 runs here, not in the page: leaving the report or opening it in the
    /// window still shows it under way, and its answer reaches whatever page shows it.
    /// Writes to the same folder as `archive`.
    @ObservationIgnored let revisions = WeeklyRevisions(archive: WeeklyArchive())

    /// Rewrites `text`, the report as it stands, as `request` says; a failure is said.
    func revise(_ record: WeeklyRecord, from text: String, request: String, claude: URL) {
        let revisions = revisions
        Task {
            do {
                try await revisions.revise(record, from: text) { report in
                    try await WeeklyRunner.revise(report: report, request: request, kind: record.period.kind,
                                                  claude: claude, model: record.model)
                }
            } catch {
                WeeklyActions.alert("\(record.period.kind)没改成", error.localizedDescription)
            }
        }
    }
}

/// The rewrites under way and the text each replaced, by record. A rewrite lands in the
/// report's file; `landed` tells the pages showing it to read the file again, so neither
/// the old text on screen nor its autosave writes over the answer.
@MainActor
@Observable
final class WeeklyRevisions {
    /// Records Claude is rewriting now: their text cannot be edited until it is back.
    private(set) var running: Set<String> = []
    /// What each record held before its last rewrite, to put back.
    private(set) var originals: [String: String] = [:]
    /// Counts the times a record's file was written here, rewrite or restore.
    private(set) var landed: [String: Int] = [:]

    @ObservationIgnored private let archive: WeeklyArchive

    init(archive: WeeklyArchive) {
        self.archive = archive
    }

    /// Writes what `rewrite` makes of `text` to the record's file. One at a time per record.
    func revise(_ record: WeeklyRecord, from text: String,
                rewrite: (String) async throws -> String) async throws {
        guard running.insert(record.id).inserted else { return }
        defer { running.remove(record.id) }
        let revised = try await rewrite(text)
        try archive.write(revised, to: record)
        originals[record.id] = text
        landed[record.id, default: 0] += 1
    }

    /// Puts back the text from before the last rewrite.
    func restore(_ record: WeeklyRecord) throws {
        guard let original = originals[record.id] else { return }
        try archive.write(original, to: record)
        originals[record.id] = nil
        landed[record.id, default: 0] += 1
    }
}
