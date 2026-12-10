import BellSupport
import Foundation

/// A requirement as it is on disk: its folder and the exact text last read or written, so a
/// change made outside the app can be told apart from the app's own writes.
public struct StoredRequirement: Sendable, Equatable {
    public let requirement: Requirement
    public let folder: URL
    let document: String
    let record: Data

    /// True when the files hold the same text as `other`'s.
    public func hasSameFiles(as other: StoredRequirement) -> Bool {
        document == other.document && record == other.record
    }
}

/// The folder requirements are kept in, one subfolder each, named by code:
///
///     R-0012/
///       requirement.md     title and body, plain Markdown, fine to edit anywhere
///       requirement.json   status, priority, who asked, sources, tasks, history
///       plan.md            the technical plan or a bug's findings, written by a session
///       sources/           the original words of each source, as they were
public struct RequirementArchive: Sendable {
    public let root: URL
    /// How a deleted requirement's folder goes: to the Trash, except in tests.
    let discard: @Sendable (URL) throws -> Void

    public static let documentName = "requirement.md"
    /// The technical plan, or what looking into a bug found: written by the session, read
    /// by the app, never written by it.
    public static let planName = "plan.md"
    static let recordName = "requirement.json"
    public static let sourcesFolder = "sources"
    /// The last number handed out, so a requirement moved to the Trash never gives its
    /// number to a new one.
    static let counterName = ".last-number"

    public static var defaultRoot: URL {
        BellPaths.supportDirectory.appendingPathComponent("Requirements", isDirectory: true)
    }

    public init(root: URL) {
        self.init(root: root) { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    }

    init(root: URL, discard: @escaping @Sendable (URL) throws -> Void) {
        self.root = root
        self.discard = discard
    }

    public func folder(for number: Int) -> URL {
        root.appendingPathComponent(Requirement.code(number), isDirectory: true)
    }

    // MARK: Reading

    public struct Contents: Sendable {
        public let requirements: [StoredRequirement]
        /// Folders with a `requirement.json` that does not decode. Left as they are.
        public let unreadable: [URL]
        /// The highest number any folder uses, readable or not, so a new one never reuses it.
        public let highestNumber: Int
    }

    public func read() -> Contents {
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                                                    options: [.skipsHiddenFiles])) ?? []
        var stored: [StoredRequirement] = []
        var unreadable: [URL] = []
        var highest = 0
        for folder in folders.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard let number = Requirement.number(in: folder.lastPathComponent) else { continue }
            highest = max(highest, number)
            let recordURL = folder.appendingPathComponent(Self.recordName)
            guard let record = try? Data(contentsOf: recordURL) else { continue }
            let document = (try? String(contentsOf: folder.appendingPathComponent(Self.documentName), encoding: .utf8)) ?? ""
            guard let requirement = Self.decode(record: record, document: document) else {
                unreadable.append(folder)
                continue
            }
            stored.append(StoredRequirement(requirement: requirement, folder: folder, document: document, record: record))
        }
        return Contents(requirements: stored, unreadable: unreadable, highestNumber: highest)
    }

    /// `plan.md`, or nil while there is none or it is blank.
    public func plan(in folder: URL) -> String? {
        let text = try? String(contentsOf: folder.appendingPathComponent(Self.planName), encoding: .utf8)
        return text.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
    }

    /// The copy of a source's original words, or nil when there is none.
    public func snapshot(_ name: String, of number: Int) -> String? {
        guard Self.isPlainName(name) else { return nil }
        let url = folder(for: number).appendingPathComponent(Self.sourcesFolder).appendingPathComponent(name)
        return try? String(contentsOf: url, encoding: .utf8)
    }

    // MARK: Writing

    /// The next free number: past every folder and every number handed out before.
    public func takeNumber(after highest: Int) throws -> Int {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let counter = root.appendingPathComponent(Self.counterName)
        let last = (try? String(contentsOf: counter, encoding: .utf8)).flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 0
        let number = max(last, highest) + 1
        try Data("\(number)\n".utf8).write(to: counter, options: .atomic)
        return number
    }

    /// Writes what changed since `previous`; files that are the same are left alone.
    @discardableResult
    public func write(_ requirement: Requirement, previous: StoredRequirement?) throws -> StoredRequirement {
        let folder = previous?.folder ?? folder(for: requirement.number)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let document = RequirementDocument.render(requirement)
        let record = try Self.encode(requirement)
        if previous?.document != document {
            try Data(document.utf8).write(to: folder.appendingPathComponent(Self.documentName), options: .atomic)
        }
        if previous?.record != record {
            try record.write(to: folder.appendingPathComponent(Self.recordName), options: .atomic)
        }
        return StoredRequirement(requirement: requirement, folder: folder, document: document, record: record)
    }

    /// Keeps the original words of a source. Returns the file name to put in `snapshot`.
    public func writeSnapshot(_ text: String, of number: Int, index: Int, kind: RequirementSource.Kind) throws -> String {
        let name = Self.snapshotName(index: index, kind: kind)
        let folder = folder(for: number).appendingPathComponent(Self.sourcesFolder, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: folder.appendingPathComponent(name), options: .atomic)
        return name
    }

    /// The file a source's original words are kept in: its place among the sources, then its kind.
    public static func snapshotName(index: Int, kind: RequirementSource.Kind) -> String {
        "\(index)-\(kind.rawValue.replacingOccurrences(of: ".", with: "-")).md"
    }

    public func remove(_ stored: StoredRequirement) throws {
        try discard(stored.folder)
    }

    /// A bare file name, so a snapshot read never leaves the requirement's folder.
    static func isPlainName(_ name: String) -> Bool {
        !name.isEmpty && !name.contains("/") && name != "." && name != ".."
    }

    // MARK: JSON

    static func encode(_ requirement: Requirement) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(RequirementRecord(requirement))
    }

    static func decode(record: Data, document: String) -> Requirement? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let decoded = try? decoder.decode(RequirementRecord.self, from: record) else { return nil }
        return decoded.requirement(document: RequirementDocument.parse(document))
    }
}

