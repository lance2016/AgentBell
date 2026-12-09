import Foundation

/// Decides, for each incoming remote message, whether AgentBell acts on it. Everything a
/// channel delivers passes here first: a repeat, a stranger, a group message that does
/// not mention the bot, or a flood never reaches a handler.
public struct RemoteGate: Sendable {
    public enum Verdict: String, Equatable, Sendable {
        case accept
        /// Seen already: a redelivery or a reconnect replaying it.
        case duplicate
        /// From someone not on the allowlist.
        case notAllowed
        /// A group message that does not mention the bot.
        case notMentioned
        /// A type AgentBell cannot read, such as an image or a file.
        case unsupported
        /// More than `rateLimit` messages from one sender inside `ratePeriod`.
        case rateLimited
        /// Sent longer than `maxAge` ago: Feishu redelivered it late, after a reconnect.
        /// An old command is never run.
        case stale
    }

    /// Who may use the channel, by sender id. Empty means nobody: the user adds people.
    public var allowed: Set<String>
    public let rateLimit: Int
    public let ratePeriod: TimeInterval
    public let maxAge: TimeInterval
    private let memory: Int
    private var seen: [String] = []
    private var seenSet: Set<String> = []
    private var recent: [String: [Date]] = [:]

    public init(allowed: Set<String>, rateLimit: Int = 10, ratePeriod: TimeInterval = 60, maxAge: TimeInterval = 120,
                memory: Int = 1000) {
        self.allowed = allowed
        self.rateLimit = rateLimit
        self.ratePeriod = ratePeriod
        self.maxAge = maxAge
        self.memory = memory
    }

    /// Checks one message. Every message id is remembered, whatever the verdict, so a
    /// redelivered message gets the same silence the first copy got.
    public mutating func check(_ message: RemoteMessage, eventID: String? = nil, at now: Date = Date()) -> Verdict {
        let keys = [message.messageID] + (eventID.map { [$0] } ?? [])
        if keys.contains(where: seenSet.contains) { return .duplicate }
        for key in keys { remember(key) }
        if message.chatKind == .group && !message.mentionsBot { return .notMentioned }
        guard allowed.contains(message.senderID) else { return .notAllowed }
        guard let text = message.text, !text.isEmpty else { return .unsupported }
        guard now.timeIntervalSince(message.sentAt) <= maxAge else { return .stale }
        let times = (recent[message.senderID] ?? []).filter { now.timeIntervalSince($0) < ratePeriod }
        guard times.count < rateLimit else {
            recent[message.senderID] = times
            return .rateLimited
        }
        recent[message.senderID] = times + [now]
        return .accept
    }

    private mutating func remember(_ key: String) {
        guard seenSet.insert(key).inserted else { return }
        seen.append(key)
        if seen.count > memory {
            seenSet.remove(seen.removeFirst())
        }
    }

    /// The allowlist as the user types it: ids separated by commas, spaces or new lines.
    public static func parseAllowlist(_ text: String) -> [String] {
        var ids: [String] = []
        for part in text.split(whereSeparator: { $0 == "," || $0 == "，" || $0.isWhitespace }) {
            let id = String(part)
            if !ids.contains(id) { ids.append(id) }
        }
        return ids
    }
}
