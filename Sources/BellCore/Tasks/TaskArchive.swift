import BellSupport
import Foundation

/// A task as it is on disk: its folder and the exact text last read or written there, so
/// a change made outside the app can be told apart from the app's own writes.
public struct StoredTask: Sendable, Equatable {
    public let task: DevTask
    public let folder: URL
    let document: String
    let record: Data
    /// Each issue's Markdown, by file name in `issues/`.
    let issueFiles: [String: String]
    /// `summary.md`, empty when there is none.
    let summaryFile: String
    /// `memos.md`, empty when there is none.
    let memoFile: String
    /// Each review's Markdown, by file name in `reviews/`.
    let reviewFiles: [String: String]

    /// True when the files hold the same text as `other`'s.
    public func hasSameFiles(as other: StoredTask) -> Bool {
        document == other.document && record == other.record && issueFiles == other.issueFiles
            && summaryFile == other.summaryFile && memoFile == other.memoFile && reviewFiles == other.reviewFiles
    }
}

/// The folder development tasks are kept in, one subfolder each: `task.md` with what
/// people write, `task.json` with what only the app needs (id, status, sessions), and
/// `issues/` with one Markdown file per issue and its attachments beside it. Later stages
/// add their own files beside these.
public struct TaskArchive: Sendable {
    public let root: URL
    /// How files the user may want back are removed: to the Trash, except in tests.
    let discard: @Sendable (URL) throws -> Void

    public static let documentName = "task.md"
    static let recordName = "task.json"
    /// What a 1.x `tasks.json` is renamed to once its tasks are in folders.
    static let migratedSuffix = ".migrated"

    public static var defaultRoot: URL {
        BellPaths.supportDirectory.appendingPathComponent("Tasks", isDirectory: true)
    }

    /// Where 1.x kept every task in one file.
    public static var legacyFile: URL { BellPaths.supportDirectory.appendingPathComponent("tasks.json") }

    public init(root: URL) {
        self.init(root: root) { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    }

    init(root: URL, discard: @escaping @Sendable (URL) throws -> Void) {
        self.root = root
        self.discard = discard
    }

    // MARK: - Reading

    public struct Contents: Sendable {
        public let tasks: [StoredTask]
        /// Folders with a `task.json` that does not decode. Left as they are.
        public let unreadable: [URL]
    }

    /// Folders without a `task.json` are not tasks and are skipped; one that cannot be
    /// read is reported and left alone, so the other tasks still load.
    public func load() -> Contents {
        var tasks: [StoredTask] = []
        var unreadable: [URL] = []
        for folder in taskFolders() {
            if let stored = read(folder) {
                tasks.append(stored)
            } else {
                unreadable.append(folder)
            }
        }
        return Contents(tasks: tasks, unreadable: unreadable)
    }

    private func taskFolders() -> [URL] {
        let folders = (try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        )) ?? []
        return folders.filter {
            FileManager.default.fileExists(atPath: $0.appendingPathComponent(Self.recordName).path)
        }
    }

    private func read(_ folder: URL) -> StoredTask? {
        guard let record = try? Data(contentsOf: folder.appendingPathComponent(Self.recordName)),
              let fields = try? Self.decoder.decode(TaskRecord.self, from: record) else { return nil }
        let document = (try? String(contentsOf: folder.appendingPathComponent(Self.documentName),
                                    encoding: .utf8)) ?? ""
        let parts = TaskDocument.parse(document)
        let (issues, issueFiles) = readIssues(in: folder)
        let (reviews, reviewFiles) = readReviews(in: folder)
        let summaryFile = (try? String(contentsOf: folder.appendingPathComponent(TaskSummary.fileName),
                                       encoding: .utf8)) ?? ""
        let memoFile = (try? String(contentsOf: folder.appendingPathComponent(TaskMemo.fileName),
                                    encoding: .utf8)) ?? ""
        let deliveries = Self.deliveries(fields, summaryFile: summaryFile)
        let names = Set(fields.sessions.map(\.projectName) + deliveries.map(\.repository))
        let task = DevTask(
            id: fields.id,
            title: parts.title ?? Self.titleFromFolderName(folder.lastPathComponent),
            note: parts.note,
            nextStep: parts.nextStep,
            status: fields.status,
            priority: fields.priority ?? .p2,
            deadline: fields.deadline.flatMap { TaskMilestone.dayFormatter.date(from: $0) },
            milestones: parts.milestones,
            memos: TaskMemo.parse(memoFile, repositories: names),
            sessions: fields.sessions,
            issues: issues,
            reviews: reviews,
            deliveries: deliveries,
            createdAt: fields.createdAt,
            updatedAt: fields.updatedAt ?? ([fields.createdAt] + fields.sessions.map(\.linkedAt)).max(),
            lastChange: fields.lastChange
        )
        return StoredTask(task: task, folder: folder, document: document, record: record, issueFiles: issueFiles,
                          summaryFile: summaryFile, memoFile: memoFile, reviewFiles: reviewFiles)
    }