/// `requirement.md`: the title and the four parts, each under its own heading. Parts that
/// are empty are left out; a heading the app does not know goes into 补充 with its text.
public enum RequirementDocument {
    public static func render(_ requirement: Requirement) -> String {
        var blocks = ["# \(requirement.title.replacingOccurrences(of: "\n", with: " "))"]
        for field in RequirementBody.Field.allCases {
            let text = requirement.body[field].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            blocks.append("## \(field.rawValue)")
            blocks.append(escapeHeadings(text))
        }
        return blocks.joined(separator: "\n\n") + "\n"
    }

    /// A line of a part that starts with `#` would read back as a heading: it gets a
    /// backslash, as Markdown escapes it, and loses it when read.
    static func escapeHeadings(_ text: String) -> String {
        text.components(separatedBy: "\n").map { $0.hasPrefix("#") || $0.hasPrefix("\\#") ? "\\" + $0 : $0 }
            .joined(separator: "\n")
    }

    /// A line `escapeHeadings` wrote: a backslash before `#` or before another escaped line.
    static func isEscaped(_ line: String) -> Bool {
        let rest = line.dropFirst()
        return line.hasPrefix("\\") && (rest.hasPrefix("#") || rest.hasPrefix("\\#"))
    }

    public struct Parts: Sendable, Equatable {
        public let title: String?
        public let body: RequirementBody
    }

