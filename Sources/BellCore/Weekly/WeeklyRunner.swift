import BellSupport
import Foundation

public struct WeeklyOutcome: Sendable {
    public let report: String
    /// Claude's session, for `claude --resume`; nil when the CLI did not report one.
    public let sessionID: String?
    /// The folder the session ran in, kept so it can be resumed there.
    public let workspace: URL
}

/// Writes a weekly report with Claude from the week's sessions, in the background.
public enum WeeklyRunner {
    public static let defaultTemplate = """
    根据下面我在 Claude Code 里的会话记录，用简体中文写一份{{period}}工作周报（{{days}}）。
    严格按下面的格式输出 Markdown，不要加标题、开场白或其他小节：

    1. {{period}}工作进展：
       a. ……
       b. ……
    2. 风险同步：

    | 风险 | 应对方案 |
    | --- | --- |
    | a. …… | a. …… |
    | b. …… | b. …… |

    3. {{next_period}}工作计划：
       a. ……
       b. ……
       c. ……

    要求：
    - 工作进展按事情归纳，把零散的提问合并成几件事；每条写清做了什么、结果如何，开头标出项目名。不要逐条复述对话。
    - 风险只写会话记录里有依据的，每行一条风险配它的应对方案，两列用同一个字母编号；没有就在表格里写一行「无」。
    - 工作计划从还没做完的事和提到的下一步推断，条数按实际来，不用凑满。
    """

    public static let monthlyTemplate = """
    根据下面这个月的工作记录，用简体中文写一份{{period}}工作月报（{{days}}）。
    严格按下面的格式输出 Markdown，不要加标题、开场白或其他小节：

    1. {{period}}主要工作：
       a. ……
       b. ……
    2. 问题和风险：
       a. ……
    3. {{next_period}}计划：
       a. ……

    要求：
    - 主要工作按事情归纳，一件事一条，写清做了什么、结果如何，开头标出项目名。不要按周流水账。
    - 问题和风险只写记录里有依据的；没有就写「无」。
    - 计划从还没做完的事、没处理的问题和提到的下一步推断，条数按实际来。
    """

    /// The folders report sessions run in, one each. Named so a resumed session lists
    /// under 周报.
    public static var sessionsRoot: URL {
        BellPaths.supportDirectory.appendingPathComponent("周报", isDirectory: true)
    }

    public static func isReportSession(_ path: String) -> Bool {
        isReportSession(path, root: sessionsRoot.path)
    }

    static func isReportSession(_ path: String, root: String) -> Bool {
        let root = URL(fileURLWithPath: root).standardizedFileURL.resolvingSymlinksInPath().path + "/"
        return URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path.hasPrefix(root)
    }

    public static func prompt(template: String, period: WeeklyPeriod, days: String) -> String {
        let text = template.trimmingCharacters(in: .whitespacesAndNewlines)
        return (text.isEmpty ? (period.isMonth ? monthlyTemplate : defaultTemplate) : text)
            .replacingOccurrences(of: "{{next_period}}", with: period.nextTitle)
            .replacingOccurrences(of: "{{period}}", with: period.title)
            .replacingOccurrences(of: "{{days}}", with: days)
    }

    /// `context` says what the material holds; `kind` is 周报 or 月报.
    public static func run(
        material: String, prompt: String, days: String, claude: URL, model: ClaudeModel,
        context: String = ReportMaterial.context, kind: String = "周报"
    ) async throws -> WeeklyOutcome {
        try await run(material: material, prompt: prompt, days: days, claude: claude, model: model,
                      context: context, kind: kind, root: sessionsRoot)
    }

    /// Claude gets no tools: everything it needs is in its input.
    static func run(
        material: String, prompt: String, days: String, claude: URL, model: ClaudeModel,
        context: String = ReportMaterial.context, kind: String = "周报", root: URL
    ) async throws -> WeeklyOutcome {
        let workspace = try BackgroundClaude.makeWorkspace(in: root)
        let firstLine = prompt.split(separator: "\n").first.map { $0.trimmingCharacters(in: .whitespaces) }
        do {
            try WeeklyCheckout(days: days, prompt: firstLine, kind: kind).write(in: workspace)
            let answer = try await BackgroundClaude.run(
                purpose: kind == "周报" ? "weekly report" : "monthly report", claude: claude, input: Data([prompt, context, material].joined(separator: "\n\n").utf8),
                inputFile: workspace.appendingPathComponent("weekly-input.txt"), in: workspace, tools: [],
                model: model, timeoutMessage: "Claude Code 写\(kind)超时，请稍后重试。"
            )
            return WeeklyOutcome(report: answer.text, sessionID: answer.sessionID, workspace: workspace)
        } catch {
            try? FileManager.default.removeItem(at: workspace)
            throw error
        }
    }

    /// Rewrites a finished report as `request` asks, usually shorter. Only the report is
    /// sent, not the period's material: the request is about its form, and the user may
    /// have edited it since. The run's folder is removed afterwards; the report keeps the
    /// session that wrote it.
    public static func revise(
        report: String, request: String, kind: String, claude: URL, model: ClaudeModel
    ) async throws -> String {
        try await revise(report: report, request: request, kind: kind, claude: claude, model: model,
                         root: sessionsRoot)
    }

