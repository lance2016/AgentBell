import Foundation
import Testing
@testable import BellCore
@testable import BellSupport

struct AppLogTests {
    private let utc = TimeZone(identifier: "UTC")!
    private let day: TimeInterval = 86_400
    /// 2026-12-01 10:00 UTC.
    private let monday = Date(timeIntervalSince1970: 1_796_119_200)

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("AppLogTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func names(_ url: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: url.path).sorted()
    }

    @Test func cleansALineForTheFile() {
        #expect(LogText.clean("failed at /Users/me/work/a.swift", home: "/Users/me") == "failed at ~/work/a.swift")
        #expect(LogText.clean("first\nsecond\r\n\nthird", home: "") == "first ⏎ second ⏎ third")
        #expect(LogText.clean(String(repeating: "x", count: 3000), home: "").count == LogText.maxLength + 1)
    }

    @Test func readsBackWhatItWrote() throws {
        let url = try folder()
        let store = LogStore(directory: url, timeZone: utc, now: { [monday] in monday })
        store.write(.info, category: "update", message: "check latest=2.5.0")
        store.write(.error, category: "claude", message: "review failed: Claude Code 出错：Prompt is too long")
        let lines = store.read()
        #expect(lines.map(\.level) == ["info", "error"])
        #expect(lines[1].category == "claude")
        #expect(lines[1].message == "review failed: Claude Code 出错：Prompt is too long")
        #expect(lines[0].date == monday)
        #expect(try names(url) == ["2026-12-01.log"])
        #expect(store.read(limit: 1).map(\.level) == ["error"])
    }

    @Test func startsANewFileEachDayAndReadsAcrossThem() throws {
        let url = try folder()
        let clock = Clock(monday)
        let store = LogStore(directory: url, timeZone: utc, now: { clock.now })
        store.write(.info, category: "a", message: "one")
        clock.now = monday.addingTimeInterval(day)
        store.write(.info, category: "a", message: "two")
        #expect(store.read().map(\.message) == ["one", "two"])
        #expect(try names(url) == ["2026-12-01.log", "2026-12-02.log"])
    }

    @Test func dropsDaysPastTheWeekAndTheOldestPastTheSize() {
        let limits = LogLimits(keepDays: 7, maxTotalBytes: 100, maxDayBytes: 50)
        let files: [(name: String, size: Int64)] = [
            ("2026-11-20.log", 10), ("2026-11-25.log", 40), ("2026-11-28.log", 40),
            ("2026-11-30.log", 30), ("2026-12-01.log", 20), ("notes.txt", 999),
        ]
        // 11-20 is past the week. The rest are 130 bytes; without 11-25 they are 90, under the limit.
        #expect(limits.expired(files, today: monday, timeZone: utc) == ["2026-11-20.log", "2026-11-25.log"])
        let tighter = LogLimits(keepDays: 7, maxTotalBytes: 60, maxDayBytes: 50)
        #expect(tighter.expired(files, today: monday, timeZone: utc) == ["2026-11-20.log", "2026-11-25.log", "2026-11-28.log"])
    }

    @Test func neverDropsTodayForTheSize() {
        let limits = LogLimits(keepDays: 7, maxTotalBytes: 10, maxDayBytes: 50)
        #expect(limits.expired([("2026-12-01.log", 40)], today: monday, timeZone: utc).isEmpty)
    }

    @Test func ordersLevels() {
        // Spelled out: Swift Testing's Issue.Severity also has .warning and .error.
        #expect(LogLevel.debug < LogLevel.info && LogLevel.info < LogLevel.warning && LogLevel.warning < LogLevel.error)
    }

    @Test func pastTheDayLimitKeepsOnlyWarningsAndErrors() throws {
        let url = try folder()
        let store = LogStore(directory: url, limits: LogLimits(keepDays: 7, maxTotalBytes: 1 << 20, maxDayBytes: 200),
                             timeZone: utc, now: { [monday] in monday })
        for index in 0..<10 { store.write(.info, category: "loop", message: "tick \(index)") }
        store.write(.debug, category: "loop", message: "detail")
        store.write(.warning, category: "loop", message: "retrying")
        store.write(.error, category: "loop", message: "still failing")
        let lines = store.read()
        #expect(lines.filter { $0.category == "log" }.count == 1)
        #expect(lines.suffix(2).map(\.message) == ["retrying", "still failing"])
        #expect(lines.filter { $0.category == "loop" && $0.level == "info" }.count < 10)
        // Errors stop too at twice the limit.
        for _ in 0..<20 { store.write(.error, category: "loop", message: "still failing") }
        #expect(store.size() < 400 + 100)
    }

    @Test func clearsEveryDayAndCarriesOn() throws {
        let url = try folder()
        try Data("x\n".utf8).write(to: url.appendingPathComponent("2026-11-30.log"))
        try Data("keep".utf8).write(to: url.appendingPathComponent("notes.txt"))
        let store = LogStore(directory: url, timeZone: utc, now: { [monday] in monday })
        store.write(.info, category: "a", message: "before")
        store.clear()
        #expect(try names(url) == ["notes.txt"])
        store.write(.info, category: "a", message: "after")
        #expect(store.read().map(\.message) == ["after"])
    }

    @Test func logsSessionChangesNotEveryEvent() {
        let project = ProjectInfo(root: "/p", branch: nil)
        func session(_ id: String, _ state: RoundState, ended: Bool = false, detail: String? = nil) -> Session {
            Session(id: id, pid: 1, cwd: "/p", project: project, startedAt: monday, state: state, stateSince: monday,
                    detail: detail, endedAt: ended ? monday : nil)
        }
        let before = ["aaaaaaaa-1": session("aaaaaaaa-1", .working), "bbbbbbbb-2": session("bbbbbbbb-2", .working),
                      "cccccccc-3": session("cccccccc-3", .idle), "dddddddd-4": session("dddddddd-4", .working)]
        let after = ["aaaaaaaa-1": session("aaaaaaaa-1", .waiting), "bbbbbbbb-2": session("bbbbbbbb-2", .working),
                     "cccccccc-3": session("cccccccc-3", .idle, ended: true),
                     "dddddddd-4": session("dddddddd-4", .failed, detail: "rate_limit"),
                     "eeeeeeee-5": session("eeeeeeee-5", .working)]
        #expect(SessionLog.changes(from: before, to: after) == [
            "session aaaaaaaa working → waiting",
            "session cccccccc ended",
            "session dddddddd working → failed",
            "session eeeeeeee appeared (working)",
        ])
        #expect(SessionLog.changes(from: after, to: [:]).count == 5)
    }
}

private final class Clock: @unchecked Sendable {
    var now: Date
    init(_ now: Date) { self.now = now }
}
