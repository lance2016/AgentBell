import Foundation

/// A reminder put off with 10 分钟后再提醒, kept on disk so a restart does not lose it.
public struct SnoozedNotice: Codable, Equatable, Sendable {
    public let notice: Notice
    /// When it comes back.
    public let until: Date

    public init(notice: Notice, until: Date) {
        self.notice = notice
        self.until = until
    }

    /// What was saved; nothing for no data or data that no longer reads.
    public static func decode(_ data: Data?) -> [SnoozedNotice] {
        guard let data, let items = try? JSONDecoder().decode([SnoozedNotice].self, from: data) else { return [] }
        return items
    }

    public static func encode(_ items: [SnoozedNotice]) -> Data {
        (try? JSONEncoder().encode(items)) ?? Data()
    }
}