    /// Each repository's summary and MR. A record from before tasks spanned repositories
    /// has one of each (`legacyOwner`). A summary file written for one repository belongs
    /// to the delivery it was recorded for.
    private static func deliveries(_ fields: TaskRecord, summaryFile: String) -> [TaskDelivery] {
        var records = fields.deliveries ?? []
        let latest = TaskWorkspace.latestRepository(in: fields.sessions) ?? ""
        if fields.deliveries == nil, fields.summary != nil || fields.mergeRequest != nil {
            records = [DeliveryRecord(repository: legacyOwner(fields) ?? latest, summary: fields.summary,
                                      mergeRequest: fields.mergeRequest)]
        }
        let names = Set(fields.sessions.map(\.projectName) + records.map(\.repository))
        let (unlabeled, texts) = TaskSummary.parseFile(summaryFile, repositories: names)
        var deliveries = records.map {
            TaskDelivery(repository: $0.repository, summary: texts[$0.repository] ?? "",
                         summaryRun: $0.summary, mergeRequest: $0.mergeRequest)
        }
        for name in texts.keys.sorted() where !records.contains(where: { $0.repository == name }) {
            deliveries.append(TaskDelivery(repository: name, summary: texts[name] ?? ""))
        }
        if !unlabeled.isEmpty {
            let owner = records.first { texts[$0.repository] == nil }?.repository ?? legacyOwner(fields) ?? latest
            if let index = deliveries.firstIndex(where: { $0.repository == owner }) {
                deliveries[index].summary = [unlabeled, deliveries[index].summary].filter { !$0.isEmpty }
                    .joined(separator: "\n\n")
            } else {
                deliveries.append(TaskDelivery(repository: owner, summary: unlabeled))
            }
        }
        return deliveries
    }

    /// The repository a record from before tasks spanned repositories delivered from:
    /// the only one with a workspace on its MR's branch, else the one linked last before
    /// its summary was written. The MR went out with that summary, so both go there.
    private static func legacyOwner(_ fields: TaskRecord) -> String? {
        if let branch = fields.mergeRequest?.sourceBranch {
            let names = Set(fields.sessions.filter { $0.branch == branch }.map(\.projectName))
            if names.count == 1 { return names.first }
        }
        guard let run = fields.summary else { return nil }
        return TaskWorkspace.latestRepository(in: fields.sessions.filter { $0.linkedAt <= run.at })
    }

    // MARK: - Writing

    /// Writes the task into its folder, made when it is new. A folder still carrying the
    /// name made from the old title follows a new title; one renamed by hand keeps its name.
    public func save(_ task: DevTask, over previous: StoredTask?) throws -> StoredTask {
        var folder: URL
        if let previous {
            folder = previous.folder
            if previous.task.title != task.title,
               Self.isGeneratedName(folder.lastPathComponent, for: previous.task) {
                folder = try moveToFreeName(folder, base: Self.folderName(for: task), in: root)
            }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } else {
            folder = try makeFolder(base: Self.folderName(for: task))
        }

        let document = TaskDocument.render(task)
        let fields = TaskRecord(task)
        let record = try Self.encoder.encode(fields)
        try Data(document.utf8).write(to: folder.appendingPathComponent(Self.documentName), options: .atomic)
        try record.write(to: folder.appendingPathComponent(Self.recordName), options: .atomic)
        let issueFiles = try writeIssues(task.issues, in: folder, previous: previous)
        let summaryFile = try writeSummary(TaskSummary.renderFile(task), in: folder, previous: previous)
        let memoFile = try writeMemos(task.memos, repositories: task.repositories, in: folder, previous: previous)
        let reviewFiles = try writeReviews(task.reviews, in: folder, previous: previous)
        return StoredTask(task: task, folder: folder, document: document, record: record, issueFiles: issueFiles,
                          summaryFile: summaryFile, memoFile: memoFile, reviewFiles: reviewFiles)
    }

