import BellSupport
import Foundation

/// AgentBell's own record of every session file it has read, kept after Claude Code or
/// Codex deletes the file: their files last about a month, monthly and yearly figures
/// need longer. An entry is replaced only when its file changes, and never removed.
public struct StatsLedger: Sendable, Equatable, Codable {
    public enum Agent: String, Sendable, Codable {
        case claude, codex
    }

    public struct Entry: Sendable, Equatable, Codable {
        public var agent: Agent
        /// The project the session worked for: its repository's root, or its folder. Nil
        /// for sessions not counted, such as AgentBell's own reviews and reports.
        public var project: String?
        /// A subagent's file: only its tokens count, its time and prompts are its session's.
        public var subagent: Bool
        public var size: UInt64
        public var modified: Date
        public var days: [String: UsageTally]
    }

    public var version = 1
    /// By file path.
    public var entries: [String: Entry] = [:]

    public init(entries: [String: Entry] = [:]) {
        self.entries = entries
    }

    public static var defaultURL: URL {
        BellPaths.supportDirectory.appendingPathComponent("Stats/ledger.json")
    }

    /// An unreadable file is moved aside as `ledger.bad-<seconds>.json` before starting
    /// over: saving over it would lose every session whose file is gone.
    public static func load(_ url: URL = defaultURL) -> StatsLedger {
        guard let data = try? Data(contentsOf: url) else { return StatsLedger() }
        if let ledger = try? JSONDecoder().decode(StatsLedger.self, from: data) { return ledger }
        let aside = url.deletingLastPathComponent()
            .appendingPathComponent("ledger.bad-\(Int(Date().timeIntervalSince1970)).json")
        try? FileManager.default.moveItem(at: url, to: aside)
        return StatsLedger()
    }

    public func save(_ url: URL = defaultURL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
}

/// Finds the session files and brings the ledger up to date with them.
public enum StatsScanner {
    public struct Folders: Sendable {
        public var claudeProjects: URL
        public var codexSessions: URL

        public init(claudeProjects: URL = Transcript.projectsDirectory,
                    codexSessions: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/sessions")) {
            self.claudeProjects = claudeProjects
            self.codexSessions = codexSessions
        }
    }

    struct Found: Equatable {
        let url: URL
        let agent: StatsLedger.Agent
        let subagent: Bool
    }

    /// Claude Code keeps a session as `<project>/<id>.jsonl` and its subagents under
    /// `<project>/<id>/subagents/`; Codex as `YYYY/MM/DD/rollout-*.jsonl`.
    static func files(in folders: Folders) -> [Found] {
        let fileManager = FileManager.default
        var found: [Found] = []
        let projects = (try? fileManager.contentsOfDirectory(at: folders.claudeProjects, includingPropertiesForKeys: nil)) ?? []
        for project in projects {
            for item in (try? fileManager.contentsOfDirectory(at: project, includingPropertiesForKeys: nil)) ?? [] {
                if item.pathExtension == "jsonl" {
                    found.append(Found(url: item, agent: .claude, subagent: false))
                    continue
                }
                let subagents = item.appendingPathComponent("subagents")
                for file in (try? fileManager.contentsOfDirectory(at: subagents, includingPropertiesForKeys: nil)) ?? []
                where file.pathExtension == "jsonl" {
                    found.append(Found(url: file, agent: .claude, subagent: true))
                }
            }
        }
        if let walker = fileManager.enumerator(at: folders.codexSessions, includingPropertiesForKeys: nil) {
            for case let file as URL in walker
            where file.pathExtension == "jsonl" && file.lastPathComponent.hasPrefix("rollout-") {
                found.append(Found(url: file, agent: .codex, subagent: false))
            }
        }
        return found
    }

    /// Reads the files that are new or changed since the ledger last saw them. A file that
    /// is gone keeps its entry.
    public static func update(
        _ ledger: StatsLedger,
        folders: Folders = Folders(),
        calendar: Calendar = StatsDay.calendar,
        project: (String) -> String? = { StatsProject.root(cwd: $0) }
    ) -> StatsLedger {
        var ledger = ledger
        for file in files(in: folders) {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.url.path),
                  let modified = attributes[.modificationDate] as? Date
            else { continue }
            let size = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
            let path = file.url.path
            if let known = ledger.entries[path], known.size == size,
               abs(known.modified.timeIntervalSince(modified)) < 0.001 { continue }
            // The first run reads every file: free each one's decoded lines before the next.
            let read = autoreleasepool {
                file.agent == .claude
                    ? SessionTallyReader.claude(file.url, calendar: calendar)
                    : SessionTallyReader.codex(file.url, calendar: calendar)
            }
            guard let read else { continue }
            let root = read.cwd.flatMap(project)
            // A session not counted keeps only its size and date, so it is not read again.
            let days = root == nil ? [:] : file.subagent ? read.days.mapValues(\.tokensOnly) : read.days
            ledger.entries[path] = StatsLedger.Entry(
                agent: file.agent, project: root, subagent: file.subagent,
                size: size, modified: modified, days: days.filter { !$0.value.isEmpty })
        }
        return ledger
    }
}

/// Which project a session's folder counts towards.
public enum StatsProject {
    static let temporaryFolders = ["/tmp/", "/private/tmp/", "/var/folders/", "/private/var/folders/"]

    /// Nil for folders whose sessions are not the user's own work: AgentBell's own, run in
    /// its support folder (reviews, reports, task summaries), and temporary folders.
    public static func root(cwd: String) -> String? {
        root(cwd: cwd, lookup: { ProjectInfo.lookup(cwd: $0).root })
    }

    static func root(cwd: String, support: String = BellPaths.supportDirectory.path,
                     lookup: (String) -> String) -> String? {
        let excluded = temporaryFolders + [support + "/"]
        if excluded.contains(where: { (cwd + "/").hasPrefix($0) }) { return nil }
        let root = lookup(cwd)
        // A worktree Claude Code made and has since removed: its repository is above it.
        if root == cwd, let range = cwd.range(of: "/.claude/worktrees/") {
            return String(cwd[..<range.lowerBound])
        }
        return root
    }
}
