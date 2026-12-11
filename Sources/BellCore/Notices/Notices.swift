import CryptoKit
import Foundation

/// Which notifications the user wants (DESIGN.md §3.5, UI_DESIGN.md §5).
public struct NoticePrefs: Sendable, Equatable {
    public var waiting: Bool
    public var failed: Bool
    public var done: Bool
    /// Off: the title only, no prompt or reply. For screen sharing.
    public var showContent: Bool
    /// A finished round announces itself only when it ran longer than this.
    public var longRound: TimeInterval

    /// The lengths Settings offers; the first is the default.
    public static let longRoundChoices: [TimeInterval] = [30, 60, 3 * 60, 5 * 60]

    public init(waiting: Bool = true, failed: Bool = true, done: Bool = true, showContent: Bool = true,
                longRound: TimeInterval = longRoundChoices[0]) {
        self.waiting = waiting
        self.failed = failed
        self.done = done
        self.showContent = showContent
        self.longRound = longRound
    }
}

public struct Notice: Sendable, Equatable, Codable {
    public enum Kind: String, Sendable, Codable {
        case waiting, failed, done
        /// One the user set up, such as a daily reminder or a milestone: it stays until
        /// put away and can be put off (see the bubble behaviour in `BubbleQueue`).
        case reminder
        /// One of the user's own every so often, such as drinking water: no sound, no
        /// banner beside a bubble, and it fades once seen.
        case lightReminder
        /// News from someone, such as a colleague's report or an MR to review: worth a
        /// look, but no session is stuck on it.
        case message
    }

    public let session: String
    public let kind: Kind
    public let title: String
    public let subtitle: String?
    public let body: String?
    /// The time of day a reminder is for, "HH:mm". The bubble shows it on its screen in
    /// place of the body, which spells it out for the system notification.
    public let clock: String?
    /// A deliberately chosen non-sensitive headline, never the original task/chat text.
    public let privacyTitle: String

    public init(session: String, kind: Kind, title: String, subtitle: String? = nil, body: String? = nil,
                clock: String? = nil, privacyTitle: String? = nil) {
        self.session = session
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.body = body
        self.clock = clock
        self.privacyTitle = privacyTitle ?? kind.privateHeadline
    }

    /// One notification per session and kind: a newer one replaces the older.
    public var id: String { Self.id(session, kind) }
    /// A finished round is good news, not a call to act; a light reminder says nothing aloud.
    public var silent: Bool { kind == .done || kind == .lightReminder }

    public static func id(_ session: String, _ kind: Kind) -> String { "\(session).\(kind.rawValue)" }

    /// Preserve identity and actions; never expose headline input, subtitle, body or time.
    public func redacted() -> Self {
        Notice(session: session, kind: kind, title: privacyTitle, privacyTitle: privacyTitle)
    }
}

extension Notice.Kind {
    fileprivate var privateHeadline: String {
        switch self {
        case .waiting: "有会话等你确认"
        case .failed: "有工作出错"
        case .done: "有工作已完成"
        case .reminder, .lightReminder: "有一条提醒"
        case .message: "有一条新消息"
        }
    }
}