    /// Written while there is one, and only when it changed. Emptied in the app, the file
    /// goes to the Trash.
    private func writeSummary(_ summary: String, in folder: URL, previous: StoredTask?) throws -> String {
        let url = folder.appendingPathComponent(TaskSummary.fileName)
        if summary.isEmpty {
            if FileManager.default.fileExists(atPath: url.path) { try discard(url) }
            return ""
        }
        let text = summary + "\n"
        if text != previous?.summaryFile {
            try Data(text.utf8).write(to: url, options: .atomic)
        }
        return text
    }

    /// Like the summary: written while there are some, and only when they changed; with
    /// the last one removed in the app, the file goes to the Trash.
    private func writeMemos(_ memos: [TaskMemo], repositories: [String], in folder: URL,
                            previous: StoredTask?) throws -> String {
        let url = folder.appendingPathComponent(TaskMemo.fileName)
        if memos.isEmpty {
            if FileManager.default.fileExists(atPath: url.path) { try discard(url) }
            return ""
        }
        let text = TaskMemo.render(memos, repositories: repositories)
        if text != previous?.memoFile {
            try Data(text.utf8).write(to: url, options: .atomic)
        }
        return text
    }

    /// Moved to the Trash, not deleted: the folder may hold files people put there.
    public func remove(_ stored: StoredTask) throws {
        try discard(stored.folder)
    }

    /// Moves every task folder into `target`, renaming any whose name is taken there.
    /// Other files in the old folder stay.
    public func moveAll(to target: URL) throws {
        guard target.standardizedFileURL != root.standardizedFileURL else { return }
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        for folder in taskFolders() {
            _ = try moveToFreeName(folder, base: folder.lastPathComponent, in: target)
        }
    }

    // MARK: - From 1.x

    /// Moves the tasks of a 1.x `tasks.json` into folders, then renames the file to
    /// `tasks.json.migrated`, which keeps the original. Tasks already in a folder are
    /// skipped, so a migration cut short can run again. Returns how many tasks were
    /// moved, or nil when there is no file. A file that does not decode throws and is
    /// left untouched.
    @discardableResult
    public func migrate(legacy file: URL) throws -> Int? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let legacy = try JSONDecoder().decode([LegacyTask].self, from: Data(contentsOf: file))
        let existing = Set(load().tasks.map(\.task.id))
        let new = legacy.filter { !existing.contains($0.id) }
        for task in new {
            _ = try save(task.devTask, over: nil)
        }
        _ = try moveToFreeName(file, base: file.lastPathComponent + Self.migratedSuffix,
                               in: file.deletingLastPathComponent())
        return new.count
    }

    // MARK: - Folder names

    /// `2026-11-29 照片分享`, so Finder lists tasks by when they started.
    static func folderName(for task: DevTask) -> String {
        "\(dayFormatter.string(from: task.createdAt)) \(safeName(task.title))"
    }

    /// The name made for the task, with or without the ` 2`, ` 3`… added when it was taken.
    static func isGeneratedName(_ name: String, for task: DevTask) -> Bool {
        isGenerated(name, base: folderName(for: task))
    }

    /// `base`, or `base` with the number added when it was taken.
    static func isGenerated(_ name: String, base: String) -> Bool {
        guard name.hasPrefix(base) else { return false }
        let rest = name.dropFirst(base.count)
        return rest.isEmpty || (rest.first == " " && Int(rest.dropFirst()) != nil)
    }

    static func titleFromFolderName(_ name: String) -> String {
        let parts = name.split(separator: " ", maxSplits: 1)
        guard parts.count == 2, dayFormatter.date(from: String(parts[0])) != nil else { return name }
        return String(parts[1])
    }

    private static let maxTitleLength = 60

    static func safeName(_ title: String, empty: String = "未命名任务") -> String {
        let cleaned = title
            .components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.newlines)).joined(separator: "-")
            .trimmingCharacters(in: .whitespaces)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let short = String(cleaned.prefix(maxTitleLength)).trimmingCharacters(in: .whitespaces)
        return short.isEmpty ? empty : short
    }

    private func makeFolder(base: String) throws -> URL {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for name in Self.candidates(base) {
            let folder = root.appendingPathComponent(name, isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                return folder
            } catch CocoaError.fileWriteFileExists {
                continue
            }
        }
        throw TaskArchiveError.noFreeName(base)
    }

    /// `ext` goes after the ` 2`, ` 3`… added when a name is taken.
    func moveToFreeName(_ item: URL, base: String, ext: String = "", in directory: URL) throws -> URL {
        if item.lastPathComponent == base + ext && item.deletingLastPathComponent().standardizedFileURL
            == directory.standardizedFileURL {
            return item
        }
        for name in Self.candidates(base, ext: ext) {
            let target = directory.appendingPathComponent(name)
            if target.standardizedFileURL == item.standardizedFileURL { return item }
            do {
                try FileManager.default.moveItem(at: item, to: target)
                return target
            } catch CocoaError.fileWriteFileExists {
                continue
            }
        }
        throw TaskArchiveError.noFreeName(base)
    }

    static func candidates(_ base: String, ext: String = "") -> [String] {
        ([base] + (2...100).map { "\(base) \($0)" }).map { $0 + ext }
    }

    private static var dayFormatter: DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }

    // MARK: - Coding

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

