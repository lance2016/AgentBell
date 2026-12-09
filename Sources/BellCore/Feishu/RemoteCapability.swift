import Foundation

/// What a person may ask the bot for. Each is granted on its own; a feature also has to be
/// switched on where it has a switch (闲聊 in Settings).
public enum RemoteCapability: String, CaseIterable, Codable, Sendable, Comparable {
    /// `/agent list`, `status`, `sessions`, `session`, and replies to session notices.
    case sessions
    /// An MR link or `/agent review`: checks code out on this Mac and runs Claude.
    case review
    /// Plain text answered by the configured model.
    case chat
    /// `提需求 …` and replies to requirement drafts.
    case requirements

    public var title: String {
        switch self {
        case .sessions: "查看会话"
        case .review: "审查代码"
        case .chat: "闲聊"
        case .requirements: "提需求"
        }
    }

    /// What granting it lets the person do, in Settings.
    public var note: String {
        switch self {
        case .sessions: "查看这台 Mac 上的会话和任务状态，收会话提醒"
        case .review: "发 MR 链接，在这台 Mac 上检出代码并调用 Claude 审查"
        case .chat: "普通的话交给闲聊模型回答"
        case .requirements: "发「提需求 …」或用表单，整理成需求草稿，提交后进麦麦"
        }
    }

    /// Before permissions existed, everyone on the list could do these.
    public static let legacy: Set<RemoteCapability> = [.sessions, .review, .chat]

    public static func < (left: RemoteCapability, right: RemoteCapability) -> Bool {
        allCases.firstIndex(of: left)! < allCases.firstIndex(of: right)!
    }

    /// `查看会话 · 闲聊`, in a steady order.
    public static func summary(_ capabilities: Set<RemoteCapability>) -> String {
        capabilities.sorted().map(\.title).joined(separator: " · ")
    }
}

/// A ready-made set of permissions to start from when adding someone; they are tuned after.
/// Only the set is stored, never the role, so changing a role later changes nobody.
public enum RemoteRole: String, CaseIterable, Sendable, Identifiable {
    case developer
    case tester
    case chatOnly

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .developer: "开发"
        case .tester: "测试和产品"
        case .chatOnly: "只闲聊"
        }
    }

    public var capabilities: Set<RemoteCapability> {
        switch self {
        case .developer: Set(RemoteCapability.allCases)
        case .tester: [.requirements, .chat]
        case .chatOnly: [.chat]
        }
    }

    /// The role whose set this is exactly, if any.
    public static func matching(_ capabilities: Set<RemoteCapability>) -> RemoteRole? {
        allCases.first { $0.capabilities == capabilities }
    }

    /// What a new person starts with: nothing until a role is picked.
    public static let initial: Set<RemoteCapability> = []
}
