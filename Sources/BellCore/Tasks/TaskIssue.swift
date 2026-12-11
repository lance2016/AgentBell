import Foundation

/// Anything to deal with on a task: a bug from testing, a Jira issue, a review comment,
/// a late requirement, a reminder to follow up. One kind of record; the source tells
/// them apart.
public struct TaskIssue: Sendable, Equatable, Identifiable {
    public enum Status: String, Sendable, CaseIterable {
        case open, resolved, dropped
    }

    public enum Source: String, Sendable, CaseIterable {
        case bug, jira, review, request
        case followUp = "follow-up"
        case other
    }

    /// Reasons offered for 不处理.
    public static let dropReasons = ["不复现", "需求取消", "审查误报"]
    static let maxTitleLength = 80

    /// Unique within the task, and the start of the file's name.
    public internal(set) var number: Int
    public var id: Int { number }
    public var title: String
    public var detail: String
    public var source: Source
    /// The repository it is about, when the task spans several; nil for the whole task.
    public var repository: String?
    public private(set) var status: Status
    /// Why it is not dealt with; only for `dropped`.
    public var reason: String
    public var links: [String]
    /// File names beside the issue's Markdown, in the order added.
    public var attachments: [String]
    /// How it was dealt with, as confirmed after a session worked on it.
    public var resolution: String
    /// The Claude sessions started to deal with it, oldest first.
    public private(set) var sessionIDs: [String]
    public let createdAt: Date
    /// When it was resolved or dropped.
    public private(set) var closedAt: Date?
    /// Properties in the file the app does not use, kept as they were.
    var extraProperties: [String]

    public init(
        title: String,
        detail: String = "",
        source: Source = .bug,
        repository: String? = nil,
        links: [String] = [],
        attachments: [String] = [],
        createdAt: Date
    ) {
        self.init(number: 0, title: title, detail: detail, source: source, status: .open, reason: "",
                  links: links, attachments: attachments, resolution: "", sessionIDs: [],
                  createdAt: createdAt, closedAt: nil, extraProperties: [], repository: repository)
    }

    init(number: Int, title: String, detail: String, source: Source, status: Status, reason: String,
         links: [String], attachments: [String], resolution: String, sessionIDs: [String],
         createdAt: Date, closedAt: Date?, extraProperties: [String], repository: String? = nil) {
        self.number = number
        self.title = title
        self.detail = detail
        self.source = source
        self.repository = repository
        self.status = status
        self.reason = reason
        self.links = links
        self.attachments = attachments
        self.resolution = resolution
        self.sessionIDs = sessionIDs
        self.createdAt = createdAt
        self.closedAt = closedAt
        self.extraProperties = extraProperties
    }

    /// From pasted text: the first line is the title, the rest the detail. A first line
    /// too long for a title stays whole in the detail.
    public init(text: String, source: Source = .bug, createdAt: Date) {
        let lines = text.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines)
        let first = lines.first?.trimmingCharacters(in: .whitespaces) ?? ""
        let heading = first.hasPrefix("# ") ? String(first.dropFirst(2)) : first
        let rest = lines.dropFirst().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if heading.count > Self.maxTitleLength {
            self.init(title: String(heading.prefix(Self.maxTitleLength)) + "…",
                      detail: text.trimmingCharacters(in: .whitespacesAndNewlines),
                      source: source, createdAt: createdAt)
        } else {
            self.init(title: heading, detail: rest, source: source, createdAt: createdAt)
        }
    }

    /// Moves to `status`. Dropping keeps `reason`; any other status clears it.
    public func setting(_ status: Status, reason: String = "", at date: Date) -> TaskIssue {
        var copy = self
        copy.status = status
        copy.reason = status == .dropped ? reason : ""
        copy.closedAt = status == .open ? nil : (self.status == status ? closedAt : date)
        return copy
    }

    /// A session was started to deal with it.
    public func handled(by sessionID: String) -> TaskIssue {
        guard !sessionIDs.contains(sessionID) else { return self }
        var copy = self
        copy.sessionIDs.append(sessionID)
        return copy
    }

    /// The session was taken off the task.
    public func forgetting(session sessionID: String) -> TaskIssue {
        var copy = self
        copy.sessionIDs.removeAll { $0 == sessionID }
        return copy
    }

    /// Resolved, with how, once a person confirmed it. Headings in the text become
    /// `###`, so they cannot be read back as a section of the issue's file.
    public func resolved(with resolution: String, at date: Date) -> TaskIssue {
        var copy = setting(.resolved, at: date)
        copy.resolution = Self.demotingHeadings(resolution)
        return copy
    }

    /// Put back as `snapshot` was, for the editor's 还原. Attachments and sessions stay as
    /// they are now: their files and sessions are not undone with the text.
    public func restoring(_ snapshot: TaskIssue) -> TaskIssue {
        var copy = snapshot
        copy.attachments = attachments
        copy.sessionIDs = sessionIDs
        return copy
    }

    /// Dropped without a reason yet: the record asks for one.
    public var needsReason: Bool {
        status == .dropped && reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func matches(_ term: String) -> Bool {
        ([title, detail, reason, resolution] + links).contains { $0.localizedStandardContains(term) }
    }
}
