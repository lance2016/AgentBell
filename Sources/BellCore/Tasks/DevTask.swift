import Foundation

/// A piece of development work, kept so it can be picked up again: what it is, what to
/// do next, and the sessions (directory, branch, session) it is spread over.
public struct DevTask: Sendable, Equatable, Identifiable {
    public enum Status: String, Sendable, Codable, CaseIterable {
        case todo, inProgress, paused, done, cancelled

        public var title: String {
            switch self {
            case .todo: "待开始"
            case .inProgress: "进行中"
            case .paused: "已搁置"
            case .done: "已完成"
            case .cancelled: "已取消"
            }
        }

        /// Still being worked toward: its deadline and milestones are reminded.
        public var isActive: Bool { self == .todo || self == .inProgress }

        /// Over, finished or given up: no MR is checked and no review report matched for
        /// it. A paused task is neither active nor closed.
        public var isClosed: Bool { self == .done || self == .cancelled }
    }

    /// How soon a task should be done: P0 first. New tasks are P2.
    public enum Priority: String, Sendable, Codable, CaseIterable, Comparable {
        case p0 = "P0", p1 = "P1", p2 = "P2", p3 = "P3"

        public var title: String { rawValue }

        public static func < (left: Priority, right: Priority) -> Bool {
            allCases.firstIndex(of: left)! < allCases.firstIndex(of: right)!
        }
    }

    public let id: UUID
    public var title: String
    public var note: String
    public var nextStep: String
    public var status: Status
    public var priority: Priority
    /// The day the task has to be done by: midnight of that day in the current time zone.
    /// Nil when none is set.
    public var deadline: Date?
    /// Dates to meet, such as 提测, in the order written. Optional.
    public var milestones: [TaskMilestone]
    /// SQL, commands and the like kept for reference, in the order written. `memos.md`.
    public var memos: [TaskMemo]
    /// Every session ever linked, in the order they were linked. Kept even after a later
    /// session in the same directory, so the task remembers all the work done for it.
    public private(set) var sessions: [TaskWorkspace]
    /// In the order they were recorded.
    public private(set) var issues: [TaskIssue]
    /// Review reports hung on the task, a round each, in the order received.
    public internal(set) var reviews: [TaskReview]
    /// What each repository delivers: its summary and its MR, in the order first made.
    /// None for a repository with nothing written yet.
    public internal(set) var deliveries: [TaskDelivery]
    public let createdAt: Date
    /// The last change made in the app; the creation time until then.
    public var updatedAt: Date
    /// What that change was, such as 修改了说明 (`changeSummary`). Nil until one is made.
    public var lastChange: String?

    public init(
        id: UUID = UUID(),
        title: String,
        note: String = "",
        nextStep: String = "",
        status: Status = .todo,
        priority: Priority = .p2,
        deadline: Date? = nil,
        milestones: [TaskMilestone] = [],
        memos: [TaskMemo] = [],
        sessions: [TaskWorkspace] = [],
        issues: [TaskIssue] = [],
        reviews: [TaskReview] = [],
        deliveries: [TaskDelivery] = [],
        createdAt: Date,
        updatedAt: Date? = nil,
        lastChange: String? = nil
    ) {
        self.id = id
        self.title = title
        self.note = note
        self.nextStep = nextStep
        self.status = status
        self.priority = priority
        self.deadline = deadline
        self.milestones = milestones
        self.memos = memos
        self.sessions = sessions
        self.issues = issues
        self.reviews = reviews
        self.deliveries = deliveries.filter { !$0.isEmpty }
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
        self.lastChange = lastChange
    }

    /// What an edit changed, in a few words for 最近更新; the first that differs, in the
    /// order people look at a task. Nil when nothing did.
    public static func changeSummary(from old: DevTask, to new: DevTask) -> String? {
        if old.status != new.status { return "标为\(new.status.title)" }
        if old.priority != new.priority { return "改为 \(new.priority.title)" }
        if old.deadline != new.deadline { return new.deadline == nil ? "去掉了截止日期" : "修改了截止日期" }
        if old.title != new.title { return "修改了标题" }
        if old.nextStep != new.nextStep { return "修改了下一步" }
        if old.note != new.note { return "修改了说明" }
        if old.memos != new.memos { return "修改了备忘" }
        if old.milestones != new.milestones { return "修改了时间节点" }
        if new.sessions.count < old.sessions.count { return "移除了会话" }
        if new.issues.count > old.issues.count { return "记了问题" }
        if old.issues != new.issues { return "更新了问题" }
        if old.reviews != new.reviews { return "更新了评审" }
        if old.summaries != new.summaries { return "更新了小结" }
        if old.mergeRequests != new.mergeRequests {
            return new.mergeRequests.count < old.mergeRequests.count ? "解除了 MR 关联" : "提交了 MR"
        }
        if new.sessions.count > old.sessions.count { return "关联了会话" }
        if old.sessions != new.sessions { return "更新了工作区" }
        return nil
    }

