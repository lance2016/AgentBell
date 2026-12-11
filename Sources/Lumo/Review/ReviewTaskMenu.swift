import BellCore
import SwiftUI

/// 挂到任务: the open tasks on the reviewed branch first, then a new task, then the
/// other open ones. A task that already has this report is shown instead. Used for a
/// saved review and for a report a colleague sent.
struct ReviewTaskMenu: View {
    let report: String?
    let head: String?
    let branch: String?
    /// The repository's path on this Mac, when known: tasks are matched in it and a new
    /// task works in it. Without it tasks are matched by `repositoryName`.
    let repository: String?
    /// Its folder name, kept on the task's review.
    let repositoryName: String?
    let tasks: TaskStore
    /// The report was hung on this task.
    let attached: (UUID) -> Void
    let openTask: (UUID) -> Void
    /// The button itself hangs the report on the first task on its branch, when there
    /// is one; its arrow opens the rest.
    var suggestsMatch = false

    var body: some View {
        let matching = Self.matching(report, in: tasks.tasks, repository: repository, repositoryName: repositoryName)
        if suggestsMatch, let first = matching.first {
            Menu {
                items(matching: matching)
            } label: {
                Label("挂到「\(Self.short(Self.name(first)))」", systemImage: "checklist")
            } primaryAction: {
                attach(to: first.id)
            }
            .disabled(report == nil)
            .help("挂到「\(Self.name(first))」，分支对得上，之后在任务里开会话逐条处理。点箭头选其他任务")
        } else {
            Menu {
                items(matching: matching)
            } label: {
                Label("挂到任务", systemImage: "checklist")
            }
            .disabled(report == nil)
            .help("把这份报告挂到开发任务下面，之后开会话逐条处理")
        }
    }

    @ViewBuilder private func items(matching: [DevTask]) -> some View {
        let attachedTasks = tasks.tasks.filter { task in
            task.reviews.contains { $0.head == head && $0.branch == branch }
        }
        let others = DevTask.listOrder(tasks.tasks)
            .filter { !$0.status.isClosed && !matching.map(\.id).contains($0.id) }
        Group {
            if !attachedTasks.isEmpty {
                Section("已挂到") {
                    ForEach(attachedTasks) { task in Button(Self.name(task)) { openTask(task.id) } }
                }
            }
            if !matching.isEmpty {
                Section("分支对得上的任务") {
                    ForEach(matching) { task in Button(Self.name(task)) { attach(to: task.id) } }
                }
            }
            Button("新建任务", systemImage: "plus") {
                guard let report else { return }
                let task = tasks.addTask(forReview: TaskReview(report: report, repository: repositoryName,
                                                               createdAt: Date()),
                                         project: repository)
                attached(task.id)
            }
            if !others.isEmpty {
                Section("其他进行中的任务") {
                    ForEach(others) { task in Button(Self.name(task)) { attach(to: task.id) } }
                }
            }
        }
    }

    /// The open tasks with a workspace on the report's branch.
    static func matching(_ report: String?, in tasks: [DevTask], repository: String?,
                         repositoryName: String?) -> [DevTask] {
        guard let header = ReviewHeader(report ?? "") else { return [] }
        if let repository { return header.matchingTasks(tasks, repository: repository) }
        return header.matchingTasks(tasks, repositoryNamed: repositoryName)
    }

    static func name(_ task: DevTask) -> String {
        task.title.isEmpty ? "未命名任务" : task.title
    }

    /// Short enough for a toolbar button; the help has it in full.
    static func short(_ name: String) -> String {
        name.count > 12 ? name.prefix(12) + "…" : name
    }

    private func attach(to id: UUID) {
        guard let report else { return }
        tasks.addReview(TaskReview(report: report, repository: repositoryName, createdAt: Date()), to: id)
        attached(id)
    }
}
