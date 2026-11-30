import Foundation

/// The sessions Claude Code keeps on disk under `~/.claude/projects`, for the ones
/// AgentBell's own list has let go of. Read only: Claude Code deletes them itself after
/// its `cleanupPeriodDays` (30 by default).
public enum SessionHistory {
    /// One saved session, known from the file system alone.
    public struct File: Sendable, Equatable {
        public let id: String
        public let url: URL
        public let modifiedAt: Date

        public init(id: String, url: URL, modifiedAt: Date) {
            self.id = id
            self.url = url
            self.modifiedAt = modifiedAt
        }
    }

    /// One folder of `~/.claude/projects`: the sessions started in `cwd`, newest first.
    public struct Folder: Sendable, Equatable {
        public let cwd: String
        public let files: [File]

        public init(cwd: String, files: [File]) {
            self.cwd = cwd
            self.files = files
        }
    }

    public struct Entry: Sendable, Equatable {
        public let file: File
        public let cwd: String
        public let project: ProjectInfo

        public init(file: File, cwd: String, project: ProjectInfo) {
            self.file = file
            self.cwd = cwd
            self.project = project
        }
    }

    /// A project's saved sessions, its worktrees' included, newest first.
    public struct Project: Sendable, Equatable, Identifiable {
        public let id: String
        public let entries: [Entry]

        public var name: String { (id as NSString).lastPathComponent }
        public var latest: Date { entries.first?.file.modifiedAt ?? .distantPast }
    }

    /// How far into a file to look for the folder it ran in; the first lines say it.
    static let headBytes = 64 * 1024
    /// Files tried per folder for its cwd: a session opened and left may not say it.
    static let cwdTries = 3

    /// Every folder with sessions: a directory listing each, and one small read for its cwd.
    public static func scan(_ projects: URL = Transcript.projectsDirectory) -> [Folder] {
        let fileManager = FileManager.default
        let folders = (try? fileManager.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil)) ?? []
        return folders.compactMap { folder in
            // Only the folder's own files: a subagent's sit in a folder under its session.
            let names = (try? fileManager.contentsOfDirectory(atPath: folder.path)) ?? []
            let files = names
                .filter { $0.hasSuffix(".jsonl") }
                .compactMap { name -> File? in
                    let url = folder.appendingPathComponent(name)
                    return Transcript.modificationDate(url).map {
                        File(id: String(name.dropLast(".jsonl".count)), url: url, modifiedAt: $0)
                    }
                }
                .sorted { $0.modifiedAt > $1.modifiedAt }
            guard let cwd = files.prefix(cwdTries).lazy.compactMap({ cwd(in: $0.url) }).first else { return nil }
            return Folder(cwd: cwd, files: files)
        }
    }

    /// Groups folders under their project, as the live list does: a worktree joins its
    /// repository. A review's or a weekly report's session is read on its own page, and a
    /// folder that is gone cannot be resumed in, so neither is listed.
    public static func projects(
        _ folders: [Folder],
        lookup: (String) -> ProjectInfo = { ProjectInfo.lookup(cwd: $0) },
        exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> [Project] {
        var byRoot: [String: [Entry]] = [:]
        for folder in folders where exists(folder.cwd) {
            let project = lookup(folder.cwd)
            guard project.review == nil, project.weekly == nil else { continue }
            byRoot[project.root, default: []] += folder.files.map { Entry(file: $0, cwd: folder.cwd, project: project) }
        }
        return byRoot
            .map { Project(id: $0.key, entries: $0.value.sorted { $0.file.modifiedAt > $1.file.modifiedAt }) }
            .sorted { $0.latest > $1.latest }
    }

    /// The file as an ended session, ended when it was last written; nil when nothing was
    /// ever asked in it, such as a session opened and left.
    public static func session(_ entry: Entry) -> Session? {
        guard var summary = Transcript.read(entry.file.url) else { return nil }
        // Claude Code writes `last-prompt` only now and then; the last prompt heard stands in.
        if summary.lastPrompt == nil { summary.lastPrompt = summary.turns.last?.prompt }
        guard summary.title != nil || summary.customTitle != nil || summary.lastPrompt != nil else { return nil }
        let ended = summary.modifiedAt
        return Session(id: entry.file.id, pid: 0, cwd: entry.cwd, project: entry.project,
                       startedAt: ended, state: .idle, stateSince: ended, endedAt: ended, transcript: summary)
    }

    /// One row of a project's 已关闭 card: a session AgentBell saw close, or one only
    /// Claude Code's file still holds, read once its page shows.
    public enum Closed: Sendable, Equatable {
        case seen(Session)
        case saved(Entry)

        public var id: String {
            switch self {
            case .seen(let session): session.id
            case .saved(let entry): entry.file.id
            }
        }

        public var date: Date {
            switch self {
            case .seen(let session): session.endedAt ?? session.stateSince
            case .saved(let entry): entry.file.modifiedAt
            }
        }

        public var saved: Entry? {
            if case .saved(let entry) = self { return entry }
            return nil
        }
    }

    /// A project's closed sessions as one list, newest first. A session AgentBell saw close
    /// stands for its own file: it is the same session, known already.
    public static func closed(seen: [Session], saved: [Entry]) -> [Closed] {
        let seenIDs = Set(seen.map(\.id))
        let rest = saved.filter { !seenIDs.contains($0.file.id) }
        return (seen.map(Closed.seen) + rest.map(Closed.saved)).sorted { $0.date > $1.date }
    }

    /// The heading a day's sessions go under: 今天, 昨天, else the date and weekday.
    public static func dayTitle(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "今天" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) { return "昨天" }
        let parts = calendar.dateComponents([.month, .day, .weekday], from: date)
        let weekdays = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]
        return "\(parts.month ?? 0)月\(parts.day ?? 0)日 \(weekdays[((parts.weekday ?? 1) - 1) % 7])"
    }

    /// The directory the session started in, from the first line that says it.
    static func cwd(in url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: headBytes)) ?? Data()
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") where line.contains("\"cwd\"") {
            if let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
               let cwd = object["cwd"] as? String, !cwd.isEmpty {
                return cwd
            }
        }
        return nil
    }
}