public enum TaskArchiveError: Error, LocalizedError {
    case noFreeName(String)

    public var errorDescription: String? {
        switch self {
        case .noFreeName(let name): "无法为「\(name)」找到可用的文件夹名。"
        }
    }
}

/// `task.json`.
private struct TaskRecord: Codable {
    let id: UUID
    let status: DevTask.Status
    /// Missing from records saved before tasks had one: P2.
    let priority: DevTask.Priority?
    /// `yyyy-MM-dd`, a calendar day.
    let deadline: String?
    let createdAt: Date
    /// Missing from records saved before it was kept.
    let updatedAt: Date?
    let lastChange: String?
    let sessions: [TaskWorkspace]
    /// Each repository's summary session and MR. Missing from records saved before tasks
    /// spanned repositories, which have `summary` and `mergeRequest` instead.
    let deliveries: [DeliveryRecord]?
    let summary: SummaryRun?
    let mergeRequest: TaskMergeRequest?

    init(_ task: DevTask) {
        id = task.id
        status = task.status
        priority = task.priority
        deadline = task.deadline.map { TaskMilestone.dayFormatter.string(from: $0) }
        createdAt = task.createdAt
        updatedAt = task.updatedAt
        lastChange = task.lastChange
        sessions = task.sessions
        deliveries = task.deliveries.map {
            DeliveryRecord(repository: $0.repository, summary: $0.summaryRun, mergeRequest: $0.mergeRequest)
        }
        summary = nil
        mergeRequest = nil
    }

    /// Where the summary came from only helps to go on in a terminal: a value that does
    /// not read must not make the whole task unreadable.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        // A status from a newer version reads as in progress rather than losing the task.
        status = (try? container.decode(DevTask.Status.self, forKey: .status)) ?? .inProgress
        priority = try? container.decodeIfPresent(DevTask.Priority.self, forKey: .priority)
        deadline = try? container.decodeIfPresent(String.self, forKey: .deadline)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        updatedAt = try? container.decodeIfPresent(Date.self, forKey: .updatedAt)
        lastChange = try? container.decodeIfPresent(String.self, forKey: .lastChange)
        sessions = try container.decode([TaskWorkspace].self, forKey: .sessions)
        // One at a time: a record edited by hand into something unreadable loses only itself.
        deliveries = (try? container.decodeIfPresent([Lenient<DeliveryRecord>].self, forKey: .deliveries))
            .map { $0.compactMap(\.value) }
        summary = try? container.decodeIfPresent(SummaryRun.self, forKey: .summary)
        mergeRequest = try? container.decodeIfPresent(TaskMergeRequest.self, forKey: .mergeRequest)
    }
}

/// A value that may not read, read as nil instead of failing what holds it.
private struct Lenient<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws {
        value = try? Value(from: decoder)
    }
}

/// A repository's delivery in `task.json`; the summary's text is in `summary.md`.
private struct DeliveryRecord: Codable {
    let repository: String
    let summary: SummaryRun?
    let mergeRequest: TaskMergeRequest?

    init(repository: String, summary: SummaryRun?, mergeRequest: TaskMergeRequest?) {
        self.repository = repository
        self.summary = summary
        self.mergeRequest = mergeRequest
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        repository = try container.decode(String.self, forKey: .repository)
        summary = try? container.decodeIfPresent(SummaryRun.self, forKey: .summary)
        mergeRequest = try? container.decodeIfPresent(TaskMergeRequest.self, forKey: .mergeRequest)
    }
}

/// A task as 1.x saved it in `tasks.json`, with one session per directory.
private struct LegacyTask: Decodable {
    let id: UUID
    let title: String
    let note: String
    let nextStep: String
    let status: DevTask.Status
    let workspaces: [TaskWorkspace]
    let createdAt: Date

    var devTask: DevTask {
        DevTask(id: id, title: title, note: note, nextStep: nextStep, status: status,
                sessions: workspaces, createdAt: createdAt)
    }
}