    public static func parse(_ text: String) -> Parts {
        var title: String?
        var body = RequirementBody()
        var current: RequirementBody.Field?
        var lines: [String] = []
        var unknown: [String] = []

        func flush() {
            let text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if let current {
                body[current] = body[current].isEmpty ? text : body[current] + "\n\n" + text
            } else if !text.isEmpty {
                unknown.append(text)
            }
            lines = []
        }

        for line in text.components(separatedBy: "\n") {
            if title == nil, current == nil, lines.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }),
               line.hasPrefix("# ") {
                title = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                lines = []
                continue
            }
            if line.hasPrefix("## ") {
                flush()
                let heading = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                if let field = RequirementBody.Field(rawValue: heading) {
                    current = field
                } else {
                    current = nil
                    lines = [line]
                }
                continue
            }
            lines.append(isEscaped(line) ? String(line.dropFirst()) : line)
        }
        flush()
        if !unknown.isEmpty {
            let extra = unknown.joined(separator: "\n\n")
            body.notes = body.notes.isEmpty ? extra : body.notes + "\n\n" + extra
        }
        return Parts(title: title, body: body)
    }
}

/// `requirement.json` as written: the known keys, and any others carried along.
private struct RequirementRecord: Codable {
    var requirement: Requirement

    init(_ requirement: Requirement) {
        self.requirement = requirement
    }

    func requirement(document: RequirementDocument.Parts) -> Requirement {
        var next = requirement
        next.title = document.title ?? ""
        next.body = document.body
        return next
    }

    private enum Key: String, CaseIterable {
        case id, number, kind, parentID, sessions, planDecision, status, priority, reporter, sources, taskIDs,
             events, rejectReason, needsTidying, cardMessageIDs, remindedAt, createdAt, updatedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: AnyKey.self)
        func value<T: Decodable>(_ key: Key, _ type: T.Type) throws -> T? {
            try container.decodeIfPresent(type, forKey: AnyKey(key.rawValue))
        }
        guard let id = try value(.id, UUID.self), let number = try value(.number, Int.self), number > 0,
              let createdAt = try value(.createdAt, Date.self) else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "missing id, number or createdAt"))
        }
        var requirement = Requirement(
            id: id, number: number, title: "",
            kind: (try? value(.kind, String.self)).flatMap { $0 }.flatMap(Requirement.Kind.init(rawValue:)) ?? .feature,
            parentID: try value(.parentID, UUID.self),
            sessions: try value(.sessions, [RequirementSession].self) ?? [],
            planDecision: (try? value(.planDecision, String.self)).flatMap { $0 }
                .flatMap(Requirement.PlanDecision.init(rawValue:)),
            status: (try? value(.status, String.self)).flatMap { $0 }.flatMap(Requirement.Status.init(rawValue:)) ?? .new,
            priority: (try? value(.priority, DevTask.Priority.self)).flatMap { $0 } ?? .p2,
            reporter: try value(.reporter, RequirementPerson.self),
            sources: try value(.sources, [SourceRecord].self)?.map(\.source) ?? [],
            taskIDs: try value(.taskIDs, [UUID].self) ?? [],
            events: try value(.events, [RequirementEvent].self) ?? [],
            rejectReason: try value(.rejectReason, String.self) ?? "",
            needsTidying: try value(.needsTidying, Bool.self) ?? false,
            cardMessageIDs: try value(.cardMessageIDs, [String].self) ?? [],
            remindedAt: try value(.remindedAt, Date.self),
            createdAt: createdAt,
            updatedAt: try value(.updatedAt, Date.self)
        )
        let known = Set(Key.allCases.map(\.rawValue))
        for key in container.allKeys where !known.contains(key.stringValue) {
            requirement.extra[key.stringValue] = try container.decode(JSONValue.self, forKey: key)
        }
        self.requirement = requirement
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: AnyKey.self)
        for (key, value) in requirement.extra {
            try container.encode(value, forKey: AnyKey(key))
        }
        let r = requirement
        try container.encode(r.id, forKey: AnyKey(Key.id.rawValue))
        try container.encode(r.number, forKey: AnyKey(Key.number.rawValue))
        try container.encode(r.kind.rawValue, forKey: AnyKey(Key.kind.rawValue))
        try container.encodeIfPresent(r.parentID, forKey: AnyKey(Key.parentID.rawValue))
        if !r.sessions.isEmpty { try container.encode(r.sessions, forKey: AnyKey(Key.sessions.rawValue)) }
        try container.encodeIfPresent(r.planDecision?.rawValue, forKey: AnyKey(Key.planDecision.rawValue))
        try container.encode(r.status.rawValue, forKey: AnyKey(Key.status.rawValue))
        try container.encode(r.priority, forKey: AnyKey(Key.priority.rawValue))
        try container.encodeIfPresent(r.reporter, forKey: AnyKey(Key.reporter.rawValue))
        try container.encode(r.sources.map(SourceRecord.init), forKey: AnyKey(Key.sources.rawValue))
        try container.encode(r.taskIDs, forKey: AnyKey(Key.taskIDs.rawValue))
        try container.encode(r.events, forKey: AnyKey(Key.events.rawValue))
        if !r.rejectReason.isEmpty { try container.encode(r.rejectReason, forKey: AnyKey(Key.rejectReason.rawValue)) }
        if r.needsTidying { try container.encode(true, forKey: AnyKey(Key.needsTidying.rawValue)) }
        if !r.cardMessageIDs.isEmpty { try container.encode(r.cardMessageIDs, forKey: AnyKey(Key.cardMessageIDs.rawValue)) }
        try container.encodeIfPresent(r.remindedAt, forKey: AnyKey(Key.remindedAt.rawValue))
        try container.encode(r.createdAt, forKey: AnyKey(Key.createdAt.rawValue))
        try container.encode(r.updatedAt, forKey: AnyKey(Key.updatedAt.rawValue))
    }
}

