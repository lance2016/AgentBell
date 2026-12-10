import Foundation
import os

/// - error: something AgentBell set out to do did not happen (a review, a launch, a save).
/// - warning: something went wrong but was covered or will be tried again (Claude Code
///   out of quota, an update check offline, a task folder skipped).
/// - info: what happened that matters later (a start, a session's state, a notice).
/// - debug: the frequent detail (every hook event); in the file only with 详细日志 on.
public enum LogLevel: String, Sendable, CaseIterable, Comparable {
    case debug, info, warning, error

    public static func < (lhs: LogLevel, rhs: LogLevel) -> Bool {
        allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
    }
}

/// AgentBell's log. Each line goes to the system log and to the day's file in
/// `~/Library/Logs/AgentBell`, so it outlives a crash or a restart. It holds what happened
/// and why it failed, never prompts, replies or session titles (DESIGN.md §5).
public struct AppLog: Sendable {
    public static let subsystem = "com.agentbell.AgentBell"

    private let category: String
    private let logger: Logger
    private let store: LogStore?

    public init(_ category: String, store: LogStore? = .shared) {
        self.category = category
        self.logger = Logger(subsystem: Self.subsystem, category: category)
        self.store = store
    }

    /// Settings › 关于 › 开发者 › 详细日志: debug lines go to the file as well.
    public static let verboseKey = "developer.verboseLog"

    /// Too frequent for the file unless asked for, such as every hook event.
    public func debug(_ message: String) {
        let verbose = UserDefaults.standard.bool(forKey: Self.verboseKey)
        let text = LogText.clean(message)
        logger.debug("\(text, privacy: .public)")
        if verbose { store?.write(.debug, category: category, message: text) }
    }

    public func info(_ message: String) {
        let text = LogText.clean(message)
        logger.info("\(text, privacy: .public)")
        store?.write(.info, category: category, message: text)
    }

    public func warning(_ message: String) {
        let text = LogText.clean(message)
        logger.warning("\(text, privacy: .public)")
        store?.write(.warning, category: category, message: text)
    }

    public func error(_ message: String) {
        let text = LogText.clean(message)
        logger.error("\(text, privacy: .public)")
        store?.write(.error, category: category, message: text)
    }

    /// The first 8 characters of a session id: enough to tell sessions apart in a log.
    public static func short(_ id: String) -> String { String(id.prefix(8)) }
}

/// What a log line may hold, and how it is written and read back.
public enum LogText {
    /// Longer than this, and it is not a log line any more.
    static let maxLength = 2000

    /// One line, with the home folder as `~`.
    public static func clean(_ message: String, home: String = NSHomeDirectory()) -> String {
        var text = home.isEmpty ? message : message.replacingOccurrences(of: home, with: "~")
        text = text.split(whereSeparator: \.isNewline).joined(separator: " ⏎ ")
        return text.count > maxLength ? String(text.prefix(maxLength)) + "…" : text
    }

    /// The day's file is `2026-12-01.log`.
    static func dayName(_ date: Date, timeZone: TimeZone = .current) -> String {
        formatter("yyyy-MM-dd", timeZone).string(from: date)
    }

    /// "2026-12-01 10:28:27.095 [info] update: message", the same as an export.
    static func line(_ entry: DiagnosticReport.Line, stamp: DateFormatter) -> String {
        "\(stamp.string(from: entry.date)) [\(entry.level)] \(entry.category): \(entry.message)"
    }

    static func parse(_ line: Substring, stamp: DateFormatter) -> DiagnosticReport.Line? {
        guard line.count > 26, let date = stamp.date(from: String(line.prefix(23))) else { return nil }
        let rest = line.dropFirst(24)
        guard rest.first == "[", let close = rest.firstIndex(of: "]") else { return nil }
        let level = String(rest[rest.index(after: rest.startIndex)..<close])
        let body = rest[close...].dropFirst(2)
        guard let colon = body.range(of: ": ") else { return nil }
        return DiagnosticReport.Line(date: date, level: level, category: String(body[..<colon.lowerBound]),
                                     message: String(body[colon.upperBound...]))
    }

    static func stampFormatter(_ timeZone: TimeZone) -> DateFormatter { formatter(stamp, timeZone) }

    private static let stamp = "yyyy-MM-dd HH:mm:ss.SSS"

    private static func formatter(_ format: String, _ timeZone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = format
        return formatter
    }
}

/// How much log is kept: a week, and never more than a few megabytes.
public struct LogLimits: Sendable, Equatable {
    public var keepDays: Int
    /// All the files together; the oldest go first.
    public var maxTotalBytes: Int64
    /// One day's file. Past it only warnings and errors are written, up to twice as
    /// much, so a runaway loop cannot fill the disk.
    public var maxDayBytes: Int64

    public static let standard = LogLimits(keepDays: 7, maxTotalBytes: 20 << 20, maxDayBytes: 5 << 20)

    public init(keepDays: Int, maxTotalBytes: Int64, maxDayBytes: Int64) {
        self.keepDays = keepDays
        self.maxTotalBytes = maxTotalBytes
        self.maxDayBytes = maxDayBytes
    }

    func accepts(_ level: LogLevel, written: Int64) -> Bool {
        written < maxDayBytes || (level >= .warning && written < maxDayBytes * 2)
    }

