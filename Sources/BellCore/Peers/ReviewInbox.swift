import BellSupport
import Foundation
import PeerTransport
import PeerWire

/// A message a colleague sent, as received.
public struct InboxItem: Sendable, Equatable, Codable, Identifiable {
    public let message: PeerMessage
    public let receivedAt: Date
    /// Set when the user said it is dealt with, such as after fixing it in a session of
    /// their own; it then waits apart and no longer counts.
    public private(set) var handledAt: Date?

    public init(message: PeerMessage, receivedAt: Date, handledAt: Date? = nil) {
        self.message = message
        self.receivedAt = receivedAt
        self.handledAt = handledAt
    }

    public var id: String { message.id }
    public var isHandled: Bool { handledAt != nil }
    /// What the 同事发来 count shows: waiting, and not a test.
    public var counts: Bool { !isHandled && message.kind != .test }

    public func handled(_ handled: Bool, at date: Date = Date()) -> InboxItem {
        var copy = self
        copy.handledAt = handled ? date : nil
        return copy
    }

    /// As it stands once opened: a message is dealt with by reading it; a report waits
    /// until the user says it is handled.
    public func opened(at date: Date = Date()) -> InboxItem {
        message.kind == .message && !isHandled ? handled(true, at: date) : self
    }

    public var header: ReviewHeader? { ReviewHeader(message.report) }
    /// A message's first line, the range for an AgentBell report, else the report's first line.
    public var title: String {
        if message.kind == .message { return TaskReview.firstLine(message.text ?? "") }
        return header.map { "审查 \($0.range)" } ?? TaskReview.firstLine(message.report)
    }
}

/// The messages colleagues sent, one JSON file each, until they are hung on a task or
/// deleted.
public struct ReviewInbox: Sendable {
    public let root: URL

    public static var defaultRoot: URL {
        BellPaths.supportDirectory.appendingPathComponent("Inbox", isDirectory: true)
    }

    public init(root: URL = ReviewInbox.defaultRoot) {
        self.root = root
    }

    /// Newest first. Files that do not read as an item are skipped.
    public func load() -> [InboxItem] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        )) ?? []
        let decoder = PeerCoding.decoder
        return files.filter { $0.pathExtension == "json" }
            .compactMap { url in (try? Data(contentsOf: url)).flatMap { try? decoder.decode(InboxItem.self, from: $0) } }
            .sorted { $0.receivedAt > $1.receivedAt }
    }

    /// The same message sent twice, as on a retry, is kept once; saving again updates it.
    public func save(_ item: InboxItem) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try PeerCoding.encoder.encode(item).write(to: try url(for: item.id), options: .atomic)
    }

    public func delete(_ id: String) throws {
        let url = try url(for: id)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.removeItem(at: url)
    }

    /// Only a UUID names a file: an id from the network never reaches outside the folder.
    private func url(for id: String) throws -> URL {
        guard let uuid = UUID(uuidString: id) else { throw PeerError.invalid }
        return root.appendingPathComponent(uuid.uuidString.lowercased() + ".json")
    }
}

extension ReviewHeader {
    /// Like `matchingTasks(_:repository:)`, for a report from another machine, where the
    /// repository is known by its folder name only.
    public func matchingTasks(_ tasks: [DevTask], repositoryNamed name: String?) -> [DevTask] {
        DevTask.listOrder(tasks).filter { task in
            !task.status.isClosed && task.sessions.contains {
                $0.branch == sourceBranch && (name == nil || ($0.projectRoot as NSString).lastPathComponent == name)
            }
        }
    }
}

/// What 复制 puts on the pasteboard: the report, after the user's own words when set.
public enum ReportCopy {
    public static func text(_ report: String, prefix: String) -> String {
        let prefix = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        return prefix.isEmpty ? report : prefix + "\n\n" + report
    }
}
