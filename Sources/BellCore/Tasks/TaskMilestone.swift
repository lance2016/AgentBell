import Foundation

/// A date a task has to meet, such as 提测 or 上线: a name and a day, nothing more. Kept in
/// `task.md`, so it can be written there by hand as `- 提测：2026-12-05`.
public struct TaskMilestone: Sendable, Equatable, Hashable {
    /// Offered when adding one; any other name can be typed.
    public static let presets = ["开发完成", "联调", "提测", "上线"]

    public var name: String
    /// `yyyy-MM-dd`: a calendar day, not an instant, so it stays the same day when the
    /// time zone changes.
    var dayText: String

    public init(name: String, day: Date) {
        self.name = name
        dayText = Self.dayFormatter.string(from: day)
    }

    /// Midnight of the day in the current time zone.
    public var day: Date {
        get { Self.dayFormatter.date(from: dayText) ?? Date(timeIntervalSince1970: 0) }
        set { dayText = Self.dayFormatter.string(from: newValue) }
    }

    /// Whole days from `now`'s day to this one: 1 is tomorrow, 0 today, -2 two days ago.
    public func daysLeft(from now: Date, calendar: Calendar = .current) -> Int {
        calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: day)).day ?? 0
    }

    /// "还有 3 天", "明天", "今天", "已过 2 天".
    public func countdown(from now: Date, calendar: Calendar = .current) -> String {
        switch daysLeft(from: now, calendar: calendar) {
        case 0: "今天"
        case 1: "明天"
        case let days where days > 1: "还有 \(days) 天"
        case let days: "已过 \(-days) 天"
        }
    }

    // MARK: - In task.md

    /// `- 提测：2026-12-05`.
    var line: String { "- \(name)：\(dayText)" }

    /// A list item `name：yyyy-MM-dd`, with a full-width or plain colon; the name may be
    /// empty. Nil for anything else.
    static func parse(_ line: String) -> TaskMilestone? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") else { return nil }
        let item = trimmed.dropFirst(2)
        guard let colon = item.lastIndex(where: { $0 == "：" || $0 == ":" }) else { return nil }
        let name = item[..<colon].trimmingCharacters(in: .whitespaces)
        let date = item[item.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        guard let day = dayFormatter.date(from: date) else { return nil }
        return TaskMilestone(name: name, day: day)
    }

    static var dayFormatter: DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.isLenient = false
        return formatter
    }
}

extension DevTask {
    /// What the list shows for a task still active: the nearest milestone still ahead, or
    /// when all have passed, the last one, overdue.
    public func headlineMilestone(now: Date, calendar: Calendar = .current) -> TaskMilestone? {
        guard status.isActive, !milestones.isEmpty else { return nil }
        let sorted = milestones.sorted { $0.day < $1.day }
        return sorted.first { $0.daysLeft(from: now, calendar: calendar) >= 0 } ?? sorted.last
    }

    /// Whole days from `now`'s day to the deadline, as `TaskMilestone.daysLeft` counts
    /// them. Nil without a deadline.
    public func daysToDeadline(from now: Date, calendar: Calendar = .current) -> Int? {
        deadline.map { TaskMilestone(name: "", day: $0).daysLeft(from: now, calendar: calendar) }
    }

    /// The deadline as the list and the detail both say it: "已逾期 2 天", "今天截止",
    /// "明天截止", "3 天后截止", else the day, such as "12月5日截止". Due from the day it
    /// falls on, near up to three days before. Nil without a deadline or once not active.
    public func deadlineLabel(from now: Date, calendar: Calendar = .current) -> DeadlineLabel? {
        guard status.isActive, let deadline, let days = daysToDeadline(from: now, calendar: calendar) else { return nil }
        switch days {
        case ..<0: return DeadlineLabel(text: "已逾期 \(-days) 天", urgency: .due)
        case 0: return DeadlineLabel(text: "今天截止", urgency: .due)
        case 1: return DeadlineLabel(text: "明天截止", urgency: .near)
        case 2...3: return DeadlineLabel(text: "\(days) 天后截止", urgency: .near)
        default:
            let parts = calendar.dateComponents([.month, .day], from: deadline)
            return DeadlineLabel(text: "\(parts.month ?? 0)月\(parts.day ?? 0)日截止", urgency: .calm)
        }
    }
}

/// A task's deadline in words, and how loud to say it.
public struct DeadlineLabel: Sendable, Equatable {
    public enum Urgency: Sendable, Equatable {
        case calm, near, due
    }

    public let text: String
    public let urgency: Urgency
}

/// Which milestone reminders are due: one the day before and one on the day, from 9 in
/// the morning, for tasks not done yet. Each has a key, so it goes out once.
public enum MilestoneReminder {
    public struct Due: Sendable, Equatable {
        public let key: String
        public let taskID: UUID
        public let title: String
        public let body: String
    }

    /// The hour reminders start going out.
    static let firstHour = 9

    public static func due(tasks: [DevTask], now: Date, sent: Set<String>,
                           calendar: Calendar = .current) -> [Due] {
        guard calendar.component(.hour, from: now) >= firstHour else { return [] }
        var due: [Due] = []
        for task in tasks where task.status.isActive {
            for milestone in task.milestones {
                let days = milestone.daysLeft(from: now, calendar: calendar)
                guard days == 0 || days == 1 else { continue }
                let key = key(task: task.id, milestone: milestone, days: days)
                guard !sent.contains(key) else { continue }
                let name = task.title.isEmpty ? "未命名任务" : task.title
                due.append(Due(key: key, taskID: task.id,
                               title: days == 0 ? "今天\(milestone.name)" : "明天\(milestone.name)",
                               body: name))
            }
        }
        return due
    }

    /// The day the reminder is about is in the key: a milestone moved to a new date
    /// reminds again.
    static func key(task: UUID, milestone: TaskMilestone, days: Int) -> String {
        "\(task.uuidString)|\(milestone.name)|\(milestone.dayText)|\(days)"
    }

    /// Keys of reminders whose day is more than a few days back: they cannot come due again.
    public static func stale(_ keys: Set<String>, now: Date, calendar: Calendar = .current) -> Set<String> {
        let formatter = TaskMilestone.dayFormatter
        let cutoff = calendar.date(byAdding: .day, value: -3, to: calendar.startOfDay(for: now)) ?? now
        return keys.filter { key in
            // The name may hold `|` or be empty: the day is second from the end.
            let parts = key.split(separator: "|", omittingEmptySubsequences: false)
            guard parts.count >= 4, let day = formatter.date(from: String(parts[parts.count - 2])) else { return true }
            return day < cutoff
        }
    }
}
