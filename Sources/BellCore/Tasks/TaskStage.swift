import Foundation

/// Where a task's work stands, worked out each time from what the task records and
/// never stored. The detail leads with it: what to do now, and which tab it opens on.
public enum TaskStage: Sendable, Equatable, CaseIterable {
    case notStarted
    case developing
    case delivering
    case awaitingMerge
    case handlingReview
    case merged
    case done

    public var title: String {
        switch self {
        case .notStarted: "待开始"
        case .developing: "开发中"
        case .delivering: "待提交"
        case .awaitingMerge: "等待合并"
        case .handlingReview: "处理审查"
        case .merged: "MR 已合并"
        case .done: "已完成"
        }
    }

    /// The tab the detail opens on: the one about what this stage is doing.
    public var detailTab: TaskDetailTab {
        switch self {
        case .notStarted, .developing: .sessions
        case .delivering, .awaitingMerge, .handlingReview, .merged, .done: .delivery
        }
    }

    /// Whether the summary starts unfolded in 交付: while it is being written into an MR,
    /// and when the task is done and it is what is left to read. Elsewhere the reviews
    /// under it matter more.
    public var opensSummary: Bool {
        self == .delivering || self == .done
    }
}

/// The tabs of a task's detail, in the order they show.
public enum TaskDetailTab: Sendable, Hashable, CaseIterable {
    /// Sessions and their working directories.
    case sessions
    case issues
    /// The summary, the MR it went into and the review rounds.
    case delivery
    /// The memos and milestones.
    case reference
}

extension DevTask {
    /// A closed task, done or cancelled, is `.done`; a paused one keeps the stage its work
    /// reached. Otherwise the first that holds, in this order: a review left to deal with
    /// comes before the MR, which waits on it. A closed MR is delivered again, from the branch at hand.
    /// Over several repositories, the one furthest behind: the MRs are merged together.
    public var stage: TaskStage {
        if status.isClosed { return .done }
        if reviews.contains(where: { !$0.isHandled }) { return .handlingReview }
        // A repository left with nothing in it, its sessions taken off and its summary
        // deleted, holds nothing up.
        let stages = repositories.map(stage(of:)).filter { $0 != .notStarted }
        return stages.min { Self.progress($0) < Self.progress($1) } ?? .notStarted
    }

    /// Where the work in one repository stands, as `stage` says for the whole task.
    public func stage(of repository: String) -> TaskStage {
        if status.isClosed { return .done }
        if reviews(in: repository).contains(where: { !$0.isHandled }) { return .handlingReview }
        let delivery = delivery(repository)
        if let mergeRequest = delivery.mergeRequest, mergeRequest.state != .closed {
            return mergeRequest.state == .merged ? .merged : .awaitingMerge
        }
        if !delivery.summary.isEmpty { return .delivering }
        if sessions.contains(where: { $0.projectName == repository }) { return .developing }
        return .notStarted
    }

    /// How far along a stage is, to find the repository furthest behind.
    private static func progress(_ stage: TaskStage) -> Int {
        switch stage {
        case .notStarted: 0
        case .developing: 1
        case .delivering: 2
        case .handlingReview: 3
        case .awaitingMerge: 4
        case .merged: 5
        case .done: 6
        }
    }

    /// What a session was started for, as the task recorded it: the summary it wrote,
    /// the review round or the issues it was handed. Nil for an ordinary session.
    public func purpose(ofSession id: String) -> String? {
        if let delivery = deliveries.first(where: { $0.summaryRun?.sessionID == id }) {
            return spansRepositories ? "写 \(delivery.repository) 的小结" : "写小结"
        }
        let rounds = reviews.filter { $0.sessionIDs.contains(id) }.map(\.number)
        if !rounds.isEmpty { return "处理第 " + rounds.map(String.init).joined(separator: "、") + " 轮审查" }
        let numbers = issues.filter { $0.sessionIDs.contains(id) }.map(\.number)
        if !numbers.isEmpty { return "处理问题 " + numbers.map { "#\($0)" }.joined(separator: " ") }
        return nil
    }

    /// Sessions in the repository linked after its summary was written, which it may not
    /// cover.
    public func sessionsAfterSummary(in repository: String) -> Int {
        let delivery = delivery(repository)
        guard let run = delivery.summaryRun, !delivery.summary.isEmpty else { return 0 }
        return sessions.count {
            $0.projectName == repository && $0.sessionID != nil && $0.sessionID != run.sessionID && $0.linkedAt > run.at
        }
    }
}
