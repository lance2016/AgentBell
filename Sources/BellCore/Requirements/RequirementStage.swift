import Foundation

/// Where a requirement stands on its way, worked out from its status, kind, plan, sessions
/// and tasks, so it never has to be kept up to date by hand. The status says what was
/// decided; the stage says what happens next.
public enum RequirementStage: Sendable, Equatable {
    case draft
    /// In, waiting to be looked at.
    case triage
    /// Taken on, nobody started on the plan or the bug yet.
    case analysis
    /// A session is writing the plan or looking into the bug.
    case analyzing
    /// The plan or the findings are written, waiting for the user.
    case review
    /// The plan is settled; no task is open.
    case ready
    case building
    /// Every task over, at least one done: waiting to be called finished.
    case verifying
    /// A supplement merged into its requirement or handed to its task.
    case merged
    case done
    case rejected
    case withdrawn

    public static func of(_ requirement: Requirement, tasks: [DevTask], hasPlan: Bool) -> RequirementStage {
        switch requirement.status {
        case .draft: return .draft
        case .new: return .triage
        case .done: return .done
        case .rejected: return .rejected
        case .withdrawn: return .withdrawn
        case .accepted: break
        }
        // A supplement is accepted only by merging or handing it over; one that points
        // nowhere still waits for that.
        if requirement.kind == .supplement { return requirement.parentID == nil ? .triage : .merged }
        if requirement.waitsToBeClosed(given: tasks) { return .verifying }
        if tasks.contains(where: { !$0.status.isClosed }) { return .building }
        if requirement.kind == .feature, requirement.planDecision != nil { return .ready }
        if hasPlan { return .review }
        return requirement.sessions.isEmpty ? .analysis : .analyzing
    }

    public func title(for kind: Requirement.Kind) -> String {
        let bug = kind == .bug
        switch self {
        case .draft: return "草稿"
        case .triage: return "待评估"
        case .analysis: return bug ? "待排查" : "待出方案"
        case .analyzing: return bug ? "排查中" : "方案编写中"
        case .review: return bug ? "已有结论" : "方案待确认"
        case .ready: return "待开发"
        case .building: return bug ? "修复中" : "开发中"
        case .verifying: return "待验收"
        case .merged: return "已并入"
        case .done: return "已完成"
        case .rejected: return "不做"
        case .withdrawn: return "已撤回"
        }
    }

    /// Waiting on the user rather than on a session or a task.
    public var waitsForMe: Bool {
        [.triage, .analysis, .review, .ready, .verifying].contains(self)
    }

    /// The steps the flow bar shows for a kind.
    public static func steps(_ kind: Requirement.Kind) -> [String] {
        switch kind {
        case .feature: ["评估", "方案", "开发", "验收"]
        case .bug: ["评估", "排查", "修复", "验收"]
        case .supplement: ["评估", "并入"]
        }
    }

    /// The step it is on, `steps(kind).count` once finished; nil when it left the way,
    /// turned down or withdrawn.
    public func step(for kind: Requirement.Kind) -> Int? {
        switch self {
        case .draft, .triage: 0
        case .analysis, .analyzing, .review: 1
        case .ready, .building: 2
        case .merged: 1
        case .verifying: 3
        case .done: Self.steps(kind).count
        case .rejected, .withdrawn: nil
        }
    }
}

/// What the app reads out of `plan.md`.
public enum RequirementPlan {
    /// Most tasks one plan makes.
    public static let taskLimit = 10
    static let headings = ["拆分", "任务拆分"]

    /// The items under its `## 拆分` heading, one task each: list markers and checkboxes
    /// dropped, titles cut at 80 characters. Empty when it has no such heading.
    public static func tasks(in plan: String) -> [String] {
        var inSection = false
        var titles: [String] = []
        for line in plan.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("## ") || trimmed.hasPrefix("# ") {
                let heading = trimmed.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)
                inSection = headings.contains { heading.hasPrefix($0) }
                continue
            }
            guard inSection, line.first?.isWhitespace != true, let item = listItem(trimmed) else { continue }
            titles.append(item.count > TaskIssue.maxTitleLength ? String(item.prefix(TaskIssue.maxTitleLength)) + "…" : item)
        }
        return Array(titles.prefix(taskLimit))
    }

    /// `- 标题`, `* 标题`, `1. 标题` or `- [ ] 标题` without its marker; nil for other lines.
    static func listItem(_ line: String) -> String? {
        var rest: Substring
        if line.hasPrefix("- ") || line.hasPrefix("* ") {
            rest = line.dropFirst(2)
        } else if let dot = line.firstIndex(where: { $0 == "." || $0 == "、" }), !line[..<dot].isEmpty,
                  line[..<dot].allSatisfy(\.isNumber) {
            rest = line[line.index(after: dot)...]
        } else {
            return nil
        }
        rest = rest.drop { $0 == " " }
        for box in ["[ ] ", "[x] ", "[X] "] where rest.hasPrefix(box) { rest = rest.dropFirst(box.count) }
        let text = rest.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : text
    }
}
