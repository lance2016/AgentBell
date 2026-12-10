import Foundation
import Testing
@testable import BellCore

struct DevStatsTests {
    let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }()

    // MARK: Lines

    /// `2026-12-07` (a Monday) at `time` in Shanghai, as a transcript writes it.
    func stamp(_ time: String, day: String = "2026-12-07") -> String {
        let local = ISO8601DateFormatter()
        local.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        local.formatOptions = [.withFullDate, .withFullTime, .withColonSeparatorInTime]
        let date = local.date(from: "\(day)T\(time):00+08:00")!
        return ISO8601DateFormatter.withFraction.string(from: date)
    }

    func prompt(_ text: String, at time: String, day: String = "2026-12-07", extra: String = "") -> String {
        #"{"type":"user","cwd":"/work/app","timestamp":"\#(stamp(time, day: day))"\#(extra),"message":{"role":"user","content":"\#(text)"}}"#
    }

    func toolResult(at time: String) -> String {
        #"{"type":"user","timestamp":"\#(stamp(time))","message":{"role":"user","content":[{"type":"tool_result","content":"ok"}]}}"#
    }

    func reply(_ id: String, at time: String, input: Int = 10, written: Int = 0, read: Int = 0, output: Int = 5) -> String {
        #"{"type":"assistant","timestamp":"\#(stamp(time))","message":{"id":"\#(id)","content":[{"type":"text","text":"done"}],"usage":{"input_tokens":\#(input),"cache_creation_input_tokens":\#(written),"cache_read_input_tokens":\#(read),"output_tokens":\#(output)}}}"#
    }

    func claude(_ lines: [String]) -> SessionTally {
        SessionTallyReader.claude(Data(lines.joined(separator: "\n").utf8), calendar: calendar)
    }

    func date(_ time: String, day: String = "2026-12-07") -> Date {
        ISO8601DateFormatter.withFraction.date(from: stamp(time, day: day))!
    }

    // MARK: Claude Code

    @Test func countsOnlyTypedPrompts() {
        let tally = claude([
            prompt("fix the build", at: "10:00"),
            toolResult(at: "10:01"),
            prompt("<task-notification>done</task-notification>", at: "10:02"),
            prompt("[Request interrupted by user]", at: "10:03"),
            prompt("hidden", at: "10:04", extra: #","isMeta":true"#),
            prompt("<command-name>/clear</command-name>", at: "10:05"),
            prompt("and the tests", at: "11:30"),
        ])
        let day = tally.days["2026-12-07"]!
        #expect(tally.cwd == "/work/app")
        #expect(day.prompts == 2)
        #expect(day.hours[10] == 1)
        #expect(day.hours[11] == 1)
    }

    @Test func countsEachReplysTokensOnceWithTheCacheAsInput() {
        let tally = claude([
            prompt("go", at: "10:00"),
            reply("msg_1", at: "10:01", input: 2, written: 100, read: 300, output: 40),
            reply("msg_1", at: "10:01", input: 2, written: 100, read: 300, output: 40),
            reply("msg_2", at: "10:02", input: 1, read: 400, output: 10),
        ])
        let day = tally.days["2026-12-07"]!
        #expect(day.input == 402 + 401)
        #expect(day.cached == 700)
        #expect(day.output == 50)
    }

    @Test func busyRunsFromAPromptToItsLastLineAndBreaksOnLongGaps() {
        let tally = claude([
            prompt("go", at: "10:00"),
            reply("a", at: "10:12"),
            // The user reads for a while: not work.
            prompt("next", at: "10:40"),
            reply("b", at: "10:41"),
            // A line long after the last is a new stretch, not the time between.
            reply("c", at: "12:00"),
        ])
        let day = tally.days["2026-12-07"]!
        let slot = { (time: String) in StatsDay.slot(date(time), calendar: calendar) }
        #expect(day.isBusy(slot("10:00")) && day.isBusy(slot("10:05")) && day.isBusy(slot("10:10")))
        #expect(!day.isBusy(slot("10:20")) && !day.isBusy(slot("10:30")))
        #expect(day.isBusy(slot("10:40")))
        #expect(!day.isBusy(slot("11:00")))
        #expect(day.isBusy(slot("12:00")))
        #expect(day.busySlots == 3 + 1 + 1)
    }

    @Test func workPastMidnightCountsOnBothDays() {
        let tally = claude([
            prompt("late", at: "23:55"),
            #"{"type":"assistant","timestamp":"\#(stamp("00:10", day: "2026-12-08"))","message":{"id":"x","content":[]}}"#,
        ])
        #expect(tally.days["2026-12-07"]?.busySlots == 1)
        #expect(tally.days["2026-12-08"]?.busySlots == 3)
    }

    @Test func busyStepsThroughDaysThatGainOrLoseAnHour() throws {
        var newYork = Calendar(identifier: .gregorian)
        newYork.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        let at = { (month: Int, day: Int, hour: Int, minute: Int) in
            newYork.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
        }
        var tally = SessionTally()
        // Clocks go back on 1 November 2026 and forward on 8 March 2026.
        tally.markBusy(from: at(11, 1, 10, 0), to: at(11, 1, 10, 20), calendar: newYork)
        #expect(tally.days["2026-11-01"]?.busySlots == 5)
        tally.markBusy(from: at(3, 8, 10, 0), to: at(3, 8, 10, 30), calendar: newYork)
        #expect(tally.days["2026-03-08"]?.busySlots == 7)
    }

    // MARK: Codex

    func codexLine(_ time: String, _ type: String, _ payload: String) -> String {
        #"{"timestamp":"\#(stamp(time))","type":"\#(type)","payload":\#(payload)}"#
    }

    @Test func codexCountsUserAndExecTurnsAndTokenGrowth() {
        let lines = [
            codexLine("09:00", "session_meta", #"{"cwd":"/work/api"}"#),
            codexLine("09:00", "event_msg", #"{"type":"task_started","turn_attribution":{"turn_trigger":"user"}}"#),
            codexLine("09:01", "event_msg", #"{"type":"token_count","info":{"total_token_usage":{"input_tokens":1000,"cached_input_tokens":600,"output_tokens":50}}}"#),
            // The same total reported again adds nothing.
            codexLine("09:02", "event_msg", #"{"type":"token_count","info":{"total_token_usage":{"input_tokens":1000,"cached_input_tokens":600,"output_tokens":50}}}"#),
            codexLine("09:03", "event_msg", #"{"type":"task_started","turn_attribution":{"turn_trigger":"agent"}}"#),
            codexLine("09:04", "event_msg", #"{"type":"task_started","turn_attribution":{"turn_trigger":"exec"}}"#),
            codexLine("09:05", "event_msg", #"{"type":"token_count","info":{"total_token_usage":{"input_tokens":1500,"cached_input_tokens":900,"output_tokens":80}}}"#),
            codexLine("09:06", "event_msg", #"{"type":"token_count","info":null}"#),
        ]
        let tally = SessionTallyReader.codex(Data(lines.joined(separator: "\n").utf8), calendar: calendar)
        let day = tally.days["2026-12-07"]!
        #expect(tally.cwd == "/work/api")
        #expect(day.prompts == 2)
        #expect(day.input == 1500)
        #expect(day.cached == 900)
        #expect(day.output == 80)
        #expect(day.busySlots == 2)
    }

    // MARK: Ledger

    func folders() throws -> StatsScanner.Folders {
        let made = FileManager.default.temporaryDirectory.appendingPathComponent("stats-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
        // The paths a directory listing gives: `/private/var`, not `/var`.
        let root = URL(fileURLWithPath: String(cString: realpath(made.path, nil)))
        let folders = StatsScanner.Folders(claudeProjects: root.appendingPathComponent("projects"),
                                           codexSessions: root.appendingPathComponent("codex"))
        try FileManager.default.createDirectory(at: folders.claudeProjects, withIntermediateDirectories: true)
        return folders
    }

    func write(_ lines: [String], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    @Test func ledgerKeepsSessionsWhoseFilesAreGoneAndCountsSubagentsTokensOnly() throws {
        let folders = try folders()
        let session = folders.claudeProjects.appendingPathComponent("-work-app/s1.jsonl")
        let subagent = folders.claudeProjects.appendingPathComponent("-work-app/s1/subagents/agent-1.jsonl")
        let codex = folders.codexSessions.appendingPathComponent("2026/12/08/rollout-1.jsonl")
        try write([prompt("go", at: "10:00"), reply("a", at: "10:05")], to: session)
        try write([prompt("look around", at: "10:01"), reply("b", at: "10:02", input: 7, output: 3)], to: subagent)
        try write([codexLine("09:00", "session_meta", #"{"cwd":"/tmp/scratch"}"#),
                   codexLine("09:00", "event_msg", #"{"type":"task_started"}"#)], to: codex)
        let project = { (cwd: String) in StatsProject.root(cwd: cwd, lookup: { $0 }) }

        let ledger = StatsScanner.update(StatsLedger(), folders: folders, calendar: calendar, project: project)
        #expect(ledger.entries.count == 3)
        #expect(ledger.entries[session.path]?.days["2026-12-07"]?.prompts == 1)
        let helper = try #require(ledger.entries[subagent.path]?.days["2026-12-07"])
        #expect(helper.prompts == 0 && helper.busySlots == 0 && helper.output == 3)
        // A temporary folder is not counted, but remembered so it is not read again.
        #expect(ledger.entries[codex.path]?.project == nil)
        #expect(ledger.entries[codex.path]?.days.isEmpty == true)

        try FileManager.default.removeItem(at: session)
        let later = StatsScanner.update(ledger, folders: folders, calendar: calendar, project: project)
        #expect(later.entries[session.path] == ledger.entries[session.path])

        let saved = FileManager.default.temporaryDirectory.appendingPathComponent("ledger-\(UUID().uuidString).json")
        try later.save(saved)
        #expect(StatsLedger.load(saved) == later)
    }

    @Test func anUnreadableLedgerIsMovedAsideNotOverwritten() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ledger-\(UUID().uuidString)")
        let url = folder.appendingPathComponent("ledger.json")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("{not json".utf8).write(to: url)
        #expect(StatsLedger.load(url) == StatsLedger())
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(names.count == 1 && names[0].hasPrefix("ledger.bad-"))
    }

    @Test func projectRootSkipsTemporaryFoldersAndFindsARemovedWorktreesRepository() {
        #expect(StatsProject.root(cwd: "/private/tmp/x", lookup: { $0 }) == nil)
        #expect(StatsProject.root(cwd: "/tmp", lookup: { $0 }) == nil)
        #expect(StatsProject.root(cwd: "/Users/zhangsan/Library/Application Support/AgentBell/小结/A1",
                                  support: "/Users/zhangsan/Library/Application Support/AgentBell", lookup: { $0 }) == nil)
        #expect(StatsProject.root(cwd: "/work/app/.claude/worktrees/feat", lookup: { $0 }) == "/work/app")
        #expect(StatsProject.root(cwd: "/work/app/src", lookup: { _ in "/work/app" }) == "/work/app")
    }

    // MARK: Report

    func entry(_ project: String, agent: StatsLedger.Agent = .claude, subagent: Bool = false,
               _ days: [String: UsageTally]) -> StatsLedger.Entry {
        StatsLedger.Entry(agent: agent, project: project, subagent: subagent, size: 1, modified: .distantPast, days: days)
    }

    func tally(prompts: Int = 0, hour: Int = 10, busy: ClosedRange<Int>? = nil, output: Int = 0) -> UsageTally {
        var tally = UsageTally()
        for _ in 0..<prompts { tally.countPrompt(hour: hour) }
        busy?.forEach { tally.markBusy($0) }
        tally.output = output
        return tally
    }

    @Test func reportAddsUpWorkAndFindsTheMostSessionsAtOnce() {
        let ledger = StatsLedger(entries: [
            "a": entry("/work/app", ["2026-12-07": tally(prompts: 2, busy: 120...131, output: 100)]),
            "b": entry("/work/app", agent: .codex, ["2026-12-07": tally(prompts: 1, hour: 22, busy: 126...137)]),
            "c": entry("/work/api", ["2026-12-08": tally(prompts: 1, busy: 10...10)]),
            "helper": entry("/work/app", subagent: true, ["2026-12-07": tally(output: 40)]),
            "outside": entry("/work/old", ["2026-11-01": tally(prompts: 9)]),
        ])
        let week = DateInterval(start: date("00:00"), end: date("00:00", day: "2026-12-14"))
        let report = DevReport.build(ledger, interval: week, calendar: calendar)

        #expect(report.days.count == 7)
        let monday = report.days[0]
        #expect(monday.claudePrompts == 2 && monday.codexPrompts == 1)
        #expect(monday.sessions == 2)
        #expect(monday.projects == 1)
        #expect(monday.busyMinutes == 24 * 5)
        #expect(monday.activeMinutes == 18 * 5)
        #expect(monday.peak == 2)
        #expect(monday.output == 140)
        #expect(report.heat[0][10] == 2 && report.heat[0][22] == 1 && report.heat[1][10] == 1)
        #expect(report.totals.sessions == 3)
        #expect(report.totals.projects == 2)
        #expect(report.totals.activeDays == 2)
        #expect(report.projects.map(\.name) == ["app", "api"])
        #expect(report.projects[0].sessions == 2)
        #expect(report.busiest?.date == monday.date)
        #expect(report.busiest?.concurrency[130] == 2)
    }

    @Test func previousPeriodLinesUpWithTheDaysShownSoFar() {
        let week = DateInterval(start: date("00:00"), end: date("00:00", day: "2026-12-14"))
        let wednesdayNoon = date("12:00", day: "2026-12-09")
        let before = DevReport.previous(week, now: wednesdayNoon, isMonth: false, calendar: calendar)
        #expect(before.start == date("00:00", day: "2026-11-30"))
        #expect(before.end == date("00:00", day: "2026-12-03"))

        // The 29th of a 31-day month lines up with the whole of a shorter one before.
        let march = DateInterval(start: date("00:00", day: "2027-03-01"), end: date("00:00", day: "2027-04-01"))
        let late = DevReport.previous(march, now: date("12:00", day: "2027-03-29"), isMonth: true, calendar: calendar)
        #expect(late == DateInterval(start: date("00:00", day: "2027-02-01"), end: date("00:00", day: "2027-03-01")))
        let early = DevReport.previous(march, now: date("12:00", day: "2027-03-10"), isMonth: true, calendar: calendar)
        #expect(early.end == date("00:00", day: "2027-02-11"))

        let lastWeek = DateInterval(start: date("00:00", day: "2026-11-30"), end: date("00:00"))
        let full = DevReport.previous(lastWeek, now: wednesdayNoon, isMonth: false, calendar: calendar)
        #expect(full == DateInterval(start: date("00:00", day: "2026-11-23"), end: date("00:00", day: "2026-11-30")))
    }

    // MARK: Git

    @Test func gitLogCountsCommitsAndLines() {
        let log = """
        @\(Int(date("10:00").timeIntervalSince1970))

        12\t3\tSources/App.swift
        -\t-\tIcon.png
        @\(Int(date("09:00", day: "2026-12-08").timeIntervalSince1970))

        1\t0\tREADME.md
        """
        let activity = GitActivity.parse(log, calendar: calendar)
        #expect(activity.commits == 2)
        #expect(activity.added == 13 && activity.deleted == 3)
        #expect(activity.commitsByDay == ["2026-12-07": 1, "2026-12-08": 1])
        #expect(GitActivity.authorPattern("li@example.com") == "<li@example.com>")
    }
}
