import BellCore
import BellSupport
import BellUI
import Foundation
import Observation

enum SummaryPreference {
    static let template = "summary.promptTemplate"
    static let model = "summary.model"
}

/// Summaries being written, one per repository of a task, and the problems the last one
/// found, waiting to be kept as issues. A summary lives in its task (`summary.md`); this
/// holds only what a run leaves until it is dealt with, for this run of the app.
@MainActor
@Observable
final class TaskSummaries {
    enum Stage: Equatable {
        case reading
        case writing
        case failed(String)

        var running: Bool { self == .reading || self == .writing }
    }

    private(set) var stages: [DeliveryKey: Stage] = [:]
    /// Found in the sessions by the last run, not yet kept or dismissed.
    private(set) var problems: [DeliveryKey: [TaskSummary.Problem]] = [:]
    /// A summary ended: its task, and whether it failed.
    @ObservationIgnored var onFinish: ((_ task: UUID, _ title: String, _ body: String, _ failed: Bool) -> Void)?

    @ObservationIgnored private unowned let sessions: SessionStore
    @ObservationIgnored private var jobs: [DeliveryKey: Task<Void, Never>] = [:]

    init(sessions: SessionStore) {
        self.sessions = sessions
    }

    private var tasks: TaskStore { sessions.tasks }

    var runningCount: Int { stages.values.count(where: \.running) }

    func cancelAll() {
        for id in jobs.keys { cancel(id) }
    }

    /// The summaries of the task being written, failed or waiting on their problems.
    func stages(of id: UUID) -> [DeliveryKey: Stage] {
        stages.filter { $0.key.task == id }
    }

    /// Writes the repository's summary again from all the task's sessions there,
    /// replacing the one there.
    func start(_ key: DeliveryKey) {
        let id = key.task
        guard jobs[key] == nil, let task = tasks.task(id) else { return }
        let template = UserDefaults.standard.string(forKey: SummaryPreference.template) ?? TaskSummary.defaultTemplate
        let model = UserDefaults.standard.string(forKey: SummaryPreference.model).flatMap(ClaudeModel.init) ?? .recommended
        let claude = sessions.claude
        stages[key] = .reading
        problems[key] = nil
        jobs[key] = Task { [weak self] in
            do {
                guard case .ready(let executable) = claude else {
                    throw UserFacingError("找不到 Claude Code。请先在 \(AppBrand.displayName) 通用设置选择可用的 Claude。")
                }
                // Transcripts can be tens of MB: read off the main thread.
                let conversations = await Task.detached(priority: .userInitiated) {
                    TaskSummary.conversations(of: task, in: key.repository)
                }.value
                try Task.checkCancellation()
                guard !conversations.isEmpty else {
                    let place = task.spansRepositories ? "这个任务在 \(key.repository) 的" : "这个任务的"
                    throw UserFacingError(task.sessions.contains { $0.sessionID != nil && $0.projectName == key.repository }
                                        ? "\(place)会话记录已被 Claude Code 清理，没有可写的内容。"
                                        : "这个任务还没有关联会话。先在会话详情里点「加入任务」，再生成小结。")
                }
                self?.stages[key] = .writing
                let material = TaskSummary.material(for: task, repository: key.repository,
                                                    conversations: conversations)
                let (answer, workspace) = try await TaskSummary.run(material: material, template: template,
                                                                    claude: executable, model: model)
                guard !Task.isCancelled, let self else {
                    TaskSummary.discardWorkspace(workspace)
                    return
                }
                self.finish(key, answer: answer, workspace: workspace, model: model)
            } catch where Task.isCancelled {
                // Stopped by the user: `cancel` already cleared it.
            } catch {
                self?.fail(key, error.localizedDescription)
            }
        }
    }

    func cancel(_ key: DeliveryKey) {
        jobs.removeValue(forKey: key)?.cancel()
        stages[key] = nil
    }

    /// Clears a failure.
    func dismissFailure(_ key: DeliveryKey) {
        if case .failed = stages[key] { stages[key] = nil }
    }

    /// The problems picked become issues: solved ones resolved with how, the rest open.
    /// Over several repositories they are about the one the summary was written for.
    func keep(_ picked: [TaskSummary.Problem], for key: DeliveryKey) {
        let now = Date()
        let repository = tasks.task(key.task)?.spansRepositories == true ? key.repository : nil
        for problem in picked {
            let issue = TaskIssue(title: problem.title, detail: "", source: .other, repository: repository, createdAt: now)
            tasks.addIssue(problem.isSolved ? issue.resolved(with: problem.resolution, at: now) : issue, to: key.task)
        }
        problems[key] = nil
    }

    func dismissProblems(_ key: DeliveryKey) {
        problems[key] = nil
    }

    private func finish(_ key: DeliveryKey, answer: BackgroundClaude.Answer, workspace: URL, model: ClaudeModel) {
        jobs[key] = nil
        stages[key] = nil
        guard let task = tasks.task(key.task) else {
            TaskSummary.discardWorkspace(workspace)
            return
        }
        let (summary, found) = TaskSummary.split(answer.text)
        guard !summary.isEmpty else {
            // Writing it empty would put the summary there in the Trash.
            TaskSummary.discardWorkspace(workspace)
            fail(key, "Claude 只列了遇到的问题，没有写小结。原来的小结保留着，可以重试。")
            return
        }
        let previous = task.delivery(key.repository).summaryRun
        tasks.update(key.task) { current in
            current.updatingDelivery(key.repository) { delivery in
                var next = delivery
                next.summary = summary
                next.summaryRun = SummaryRun(sessionID: answer.sessionID, workspace: workspace.path, model: model,
                                             at: Date())
                return next
            }
        }
        if let previous { TaskSummary.discardWorkspace(URL(fileURLWithPath: previous.workspace)) }
        let known = Set(task.issues.map(\.title))
        let new = found.filter { !known.contains($0.title) }
        if !new.isEmpty { problems[key] = new }
        onFinish?(key.task, "小结写好了", Self.name(of: task, key), false)
    }

    /// The task, and the repository when it spans several.
    private static func name(of task: DevTask, _ key: DeliveryKey) -> String {
        let title = task.title.isEmpty ? "未命名任务" : task.title
        return task.spansRepositories ? "\(title) · \(key.repository)" : title
    }

    private static let log = AppLog("summary")

    private func fail(_ key: DeliveryKey, _ message: String) {
        Self.log.error("summary failed: \(message)")
        jobs[key] = nil
        stages[key] = .failed(message)
        onFinish?(key.task, "小结没写成", message, true)
    }
}
