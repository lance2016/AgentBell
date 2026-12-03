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
        case .delivering: "交付"
        case .awaitingMerge: "等待合并"
        case .handlingReview: "处理评审"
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
    /// The first that holds, in this order: a review left to deal with comes before the
    /// MR, which waits on it. A closed MR is delivered again, from the branch at hand.
    public var stage: TaskStage {
        if status == .done { return .done }
        if reviews.contains(where: { !$0.isHandled }) { return .handlingReview }
        if let mergeRequest, mergeRequest.state != .closed {
            return mergeRequest.state == .merged ? .merged : .awaitingMerge
        }
        if !summary.isEmpty { return .delivering }
        if !sessions.isEmpty { return .developing }
        return .notStarted
    }

    /// What a session was started for, as the task recorded it: the summary it wrote,
    /// the review round or the issues it was handed. Nil for an ordinary session.
    public func purpose(ofSession id: String) -> String? {
        if summaryRun?.sessionID == id { return "写小结" }
        let rounds = reviews.filter { $0.sessionIDs.contains(id) }.map(\.number)
        if !rounds.isEmpty { return "处理第 " + rounds.map(String.init).joined(separator: "、") + " 轮评审" }
        let numbers = issues.filter { $0.sessionIDs.contains(id) }.map(\.number)
        if !numbers.isEmpty { return "处理问题 " + numbers.map { "#\($0)" }.joined(separator: " ") }
        return nil
    }

    /// Sessions linked after the summary was written, which it may not cover.
    public var sessionsAfterSummary: Int {
        guard let run = summaryRun, !summary.isEmpty else { return 0 }
        return sessions.count { $0.sessionID != nil && $0.sessionID != run.sessionID && $0.linkedAt > run.at }
    }
}