/// OS-notification metadata should not carry user-authored milestone names. The raw
/// deduplication key stays in the scheduler; transport needs only a stable discriminator.
public enum NoticeTransportKey {
    public static func opaque(_ key: String) -> String {
        SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// The bubble queue and system are separate routes. A system fallback remains
/// available even when a bubble is merely queued on another screen or behind a lead.
public enum NoticeRoute: Equatable, Sendable {
    case none, centerOnly, banner

    public static func system(for kind: Notice.Kind, available: Bool, bubblePresented: Bool,
                              centerAvailable: Bool) -> Self {
        guard available else { return .none }
        guard bubblePresented else { return .banner }
        switch kind {
        case .waiting, .failed, .reminder, .message: return centerAvailable ? .centerOnly : .none
        case .done, .lightReminder: return .none
        }
    }
}

/// Several banners at once say it once: one summary banner, and each notice kept only in
/// Notification Center, so it can still be opened or taken back on its own.
public enum BannerBatch {
    /// The routes with every banner moved to the center; nil when there is at most one.
    public static func coalesce(_ routes: [NoticeRoute], centerAvailable: Bool) -> [NoticeRoute]? {
        guard routes.filter({ $0 == .banner }).count > 1 else { return nil }
        return routes.map { $0 == .banner ? (centerAvailable ? .centerOnly : .none) : $0 }
    }

    /// "3 个会话等你"; "会议期间有 3 件事" once a meeting lets go of what it held.
    public static func title(count: Int, afterMeeting: Bool, sessionsOnly: Bool) -> String {
        if afterMeeting { return "会议期间有 \(count) 件事" }
        return sessionsOnly ? "\(count) 个会话等你" : "有 \(count) 条新通知"
    }

    /// The first few titles, one a line.
    public static func body(_ titles: [String]) -> String {
        let shown = titles.prefix(3).joined(separator: "\n")
        return titles.count > 3 ? shown + "\n…" : shown
    }
}

/// Where a bubble was actually accepted versus presented on the active display.
public struct BubbleOffer: Equatable, Sendable {
    public let accepted: Set<String>
    public let presented: Set<String>

    public init(accepted: Set<String> = [], presented: Set<String> = []) {
        self.accepted = accepted
        self.presented = presented
    }
}

/// Decides what to post and what to take back when sessions change.
public enum Notices {
    /// Shorter rounds you most likely watched finish.

    public struct Changes: Equatable, Sendable {
        public var post: [Notice] = []
        /// Ids of notifications no longer true, such as a question already answered.
        public var withdraw: [String] = []
        /// Scrub content that was already visible when the privacy switch was turned off.
        public var redactQueued = false

        public init(post: [Notice] = [], withdraw: [String] = [], redactQueued: Bool = false) {
            self.post = post
            self.withdraw = withdraw
            self.redactQueued = redactQueued
        }
    }

    public static func changes(from old: [String: Session], to new: [String: Session], prefs: NoticePrefs) -> Changes {
        var changes = Changes()
        // A question answered, or a failure the session has moved on from, is no longer true.
        for (id, before) in old {
            let kind: Notice.Kind
            switch before.state {
            case .waiting: kind = .waiting
            case .failed: kind = .failed
            default: continue
            }
            if new[id]?.state != before.state { changes.withdraw.append(Notice.id(id, kind)) }
        }
        for (id, session) in new {
            let before = old[id]
            // A new question while still waiting replaces the old one.
            let changed = before?.state != session.state || (session.state == .waiting && before?.detail != session.detail)
            // 标为未读 brings back a round that finished a while ago: nothing new to say.
            let markedUnseen = before?.state == .idle && session.state == .completed
            if changed, !markedUnseen, let notice = notice(for: session, prefs: prefs) {
                changes.post.append(notice)
            }
        }
        changes.post.sort { $0.id < $1.id }
        changes.withdraw.sort()
        return changes
    }

    static func notice(for session: Session, prefs: NoticePrefs) -> Notice? {
        let kind: Notice.Kind
        let headline: String
        switch session.state {
        case .waiting where prefs.waiting:
            kind = .waiting
            headline = "等你确认"
        case .failed where prefs.failed:
            kind = .failed
            headline = "出错了"
        case .completed where prefs.done:
            guard let start = session.roundStartedAt else { return nil }
            let length = session.stateSince.timeIntervalSince(start)
            guard length > prefs.longRound else { return nil }
            kind = .done
            headline = "这一轮做完了 · \(Copy.roundLength(length))"
        default:
            return nil
        }
        let title = "\(session.project.name) \(headline)"
        let notice = Notice(session: session.id, kind: kind, title: title, subtitle: session.title,
                            body: session.detail, privacyTitle: title)
        return prefs.showContent ? notice : notice.redacted()
    }
}
