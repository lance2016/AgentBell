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
        let task = DevTask(
            id: fields.id,
            title: parts.title ?? Self.titleFromFolderName(folder.lastPathComponent),
            note: parts.note,
            nextStep: parts.nextStep,
            status: fields.status,
            milestones: parts.milestones,
            memos: TaskMemo.parse(memoFile),
            sessions: fields.sessions,
            issues: issues,
            reviews: reviews,
            summary: summaryFile.trimmingCharacters(in: .whitespacesAndNewlines),
            summaryRun: fields.summary,
            mergeRequest: fields.mergeRequest,
            createdAt: fields.createdAt,
            updatedAt: fields.updatedAt ?? ([fields.createdAt] + fields.sessions.map(\.linkedAt)).max(),
            lastChange: fields.lastChange
        )
        return StoredTask(task: task, folder: folder, document: document, record: record, issueFiles: issueFiles,
                          summaryFile: summaryFile, memoFile: memoFile, reviewFiles: reviewFiles)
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
        let fields = TaskRecord(id: task.id, status: task.status, createdAt: task.createdAt, updatedAt: task.updatedAt,
                                lastChange: task.lastChange, sessions: task.sessions, summary: task.summaryRun,
                                mergeRequest: task.mergeRequest)
        let record = try Self.encoder.encode(fields)
        try Data(document.utf8).write(to: folder.appendingPathComponent(Self.documentName), options: .atomic)
        try record.write(to: folder.appendingPathComponent(Self.recordName), options: .atomic)
        let issueFiles = try writeIssues(task.issues, in: folder, previous: previous)
        let summaryFile = try writeSummary(task.summary, in: folder, previous: previous)
        let memoFile = try writeMemos(task.memos, in: folder, previous: previous)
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
    private func writeMemos(_ memos: [TaskMemo], in folder: URL, previous: StoredTask?) throws -> String {
        let url = folder.appendingPathComponent(TaskMemo.fileName)
        if memos.isEmpty {
            if FileManager.default.fileExists(atPath: url.path) { try discard(url) }
            return ""
        }
        let text = TaskMemo.render(memos)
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
    let createdAt: Date
    /// Missing from records saved before it was kept.
    let updatedAt: Date?
    let lastChange: String?
    let sessions: [TaskWorkspace]
    let summary: SummaryRun?
    let mergeRequest: TaskMergeRequest?

    init(id: UUID, status: DevTask.Status, createdAt: Date, updatedAt: Date, lastChange: String?,
         sessions: [TaskWorkspace], summary: SummaryRun?, mergeRequest: TaskMergeRequest?) {
        self.id = id
        self.status = status
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.lastChange = lastChange
        self.sessions = sessions
        self.summary = summary
        self.mergeRequest = mergeRequest
    }

    /// Where the summary came from only helps to go on in a terminal: a value that does
    /// not read must not make the whole task unreadable.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        status = try container.decode(DevTask.Status.self, forKey: .status)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        updatedAt = try? container.decodeIfPresent(Date.self, forKey: .updatedAt)
        lastChange = try? container.decodeIfPresent(String.self, forKey: .lastChange)
        sessions = try container.decode([TaskWorkspace].self, forKey: .sessions)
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