    /// Each repository's delivery without its MR, to tell a summary change from an MR
    /// change.
    private var summaries: [String: TaskDelivery] {
        var result: [String: TaskDelivery] = [:]
        for delivery in deliveries {
            var summary = delivery
            summary.mergeRequest = nil
            if !summary.isEmpty { result[delivery.repository] = summary }
        }
        return result
    }

    // MARK: - Issues

    public var openIssues: [TaskIssue] { issues.filter { $0.status == .open } }

    /// The number the next issue gets.
    public var nextIssueNumber: Int { (issues.map(\.number).max() ?? 0) + 1 }

    /// Numbered after the others. A task paused, done or cancelled with something new to
    /// deal with is in progress again.
    public func addingIssue(_ issue: TaskIssue) -> DevTask {
        var added = issue
        added.number = nextIssueNumber
        var copy = self
        copy.issues.append(added)
        return copy.reopened(for: added)
    }

    public func updatingIssue(_ number: Int, _ change: (TaskIssue) -> TaskIssue) -> DevTask {
        guard let index = issues.firstIndex(where: { $0.number == number }) else { return self }
        var copy = self
        var changed = change(issues[index])
        changed.number = number
        copy.issues[index] = changed
        return copy.reopened(for: changed)
    }

    public func removingIssue(_ number: Int) -> DevTask {
        var copy = self
        copy.issues.removeAll { $0.number == number }
        return copy
    }

    private func reopened(for issue: TaskIssue) -> DevTask {
        guard !status.isActive, issue.status == .open else { return self }
        var copy = self
        copy.status = .inProgress
        return copy
    }

    // MARK: - Memos

    public func adding(_ memo: TaskMemo) -> DevTask {
        var copy = self
        copy.memos.append(memo)
        return copy
    }

    public func updatingMemo(at index: Int, _ change: (TaskMemo) -> TaskMemo) -> DevTask {
        guard memos.indices.contains(index) else { return self }
        var copy = self
        copy.memos[index] = change(memos[index])
        return copy
    }

    public func removingMemo(at index: Int) -> DevTask {
        guard memos.indices.contains(index) else { return self }
        var copy = self
        copy.memos.remove(at: index)
        return copy
    }

    // MARK: - Sessions

    /// One per directory, with the latest session there, so resuming picks up the latest.
    /// In the order each directory was first linked.
    public var workspaces: [TaskWorkspace] {
        var latest: [String: TaskWorkspace] = [:]
        var order: [String] = []
        for session in sessions {
            if latest[session.cwd] == nil { order.append(session.cwd) }
            if latest[session.cwd] == nil || session.sessionID != nil { latest[session.cwd] = session }
        }
        return order.compactMap { latest[$0] }
    }

    /// Each directory worked in once (`TaskWorkspace.workDirectory`), the one linked most
    /// recently first: where the work is delivered from.
    public var recentDirectories: [String] {
        var latest: [String: (at: Date, index: Int)] = [:]
        for (index, session) in sessions.enumerated() {
            if let current = latest[session.workDirectory], session.linkedAt < current.at { continue }
            latest[session.workDirectory] = (session.linkedAt, index)
        }
        return latest.sorted { ($0.value.at, $0.value.index) > ($1.value.at, $1.value.index) }.map(\.key)
    }

    /// The sessions before the latest one in a directory, newest first.
    public func earlierSessions(in cwd: String) -> [TaskWorkspace] {
        Array(sessions.filter { $0.cwd == cwd && $0.sessionID != nil }.dropLast().reversed())
    }

    /// Adds the session; linking a session already here only refreshes what it records.
    /// A directory with no session is added once. A session means work has started, so a
    /// task still 待开始 becomes 进行中; one the user paused or closed keeps its status.
    public func linking(_ workspace: TaskWorkspace) -> DevTask {
        var copy = self
        if workspace.sessionID != nil, copy.status == .todo { copy.status = .inProgress }
        let same: (TaskWorkspace) -> Bool = workspace.sessionID == nil
            ? { $0.sessionID == nil && $0.cwd == workspace.cwd }
            : { $0.sessionID == workspace.sessionID }
        if let index = copy.sessions.firstIndex(where: same) {
            copy.sessions[index] = workspace
        } else {
            copy.sessions.append(workspace)
        }
        return copy.namingUnnamedDelivery(workspace.projectName)
    }

    /// Keeps up with the session's checkout (`Session.checkout`) when its agent moved the
    /// work into another worktree, so the branch is read and delivered there. The rest of
    /// what was recorded when it was linked stays.
    public func following(_ session: Session) -> DevTask {
        var copy = self
        copy.sessions = sessions.map { $0.sessionID == session.id ? $0.following(session) : $0 }
        return copy
    }

    /// Sets the folder the workspace's work is in by hand, or with nil goes back to following
    /// its session (`TaskWorkspace.pinnedCheckout`).
    public func pinning(_ folder: String?, for workspace: TaskWorkspace) -> DevTask {
        var copy = self
        copy.sessions = sessions.map {
            $0.sessionID == workspace.sessionID && $0.cwd == workspace.cwd ? $0.pinning(folder) : $0
        }
        return copy
    }

