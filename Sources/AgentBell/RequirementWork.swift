import BellCore
import Foundation

/// What a requirement does to development tasks: tasks made from it or its plan, and a
/// supplement handed to the task already doing its requirement.
@MainActor
enum RequirementWork {
    static func stage(of requirement: Requirement, requirements: RequirementStore, tasks: TaskStore) -> RequirementStage {
        RequirementStage.of(requirement, tasks: requirement.taskIDs.compactMap(tasks.task),
                            hasPlan: requirements.plan(of: requirement.id) != nil)
    }

    /// By code, title, any part, or who asked.
    static func matches(_ requirement: Requirement, _ query: String) -> Bool {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return true }
        let fields = [requirement.code, requirement.title, requirement.reporter?.name ?? ""]
            + RequirementBody.Field.allCases.map { requirement.body[$0] }
        return fields.contains { $0.localizedStandardContains(term) }
    }

    /// One task per title, or one named after the requirement when there are none, each
    /// linked to it with its words and plan in the note. A requirement that already has a
    /// task gets no second untitled one, so a double click never makes twins.
    @discardableResult
    static func makeTasks(_ titles: [String], for id: UUID, requirements: RequirementStore, tasks: TaskStore) -> [DevTask] {
        guard let requirement = requirements.requirement(id) else { return [] }
        if titles.isEmpty, requirement.taskIDs.contains(where: { tasks.task($0) != nil }) { return [] }
        if requirements.folder(of: id) == nil { requirements.saveNow() }
        let plan = requirements.plan(of: id) == nil ? nil : requirements.planURL(of: id)
        let names = titles.isEmpty ? [requirement.title.isEmpty ? requirement.code : requirement.title] : titles
        return names.compactMap { name in
            guard let task = tasks.add(title: name) else { return nil }
            let note = note(for: requirement, plan: plan, scope: titles.count > 1 ? name : nil)
            tasks.update(task.id) { current in
                var next = current
                next.note = note
                next.priority = requirement.priority
                return next
            }
            requirements.link(task: task.id, title: task.title, to: id, made: true)
            return tasks.task(task.id)
        }
    }

    /// The task's note: which requirement, where its plan is, the part this task does, and
    /// the requirement's words.
    static func note(for requirement: Requirement, plan: URL?, scope: String?) -> String {
        var head = ["需求 \(requirement.code)：\(requirement.title)"]
        if let plan { head.append("技术方案：`\(plan.path)`") }
        if let scope { head.append("本任务：\(scope)") }
        return ([head.joined(separator: "\n")] + [requirement.body.labeledText]).filter { !$0.isEmpty }
            .joined(separator: "\n\n")
    }

    /// The supplement as an issue on the task, a 需求补充 to deal with there. The supplement
    /// follows that task from then on. Returns the issue's number.
    @discardableResult
    static func handOver(_ supplementID: UUID, to taskID: UUID, requirements: RequirementStore, tasks: TaskStore) -> Int? {
        guard let supplement = requirements.requirement(supplementID), let task = tasks.task(taskID) else { return nil }
        let who = supplement.reporter.flatMap { $0.name.isEmpty ? nil : "，\($0.name)提出" } ?? ""
        let detail = ([supplement.body.labeledText, "来自需求 \(supplement.code)\(who)"]).filter { !$0.isEmpty }
            .joined(separator: "\n\n")
        let issue = TaskIssue(title: supplement.title, detail: detail, source: .request, createdAt: Date())
        guard let number = tasks.addIssue(issue, to: taskID) else { return nil }
        requirements.update(supplementID) { current in
            var next = current
            if !next.taskIDs.contains(taskID) { next.taskIDs.append(taskID) }
            next.status = .accepted
            return next.noting("记到开发任务「\(task.title)」的问题 \(number)", by: RequirementStore.me)
        }
        return number
    }
}
