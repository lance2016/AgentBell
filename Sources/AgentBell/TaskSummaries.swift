import BellCore
import Foundation
import Observation

enum SummaryPreference {
    static let template = "summary.promptTemplate"
    static let model = "summary.model"
}

/// Task summaries being written, and the problems the last one found, waiting to be kept
/// as issues. A summary lives in its task (`summary.md`); this holds only what a run
/// leaves until it is dealt with, for this run of the app.
@MainActor
@Observable
final class TaskSummaries {
    enum Stage: Equatable {
        case reading
        case writing
        case failed(String)

        var running: Bool { self == .reading || self == .writing }
    }

    private(set) var stages: [UUID: Stage] = [:]
    /// Found in the sessions by the last run, not yet kept or dismissed.
    private(set) var problems: [UUID: [TaskSummary.Problem]] = [:]
    /// A summary ended: its task, and whether it failed.
    @ObservationIgnored var onFinish: ((_ task: UUID, _ title: String, _ body: String, _ failed: Bool) -> Void)?

    @ObservationIgnored private unowned let sessions: SessionStore
    @ObservationIgnored private var jobs: [UUID: Task<Void, Never>] = [:]

    init(sessions: SessionStore) {
        self.sessions = sessions
    }

    private var tasks: TaskStore { sessions.tasks }

    var runningCount: Int { stages.values.count(where: \.running) }

    func cancelAll() {
        for id in jobs.keys { cancel(id) }
    }

    /// Writes the task's summary again from all its sessions, replacing the one there.
    func start(_ id: UUID) {
        guard jobs[id] == nil, let task = tasks.task(id) else { return }
        let template = UserDefaults.standard.string(forKey: SummaryPreference.template) ?? TaskSummary.defaultTemplate
        let model = UserDefaults.standard.string(forKey: SummaryPreference.model).flatMap(ReviewModel.init) ?? .recommended
        let claude = sessions.claude
        stages[id] = .reading
        problems[id] = nil
        jobs[id] = Task { [weak self] in
            do {
                guard case .ready(let executable) = claude else {
                    throw ReviewFailure("找不到 Claude Code。请先在 \(AppBrand.displayName) 通用设置选择可用的 Claude。")
                }
                // Transcripts can be tens of MB: read off the main thread.
                let conversations = await Task.detached(priority: .userInitiated) {
                    TaskSummary.conversations(of: task)
                }.value
                try Task.checkCancellation()
                guard !conversations.isEmpty else {
                    throw ReviewFailure(task.sessions.contains { $0.sessionID != nil }
                                        ? "这个任务的会话记录已被 Claude Code 清理，没有可写的内容。"
                                        : "这个任务还没有关联会话。先在会话详情里点「加入任务」，再生成小结。")
                }
                self?.stages[id] = .writing
                let material = TaskSummary.material(for: task, conversations: conversations)
                let (answer, workspace) = try await TaskSummary.run(material: material, template: template,
                                                                    claude: executable, model: model)
                guard !Task.isCancelled, let self else {
                    TaskSummary.discardWorkspace(workspace)
                    return
                }
                self.finish(id, answer: answer, workspace: workspace, model: model)
            } catch where Task.isCancelled {
                // Stopped by the user: `cancel` already cleared it.
            } catch {
                self?.fail(id, error.localizedDescription)
            }
        }
    }

    func cancel(_ id: UUID) {
        jobs.removeValue(forKey: id)?.cancel()
        stages[id] = nil
    }

    /// Clears a failure.
    func dismissFailure(_ id: UUID) {
        if case .failed = stages[id] { stages[id] = nil }
    }

    /// The problems picked become issues: solved ones resolved with how, the rest open.
    func keep(_ picked: [TaskSummary.Problem], for id: UUID) {
        let now = Date()
        for problem in picked {
            let issue = TaskIssue(title: problem.title, detail: "", source: .other, createdAt: now)
            tasks.addIssue(problem.isSolved ? issue.resolved(with: problem.resolution, at: now) : issue, to: id)
        }
        problems[id] = nil
    }

    func dismissProblems(_ id: UUID) {
        problems[id] = nil
    }

    private func finish(_ id: UUID, answer: BackgroundClaude.Answer, workspace: URL, model: ReviewModel) {
        jobs[id] = nil
        stages[id] = nil
        guard let task = tasks.task(id) else {
            TaskSummary.discardWorkspace(workspace)
            return
        }
        let (summary, found) = TaskSummary.split(answer.text)
        guard !summary.isEmpty else {
            // Writing it empty would put the summary there in the Trash.
            TaskSummary.discardWorkspace(workspace)
            fail(id, "Claude 只列了遇到的问题，没有写小结。原来的小结保留着，可以重试。")
            return
        }
        let previous = task.summaryRun
        tasks.update(id) { current in
            var next = current
            next.summary = summary
            next.summaryRun = SummaryRun(sessionID: answer.sessionID, workspace: workspace.path, model: model, at: Date())
            return next
        }
        if let previous { TaskSummary.discardWorkspace(URL(fileURLWithPath: previous.workspace)) }
        let known = Set(task.issues.map(\.title))
        let new = found.filter { !known.contains($0.title) }
        if !new.isEmpty { problems[id] = new }
        onFinish?(id, "小结写好了", task.title.isEmpty ? "未命名任务" : task.title, false)
    }

    private static let log = AppLog("summary")

    private func fail(_ id: UUID, _ message: String) {
        Self.log.error("summary failed: \(message)")
        jobs[id] = nil
        stages[id] = .failed(message)
        onFinish?(id, "小结没写成", message, true)
    }
}
