import Foundation

/// How long 会议模式 lasts once started.
public enum MeetingLength: Sendable, CaseIterable, Equatable {
    case halfHour, hour, twoHours, untilEnded

    public var title: String {
        switch self {
        case .halfHour: "30 分钟"
        case .hour: "1 小时"
        case .twoHours: "2 小时"
        case .untilEnded: "直到手动结束"
        }
    }

    /// When the meeting ends by itself; `distantFuture` for one only you end.
    public func end(from now: Date) -> Date {
        switch self {
        case .halfHour: now.addingTimeInterval(30 * 60)
        case .hour: now.addingTimeInterval(60 * 60)
        case .twoHours: now.addingTimeInterval(2 * 60 * 60)
        case .untilEnded: .distantFuture
        }
    }
}

/// What 会议模式 keeps back, to show once the meeting ends: what is still true by then,
/// one notice each. A finished round is good news that fades anyway, so it is let go, and
/// so is a light reminder: drinking water an hour late is no reminder.
public struct HeldNotices: Sendable, Equatable {
    public private(set) var items: [Notice] = []

    public init() {}

    public mutating func apply(_ changes: Notices.Changes) {
        if changes.redactQueued { items = items.map { $0.redacted() } }
        items.removeAll { changes.withdraw.contains($0.id) }
        for notice in changes.post where notice.kind != .done && notice.kind != .lightReminder {
            items.removeAll { $0.id == notice.id }
            items.append(notice)
        }
    }

    /// Everything held, in the order it came; nothing is held afterwards.
    public mutating func release() -> [Notice] {
        defer { items = [] }
        return items
    }
}