    static func revise(
        report: String, request: String, kind: String, claude: URL, model: ClaudeModel, root: URL
    ) async throws -> String {
        let workspace = try BackgroundClaude.makeWorkspace(in: root)
        defer { try? FileManager.default.removeItem(at: workspace) }
        let input = """
        下面是一份已经写好的\(kind)，请按我的要求改写它。

        要求：\(request.trimmingCharacters(in: .whitespacesAndNewlines))

        不要编造\(kind)里没有的内容。保持原来的小节和编号格式，除非要求里另有说法。
        最终回复只写改写后的\(kind)正文（Markdown），不要加开场白或说明。

        ---

        \(report)
        """
        let answer = try await BackgroundClaude.run(
            purpose: kind == "周报" ? "weekly report revision" : "monthly report revision", claude: claude,
            input: Data(input.utf8), inputFile: workspace.appendingPathComponent("revise-input.txt"),
            in: workspace, tools: [], model: model, timeoutMessage: "Claude Code 改写\(kind)超时，请稍后重试。"
        )
        return answer.text
    }

    /// Removes a report's session folder. Only folders `run` made are touched.
    public static func discardWorkspace(_ workspace: URL) {
        BackgroundClaude.discardWorkspace(workspace, root: sessionsRoot)
    }
}

/// A finished weekly report, kept as `report.md` and `record.json` in a folder of its own.
public struct WeeklyRecord: Sendable, Equatable, Codable, Identifiable {
    public let id: String
    public let period: WeeklyPeriod
    public let start: Date
    public let end: Date
    public let model: ClaudeModel
    public let sessionCount: Int
    public let turnCount: Int
    public let startedAt: Date
    public let finishedAt: Date
    /// Claude's session, for `claude --resume`.
    public let sessionID: String?
    /// The folder the session ran in.
    public let workspace: String
    /// Where the record is kept. Not stored: the folder may be moved.
    public internal(set) var folder = URL(fileURLWithPath: "/")

    private enum CodingKeys: String, CodingKey {
        case id, period, start, end, model, sessionCount, turnCount, startedAt, finishedAt, sessionID, workspace
    }

    public init(id: String, period: WeeklyPeriod, interval: DateInterval, model: ClaudeModel,
                material: WeeklyMaterial, outcome: WeeklyOutcome, startedAt: Date, finishedAt: Date = Date()) {
        self.id = id
        self.period = period
        start = interval.start
        end = interval.end
        self.model = model
        sessionCount = material.sessionCount
        turnCount = material.turnCount
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        sessionID = outcome.sessionID
        workspace = outcome.workspace.path
    }

    public var days: String { WeeklyPeriod.days(DateInterval(start: start, end: end)) }
    public var title: String { "\(period.kind) \(days)" }
    public var reportURL: URL { folder.appendingPathComponent(WeeklyArchive.reportName) }
}

/// The folder finished reports are saved in, one subfolder each.
public struct WeeklyArchive: Sendable {
    public let root: URL

    public static let reportName = "report.md"
    static let recordName = "record.json"

    public static var defaultRoot: URL {
        BellPaths.supportDirectory.appendingPathComponent("Weekly Reports", isDirectory: true)
    }

    public init(root: URL = defaultRoot) {
        self.root = root
    }

    /// Newest first. Folders without a readable record are skipped.
    public func load() -> [WeeklyRecord] {
        let folders = (try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        )) ?? []
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return folders.compactMap { folder -> WeeklyRecord? in
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(Self.recordName)),
                  var record = try? decoder.decode(WeeklyRecord.self, from: data) else { return nil }
            record.folder = folder
            return record
        }
        .sorted { $0.finishedAt > $1.finishedAt }
    }

    /// Writes the report and its record into a new folder named so Finder sorts by time.
    public func save(_ record: WeeklyRecord, report: String) throws -> WeeklyRecord {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HHmmss"
        var saved = record
        saved.folder = root.appendingPathComponent("\(formatter.string(from: record.finishedAt)) 周报", isDirectory: true)
        try FileManager.default.createDirectory(at: saved.folder, withIntermediateDirectories: false)
        do {
            try write(report, to: saved)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(saved).write(to: saved.folder.appendingPathComponent(Self.recordName), options: .atomic)
        } catch {
            try? FileManager.default.removeItem(at: saved.folder)
            throw error
        }
        return saved
    }

    public func report(_ record: WeeklyRecord) -> String? {
        try? String(contentsOf: record.reportURL, encoding: .utf8)
    }

    /// Saves an edit of the report.
    public func write(_ report: String, to record: WeeklyRecord) throws {
        try Data(report.utf8).write(to: record.reportURL, options: .atomic)
    }

    public func delete(_ record: WeeklyRecord) throws {
        try FileManager.default.removeItem(at: record.folder)
    }
}