    /// Day files to delete: those older than `keepDays`, then the oldest until the rest
    /// fit. Today's file stays; files not named by a day are not the log's.
    func expired(_ files: [(name: String, size: Int64)], today: Date, timeZone: TimeZone = .current) -> [String] {
        let todayName = LogText.dayName(today, timeZone: timeZone) + ".log"
        let oldest = LogText.dayName(today.addingTimeInterval(-Double(keepDays - 1) * 86_400), timeZone: timeZone) + ".log"
        let days = files.filter { LogStore.isDayFile($0.name) }.sorted { $0.name < $1.name }
        var expired = days.filter { $0.name < oldest }.map(\.name)
        var total = days.filter { $0.name >= oldest }.reduce(Int64(0)) { $0 + $1.size }
        for file in days where file.name >= oldest && file.name != todayName && total > maxTotalBytes {
            expired.append(file.name)
            total -= file.size
        }
        return expired
    }
}

/// The day files in `~/Library/Logs/AgentBell`. Writes go out in order on a queue of
/// their own, each one at once, so a crash loses nothing already logged.
public final class LogStore: @unchecked Sendable {
    public static let shared = LogStore(
        directory: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/AgentBell")
    )

    public let directory: URL
    private let limits: LogLimits
    private let now: @Sendable () -> Date
    private let timeZone: TimeZone
    private let queue = DispatchQueue(label: "com.agentbell.AgentBell.log")
    private let stamp: DateFormatter

    // Touched only on `queue`.
    private var day: String?
    private var handle: FileHandle?
    private var written: Int64 = 0
    private var capped = false

    public init(directory: URL, limits: LogLimits = .standard, timeZone: TimeZone = .current,
                now: @escaping @Sendable () -> Date = Date.init) {
        self.directory = directory
        self.limits = limits
        self.timeZone = timeZone
        self.now = now
        stamp = LogText.stampFormatter(timeZone)
    }

    public func write(_ level: LogLevel, category: String, message: String) {
        let date = now()
        queue.async { self.append(DiagnosticReport.Line(date: date, level: level.rawValue, category: category, message: message), level) }
    }

    /// The newest `limit` lines, oldest first, across the kept days.
    public func read(limit: Int = 3000) -> [DiagnosticReport.Line] {
        queue.sync {
            var lines: [DiagnosticReport.Line] = []
            for file in dayFiles().reversed() where lines.count < limit {
                guard let text = try? String(contentsOf: directory.appendingPathComponent(file.name), encoding: .utf8) else { continue }
                let parsed = text.split(whereSeparator: \.isNewline).compactMap { LogText.parse($0, stamp: stamp) }
                lines = parsed.suffix(limit - lines.count) + lines
            }
            return lines
        }
    }

    /// Bytes on disk, all days together.
    public func size() -> Int64 {
        queue.sync { dayFiles().reduce(0) { $0 + $1.size } }
    }

    /// Settings › 关于 › 开发者 › 清空: every day's file. Logging carries on in a new one.
    public func clear() {
        queue.sync {
            close()
            for file in dayFiles() { try? FileManager.default.removeItem(at: directory.appendingPathComponent(file.name)) }
        }
    }

    static func isDayFile(_ name: String) -> Bool {
        name.count == 14 && name.hasSuffix(".log") && name.prefix(10).allSatisfy { $0.isNumber || $0 == "-" }
    }

    private func append(_ entry: DiagnosticReport.Line, _ level: LogLevel) {
        let name = LogText.dayName(entry.date, timeZone: timeZone)
        if name != day { open(name, at: entry.date) }
        guard let handle else { return }
        if !capped && written >= limits.maxDayBytes {
            capped = true
            let note = DiagnosticReport.Line(date: entry.date, level: LogLevel.warning.rawValue, category: "log",
                                             message: "today's log reached its size limit; only warnings and errors until tomorrow")
            emit(note, to: handle)
        }
        guard limits.accepts(level, written: written) else { return }
        emit(entry, to: handle)
    }

    private func emit(_ entry: DiagnosticReport.Line, to handle: FileHandle) {
        let data = Data((LogText.line(entry, stamp: stamp) + "\n").utf8)
        do {
            try handle.write(contentsOf: data)
            written += Int64(data.count)
        } catch {
            close()
        }
    }

    /// A new day: its file, then the old ones pruned. Only the user can read the folder.
    private func open(_ name: String, at date: Date) {
        close()
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let url = directory.appendingPathComponent(name + ".log")
        if !fm.fileExists(atPath: url.path) {
            fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        guard let handle = try? FileHandle(forWritingTo: url), let end = try? handle.seekToEnd() else { return }
        self.handle = handle
        day = name
        written = Int64(end)
        capped = written >= limits.maxDayBytes
        for expired in limits.expired(dayFiles(), today: date, timeZone: timeZone) {
            try? fm.removeItem(at: directory.appendingPathComponent(expired))
        }
    }

    private func close() {
        try? handle?.close()
        handle = nil
        day = nil
    }

    /// Oldest first.
    private func dayFiles() -> [(name: String, size: Int64)] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return urls.map(\.lastPathComponent).filter(Self.isDayFile).sorted().map { name in
            let size = (try? directory.appendingPathComponent(name).resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return (name, Int64(size))
        }
    }
}
