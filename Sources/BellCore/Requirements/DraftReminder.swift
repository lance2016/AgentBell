import Foundation

/// What happens to a Feishu draft its reporter leaves alone. A day after it last changed,
/// the draft itself goes to them in a direct chat, once, so they can submit it there
/// without looking for the chat it came from. A week after it was made it is withdrawn,
/// and they are told.
public enum DraftReminder {
    /// Unchanged this long, and the reporter is reminded.
    public static let remindAfter: TimeInterval = 24 * 3600
    /// A draft this old is withdrawn.
    public static let lifetime: TimeInterval = 7 * 24 * 3600

    public static func withdrawsAt(_ requirement: Requirement) -> Date {
        requirement.createdAt.addingTimeInterval(lifetime)
    }

    public static func isExpired(_ requirement: Requirement, now: Date) -> Bool {
        requirement.status == .draft && now >= withdrawsAt(requirement)
    }

    /// Drafts whose reporter should be reminded now: not reminded yet, reachable in Feishu,
    /// and not about to be withdrawn instead.
    public static func due(_ requirements: [Requirement], now: Date) -> [Requirement] {
        requirements.filter { requirement in
            requirement.status == .draft && requirement.remindedAt == nil
                && requirement.reporter?.feishuOpenID?.isEmpty == false
                && now.timeIntervalSince(requirement.updatedAt) >= remindAfter
                && !isExpired(requirement, now: now)
        }
    }
}