    /// Removes the directory with every session linked in it.
    public func unlinking(workspace cwd: String) -> DevTask {
        let ids = sessions.filter { $0.cwd == cwd }.compactMap(\.sessionID)
        var copy = ids.reduce(self) { $0.unlinking(sessionID: $1) }
        copy.sessions.removeAll { $0.cwd == cwd }
        return copy
    }

    /// Takes one session off the task, as if it had never been linked: its directory
    /// goes with it when nothing else was linked there, and no issue or review names it.
    public func unlinking(sessionID: String) -> DevTask {
        var copy = self
        copy.sessions.removeAll { $0.sessionID == sessionID }
        copy.issues = issues.map { $0.forgetting(session: sessionID) }
        copy.reviews = reviews.map { $0.forgetting(session: sessionID) }
        return copy
    }

    /// Nothing worked on yet: no session, issue, review or delivery. Throwing it away loses
    /// only what was typed into it. A folder picked for it is not work.
    public var isUntouched: Bool {
        sessions.allSatisfy { $0.sessionID == nil } && issues.isEmpty && reviews.isEmpty && deliveries.isEmpty
    }

    public func contains(sessionID: String) -> Bool {
        sessions.contains { $0.sessionID == sessionID }
    }

    /// By task name, project, branch, or anything written in the task or its issues.
    public func matches(_ query: String) -> Bool {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return true }
        let fields = [title, nextStep, note] + deliveries.map(\.summary) + memos.flatMap { [$0.title, $0.body] } + reviews.flatMap { [$0.title, $0.disposition] } + sessions.flatMap { [$0.projectName, $0.branch].compactMap { $0 } }
        return fields.contains { $0.localizedStandardContains(term) } || matchingIssue(query) != nil
    }

    /// The first issue the search finds, to say why a task matched.
    public func matchingIssue(_ query: String) -> TaskIssue? {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return nil }
        return issues.first { $0.matches(term) }
    }

    /// Work in progress first, then to do, paused, done and cancelled. Within each, the
    /// higher priority first, then the nearer deadline (none last), then the newest. Editing
    /// the text never moves a task, so the list stays put while you type.
    public static func listOrder(_ tasks: [DevTask]) -> [DevTask] {
        tasks.sorted {
            let (left, right) = (rank($0.status), rank($1.status))
            if left != right { return left < right }
            if $0.priority != $1.priority { return $0.priority < $1.priority }
            if $0.deadline != $1.deadline { return ($0.deadline ?? .distantFuture) < ($1.deadline ?? .distantFuture) }
            return $0.createdAt > $1.createdAt
        }
    }

    private static func rank(_ status: Status) -> Int {
        switch status {
        case .inProgress: 0
        case .todo: 1
        case .paused: 2
        case .done: 3
        case .cancelled: 4
        }
    }
}

/// Where part of a task lives, as it stood when a session was linked. Kept on its own,
/// so it outlives the session list, which forgets closed sessions after a day. A task
/// made for a project, before any session, has a directory with no session.
public struct TaskWorkspace: Sendable, Equatable, Codable, Identifiable {
    public var id: String { cwd }
    /// The repository root; for a linked worktree, the main repository.
    public let projectRoot: String
    /// Where the session was launched: it resumes here.
    public let cwd: String
    /// The worktree the session moved its work to (`Session.checkout`); nil while it
    /// works where it was launched.
    public private(set) var checkout: String?
    /// Picked by hand when the session's move was not followed; wins over `checkout` until
    /// cleared. May be the launch folder itself.
    public private(set) var pinnedCheckout: String?
    public private(set) var branch: String?
    public let sessionID: String?
    public let linkedAt: Date

    public init(session: Session, at date: Date) {
        projectRoot = session.project.root
        cwd = session.cwd
        checkout = session.checkout
        branch = session.project.branch
        sessionID = session.id
        linkedAt = date
    }

    /// A session started by AgentBell, linked before Claude lists it.
    public init(sessionID: String, directory: String, project: ProjectInfo, at date: Date) {
        projectRoot = project.root
        cwd = directory
        branch = project.branch
        self.sessionID = sessionID
        linkedAt = date
    }

    /// A directory with no session yet.
    public init(directory: String, project: ProjectInfo, at date: Date) {
        projectRoot = project.root
        cwd = directory
        branch = project.branch
        sessionID = nil
        linkedAt = date
    }

    public var projectName: String { (projectRoot as NSString).lastPathComponent }

    /// Where the work is: its branch is read, committed, pushed and sent from here.
    public var workDirectory: String { pinnedCheckout ?? checkout ?? cwd }

    func pinning(_ folder: String?) -> TaskWorkspace {
        var copy = self
        copy.pinnedCheckout = folder
        return copy
    }

    /// Only a move changes it: the branch is the moved-to checkout's.
    func following(_ session: Session) -> TaskWorkspace {
        guard session.checkout != checkout else { return self }
        var copy = self
        copy.checkout = session.checkout
        copy.branch = session.project.branch
        return copy
    }

    /// Works from any terminal: it goes to the directory first. Nil without a session.
    public var resumeCommand: String? {
        sessionID.map { Session.resumeInDirectoryCommand(id: $0, cwd: cwd) }
    }
}
