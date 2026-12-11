import Foundation

/// 早报: one card for an admin's morning, sent in a direct chat on workdays at the start of
/// the working day, or when asked. Their meetings, the MRs waiting on their review, their
/// MRs still waiting on others, and what needs them on this Mac.
public enum MorningBrief {
    /// How long after the start of the day a missed brief is still sent, when the Mac was
    /// asleep or off at the time: a brief at three in the afternoon is no use.
    public static let catchUpMinutes = 4 * 60
    /// Most lines one list shows before saying how many more there are.
    static let listLimit = 8

    /// A part that could not be read says why, in place of its lines.
    public enum Part<Value: Sendable & Equatable>: Sendable, Equatable {
        case ready(Value)
        case failed(String)
    }

    public enum Meetings: Sendable, Equatable {
        case ready([FeishuCalendar.Meeting])
        /// The admin has not let the bot read their calendar yet.
        case notGranted
        case failed(String)
    }

    public struct Content: Sendable {
        public var meetings: Meetings
        /// MRs naming the admin as a reviewer that still wait on them.
        public var reviews: Part<[AssignedMergeRequest]>
        /// The admin's MRs, by the reviewers who owe them a review.
        public var owed: Part<[ReviewChase.Group]>
        public var live: [Session]
        /// Requirements in, not yet looked at.
        public var newRequirements: [Requirement]
        public var tasks: [DevTask]
        /// Task titles are the user's own writing: shown only when Settings allows it.
        public var showContent: Bool

        public init(meetings: Meetings, reviews: Part<[AssignedMergeRequest]>, owed: Part<[ReviewChase.Group]>,
                    live: [Session], newRequirements: [Requirement], tasks: [DevTask], showContent: Bool) {
            self.meetings = meetings
            self.reviews = reviews
            self.owed = owed
            self.live = live
            self.newRequirements = newRequirements
            self.tasks = tasks
            self.showContent = showContent
        }
    }

    /// Whether the automatic brief goes out now: a workday, from the start of the working
    /// day for `catchUpMinutes`, and not yet today. `sentOn` is `day(of:)` of the last one.
    public static func isDue(now: Date, schedule: WorkSchedule, isWorkday: Bool, sentOn: String?,
                             calendar: Calendar = .current) -> Bool {
        guard isWorkday, sentOn != day(of: now, calendar: calendar) else { return false }
        let parts = calendar.dateComponents([.hour, .minute], from: now)
        let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        return minute >= schedule.start && minute < schedule.start + catchUpMinutes
    }

    /// `2026-12-11`: which day a brief was sent on.
    public static func day(of date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    public static func card(_ content: Content, now: Date = Date(), calendar: Calendar = .current) -> FeishuCard {
        let blocks = [meetingsBlock(content.meetings, now: now, calendar: calendar),
                      reviewsBlock(content.reviews),
                      owedBlock(content.owed),
                      workBlock(content)]
        let canChase = if case .ready(let groups) = content.owed { groups.contains(where: \.canSend) } else { false }
        let waiting = content.live.contains { !$0.isEnded && ($0.state == .waiting || $0.state == .failed) }
        return FeishuCard(title: "早报 · \(FeishuCalendar.dayText(now, calendar: calendar))", tone: waiting ? .orange : .blue,
                          blocks: blocks, note: "工作日上班时自动发，也可以随时发「早报」",
                          buttons: canChase ? [.init(MenuCommand.chase.title, value: MenuCommand.chase.value)] : [])
    }

    // MARK: Parts

    private static func meetingsBlock(_ meetings: Meetings, now: Date, calendar: Calendar) -> String {
        switch meetings {
        case .ready(let list) where list.isEmpty:
            return "**今天的会**　没有"
        case .ready(let list):
            return "**今天的会**（\(list.count) 个）\n" + FeishuCalendar.cardLines(list, now: now, calendar: calendar)
        case .notGranted:
            return "**今天的会**　还没授权看你的日历：私聊发「今天的会」，按提示授权一次"
        case .failed(let reason):
            return "**今天的会**　没查到：\(RemoteReport.escape(reason))"
        }
    }

    private static func reviewsBlock(_ reviews: Part<[AssignedMergeRequest]>) -> String {
        switch reviews {
        case .failed(let reason):
            return "**待你审查**　没查到：\(RemoteReport.escape(reason))"
        case .ready(let list) where list.isEmpty:
            return "**待你审查**　没有"
        case .ready(let list):
            let lines = list.map { request in
                "[!\(request.iid) \(RemoteReport.escape(RemoteReport.clip(request.title, 40)))](\(request.url))"
                    + " · \(RemoteReport.escape(request.repositoryName)) · \(RemoteReport.escape(request.authorName.isEmpty ? request.authorUsername : request.authorName))"
            }
            return "**待你审查**（\(list.count) 个）\n" + limited(lines)
        }
    }

    private static func owedBlock(_ owed: Part<[ReviewChase.Group]>) -> String {
        switch owed {
        case .failed(let reason):
            return "**你的 MR**　没查到：\(RemoteReport.escape(reason))"
        case .ready(let groups) where groups.isEmpty:
            return "**你的 MR**　没有在等别人审的"
        case .ready(let groups):
            let lines = groups.map { group in
                "\(RemoteReport.escape(group.reviewer.displayName))："
                    + group.requests.map { "[!\($0.iid)](\($0.url))" }.joined(separator: "、")
            }
            return "**你的 MR 还在等**（\(groups.count) 人）\n" + limited(lines)
        }
    }

    /// Sessions that need the admin, then requirements to look at and tasks under way.
    private static func workBlock(_ content: Content) -> String {
        let open = content.live.filter { !$0.isEnded }
        let order: [RoundState] = [.waiting, .failed, .working, .background]
        let counts = order.compactMap { state -> String? in
            let matching = open.filter { $0.state == state }
            guard let sample = matching.first else { return nil }
            return "\(RemoteReport.dot(sample)) \(Copy.statusWord(sample)) \(matching.count)"
        }
        var lines = ["**会话**　" + (counts.isEmpty ? "没有要你处理或在跑的" : counts.joined(separator: "　"))]
        if !content.newRequirements.isEmpty {
            let titles = content.newRequirements.prefix(3).map { "\($0.code) \(RemoteReport.escape(RemoteReport.clip($0.title, 20)))" }
            let more = content.newRequirements.count > 3 ? " 等" : ""
            lines.append("**需求**　\(content.newRequirements.count) 个新需求等你看：\(titles.joined(separator: "、"))\(more)")
        }
        let active = content.tasks.filter { $0.status.isActive }
        if !active.isEmpty {
            if content.showContent {
                let titles = active.prefix(5).map { "· \(RemoteReport.escape(RemoteReport.clip($0.title, 30)))　\($0.stage.title)" }
                lines.append("**开发任务**（\(active.count) 个进行中）\n" + titles.joined(separator: "\n"))
            } else {
                lines.append("**开发任务**　\(active.count) 个进行中")
            }
        }
        return lines.joined(separator: "\n")
    }

    private static func limited(_ lines: [String]) -> String {
        let shown = lines.prefix(listLimit)
        let more = lines.count > listLimit ? ["还有 \(lines.count - listLimit) 个没列出"] : []
        return (shown + more).joined(separator: "\n")
    }
}