private struct SourceRecord: Codable {
    var source: RequirementSource

    init(_ source: RequirementSource) {
        self.source = source
    }

    private enum Key: String, CaseIterable {
        case id, kind, capturedAt, capturedBy, reporter, title, link, details, snapshot
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: AnyKey.self)
        func value<T: Decodable>(_ key: Key, _ type: T.Type) throws -> T? {
            try container.decodeIfPresent(type, forKey: AnyKey(key.rawValue))
        }
        var source = RequirementSource(
            id: try value(.id, UUID.self) ?? UUID(),
            kind: RequirementSource.Kind(rawValue: try value(.kind, String.self) ?? "unknown"),
            capturedAt: try value(.capturedAt, Date.self) ?? Date(timeIntervalSince1970: 0),
            capturedBy: try value(.capturedBy, String.self) ?? "",
            reporter: try value(.reporter, RequirementPerson.self),
            title: try value(.title, String.self),
            link: try value(.link, String.self),
            details: (try? value(.details, [String: String].self)).flatMap { $0 } ?? [:],
            snapshot: try value(.snapshot, String.self)
        )
        let known = Set(Key.allCases.map(\.rawValue))
        for key in container.allKeys where !known.contains(key.stringValue) {
            source.extra[key.stringValue] = try container.decode(JSONValue.self, forKey: key)
        }
        self.source = source
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: AnyKey.self)
        for (key, value) in source.extra {
            try container.encode(value, forKey: AnyKey(key))
        }
        try container.encode(source.id, forKey: AnyKey(Key.id.rawValue))
        try container.encode(source.kind.rawValue, forKey: AnyKey(Key.kind.rawValue))
        try container.encode(source.capturedAt, forKey: AnyKey(Key.capturedAt.rawValue))
        try container.encode(source.capturedBy, forKey: AnyKey(Key.capturedBy.rawValue))
        try container.encodeIfPresent(source.reporter, forKey: AnyKey(Key.reporter.rawValue))
        try container.encodeIfPresent(source.title, forKey: AnyKey(Key.title.rawValue))
        try container.encodeIfPresent(source.link, forKey: AnyKey(Key.link.rawValue))
        if !source.details.isEmpty { try container.encode(source.details, forKey: AnyKey(Key.details.rawValue)) }
        try container.encodeIfPresent(source.snapshot, forKey: AnyKey(Key.snapshot.rawValue))
    }
}

private struct AnyKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }

    init(_ string: String) {
        stringValue = string
    }

    init?(stringValue: String) {
        self.stringValue = stringValue
    }

    init?(intValue: Int) {
        nil
    }
}
