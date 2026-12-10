import Foundation

/// What the person who asked for a requirement hears about it afterwards: a direct message
/// when it is taken on, finished or turned down, and their own list on request. The tasks
/// made from it show by their state and dates only: a task's title is the developer's own
/// writing and stays on this Mac.
public enum RequirementProgress {
    /// Most requirements one list shows.
    public static let listLimit = 10
    /// Finished or turned down longer ago than this, and it is left off the list.
    public static let closedShownFor: TimeInterval = 30 * 24 * 3600

    /// Whether going from `old` to `new` is worth a message. Drafts, withdrawing and going
    /// back to 待评估 are the reporter's own doing or nothing to tell.
    public static func isNews(from old: Requirement.Status, to new: Requirement.Status) -> Bool {
        old != new && [.accepted, .done, .rejected].contains(new)
    }

    /// The direct message after a change.
    public static func notice(_ requirement: Requirement, tasks: [DevTask], now: Date = Date()) -> FeishuCard {
        let (title, tone): (String, FeishuCard.Tone) = switch requirement.status {
        case .accepted: ("需求已接受", .blue)
        case .done: ("需求已完成", .green)
        case .rejected: ("需求暂时不做", .grey)
        default: ("需求有变化", .blue)
        }
        var lines = ["你提的 **\(requirement.code)** \(RequirementCards.escape(requirement.title))：\(requirement.status.title)"]
        if requirement.status == .rejected, !requirement.rejectReason.isEmpty {
            lines.append("原因：\(RequirementCards.escape(requirement.rejectReason))")
        }
        lines += taskLines(tasks, now: now)
        return FeishuCard(title: title, tone: tone, blocks: [lines.joined(separator: "\n")],
                          note: "发「我的需求」随时看你提过的需求做到哪了")
    }

    /// `我的需求`: open ones first, then those closed lately, newest first in each.
    public static func list(_ requirements: [Requirement], tasks: (UUID) -> DevTask?, now: Date = Date()) -> FeishuCard {
        let shown = requirements.filter { requirement in
            switch requirement.status {
            case .draft, .new, .accepted: true
            case .done, .rejected: now.timeIntervalSince(requirement.updatedAt) < closedShownFor
            case .withdrawn: false
            }
        }.sorted { left, right in
            let (leftOpen, rightOpen) = (left.status != .done && left.status != .rejected,
                                         right.status != .done && right.status != .rejected)
            return leftOpen != rightOpen ? leftOpen : left.number > right.number
        }
        guard !shown.isEmpty else {
            return FeishuCard(title: "我的需求", tone: .grey,
                              blocks: ["你最近没有提过需求，或者都已经处理完一个月以上了。发「提需求 …」提一个新的。"])
        }
        let blocks = shown.prefix(listLimit).map { requirement in
            var lines = ["**\(requirement.code)** \(RequirementCards.escape(requirement.title))　\(statusText(requirement))"]
            if requirement.status == .rejected, !requirement.rejectReason.isEmpty {
                lines.append("原因：\(RequirementCards.escape(requirement.rejectReason))")
            }
            lines += taskLines(requirement.taskIDs.compactMap(tasks), now: now)
            return lines.joined(separator: "\n")
        }
        let more = shown.count - blocks.count
        return FeishuCard(title: "我的需求", tone: .blue, blocks: Array(blocks),
                          note: more > 0 ? "还有 \(more) 条更早的没列出" : "只列出没处理完的，和一个月内处理完的")
    }

    /// One line per task: its state, then its dates still ahead or just past.
    static func taskLines(_ tasks: [DevTask], now: Date) -> [String] {
        tasks.enumerated().map { index, task in
            let name = tasks.count > 1 ? "开发任务 \(index + 1)" : "开发任务"
            let dates = task.milestones.sorted { $0.day < $1.day }.map { "\($0.name) \(day($0.day))（\($0.countdown(from: now))）" }
            return ([name + "：" + task.status.title] + dates).joined(separator: " · ")
        }
    }

    private static func statusText(_ requirement: Requirement) -> String {
        requirement.status == .draft ? "草稿，等你提交" : requirement.status.title
    }

    private static func day(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MM-dd"
        return formatter.string(from: date)
    }
}
