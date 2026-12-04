import Foundation
import Testing
@testable import BellCore

struct DailyReminderTests {
    let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }()

    /// 2026-12-01 is a Tuesday, 2026-12-05 a Saturday.
    func at(_ hour: Int, _ minute: Int, on day: Int = 1) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    func reminder(_ title: String = "点外卖", hour: Int = 11, minute: Int = 30,
                  repeats: DailyReminder.Repeat = .workdays, enabled: Bool = true) -> DailyReminder {
        DailyReminder(title: title, hour: hour, minute: minute, repeats: repeats, enabled: enabled)
    }

    @Test func dueFromItsTimeForAWhile() {
        let lunch = reminder()
        #expect(DailyReminder.due([lunch], now: at(11, 29), sent: [], calendar: calendar).isEmpty)
        #expect(DailyReminder.due([lunch], now: at(11, 30), sent: [], calendar: calendar).map(\.reminder.id) == [lunch.id])
        #expect(DailyReminder.due([lunch], now: at(11, 44), sent: [], calendar: calendar).map(\.reminder.id) == [lunch.id])
        // Long after its time, such as waking the Mac in the afternoon, it is let go.
        #expect(DailyReminder.due([lunch], now: at(11, 45), sent: [], calendar: calendar).isEmpty)
    }

    @Test func goesOutOncePerDay() {
        let lunch = reminder()
        let key = lunch.key(on: at(11, 30), at: 11 * 60 + 30, calendar: calendar)
        #expect(DailyReminder.due([lunch], now: at(11, 31), sent: [key], calendar: calendar).isEmpty)
        // The next day it is due again.
        #expect(DailyReminder.due([lunch], now: at(11, 31, on: 2), sent: [key], calendar: calendar).count == 1)
    }

    @Test func aNewTimeRemindsAgainTheSameDay() {
        let lunch = reminder()
        let key = lunch.key(on: at(11, 30), at: 11 * 60 + 30, calendar: calendar)
        var later = lunch
        later.minute = 40
        #expect(DailyReminder.due([later], now: at(11, 41), sent: [key], calendar: calendar).count == 1)
    }

    @Test func workdaysSkipTheWeekend() {
        #expect(DailyReminder.due([reminder()], now: at(11, 30, on: 5), sent: [], calendar: calendar).isEmpty)
        #expect(DailyReminder.due([reminder(repeats: .everyDay)], now: at(11, 30, on: 5), sent: [],
                                  calendar: calendar).count == 1)
    }

    @Test func workdaysFollowHolidaysAndMakeUpDays() {
        let national = calendar.date(from: DateComponents(year: 2026, month: 10, day: 1, hour: 11, minute: 30))!
        let madeUp = calendar.date(from: DateComponents(year: 2026, month: 10, day: 10, hour: 11, minute: 30))!
        #expect(DailyReminder.due([reminder()], now: national, sent: [], calendar: calendar).isEmpty)
        #expect(DailyReminder.due([reminder()], now: madeUp, sent: [], calendar: calendar).count == 1)
        #expect(DailyReminder.due([reminder(repeats: .everyDay)], now: national, sent: [], calendar: calendar).count == 1)
    }

    @Test func offOrBlankIsNeverDue() {
        let reminders = [reminder(enabled: false), reminder("  ")]
        #expect(DailyReminder.due(reminders, now: at(11, 30), sent: [], calendar: calendar).isEmpty)
    }

    @Test func keysOfEarlierDaysAreStale() {
        let lunch = reminder()
        let today = lunch.key(on: at(11, 30), at: 11 * 60 + 30, calendar: calendar)
        let yesterday = lunch.key(on: at(11, 30, on: 0), at: 11 * 60 + 30, calendar: calendar)
        #expect(DailyReminder.stale([today, yesterday, "garbage"], now: at(12, 0), calendar: calendar)
            == [yesterday, "garbage"])
    }

    @Test func savedListRoundTrips() throws {
        let list = [reminder(), reminder("下班打卡", hour: 18, minute: 0, repeats: .everyDay, enabled: false),
                    DailyReminder(title: "站会", hour: 10, minute: 0, repeats: .weekly, weekdays: [2, 4],
                                  every: .init(minutes: 30)),
                    DailyReminder(title: "评审", hour: 15, minute: 0, repeats: .once,
                                  day: .init(year: 2026, month: 12, day: 3))]
        let data = try JSONEncoder().encode(list)
        #expect(DailyReminder.decode(data) == list)
        #expect(DailyReminder.decode(Data()) == [])
    }

    @Test func weeklyGoesOffOnPickedDaysEvenOnHolidays() {
        let standup = DailyReminder(title: "站会", hour: 11, minute: 30, repeats: .weekly, weekdays: [2, 4, 6])
        #expect(DailyReminder.due([standup], now: at(11, 30), sent: [], calendar: calendar).isEmpty)
        #expect(DailyReminder.due([standup], now: at(11, 30, on: 2), sent: [], calendar: calendar).count == 1)
        // 2026-10-02 is a Friday in the National Day holiday.
        let holiday = calendar.date(from: DateComponents(year: 2026, month: 10, day: 2, hour: 11, minute: 30))!
        #expect(DailyReminder.due([standup], now: holiday, sent: [], calendar: calendar).count == 1)
    }

    @Test func onceGoesOffOnItsDayOnly() {
        let day = DailyReminder.Day(year: 2026, month: 12, day: 3)
        let meeting = DailyReminder(title: "评审会", hour: 11, minute: 30, repeats: .once, day: day)
        #expect(DailyReminder.due([meeting], now: at(11, 30), sent: [], calendar: calendar).isEmpty)
        #expect(DailyReminder.due([meeting], now: at(11, 30, on: 3), sent: [], calendar: calendar).count == 1)
        #expect(meeting.next(after: at(12, 0, on: 3), calendar: calendar) == nil)
    }

    @Test func nextIsTheComingTime() {
        let lunch = reminder()
        let today = lunch.next(after: at(10, 0), calendar: calendar)!
        #expect(DailyReminder.nextText(today, now: at(10, 0), calendar: calendar) == "今天 11:30")
        let tomorrow = lunch.next(after: at(12, 0), calendar: calendar)!
        #expect(DailyReminder.nextText(tomorrow, now: at(12, 0), calendar: calendar) == "明天 11:30")
        // Friday afternoon: Monday, past the weekend.
        let monday = lunch.next(after: at(12, 0, on: 4), calendar: calendar)!
        #expect(monday.skipsHoliday == false)
        #expect(DailyReminder.nextText(monday, now: at(12, 0, on: 4), calendar: calendar) == "周一 11:30")
    }

    @Test func nextSaysWhenItSkipsAHoliday() {
        let eve = calendar.date(from: DateComponents(year: 2026, month: 9, day: 30, hour: 12))!
        let next = reminder().next(after: eve, calendar: calendar)!
        #expect(next.skipsHoliday)
        #expect(DailyReminder.nextText(next, now: eve, calendar: calendar) == "10月8日 11:30（跳过假日）")
    }

    @Test func nothingNextWhenOffOrNoDayPicked() {
        #expect(reminder(enabled: false).next(after: at(10, 0), calendar: calendar) == nil)
        let none = DailyReminder(title: "x", hour: 11, minute: 0, repeats: .weekly)
        #expect(none.next(after: at(10, 0), calendar: calendar) == nil)
    }

    @Test func scheduleReadsAsWritten() {
        let standup = DailyReminder(title: "站会", hour: 10, minute: 0, repeats: .weekly, weekdays: [6, 2, 4])
        #expect(standup.scheduleText(now: at(9, 0), calendar: calendar) == "每周一、三、五")
        let water = DailyReminder(title: "喝水", hour: 10, minute: 0, every: .init(minutes: 45))
        #expect(water.scheduleText(now: at(9, 0), calendar: calendar) == "工作日 · 上班时间每 45 分钟")
        #expect(water.spanText(.standard) == "09:00–18:00")
        let once = DailyReminder(title: "x", hour: 10, minute: 0, repeats: .once,
                                 day: .init(year: 2027, month: 1, day: 4))
        #expect(once.scheduleText(now: at(9, 0), calendar: calendar) == "2027年1月4日")
    }

    @Test func listsSavedBeforeTheNewFieldsStillRead() {
        let id = UUID()
        let legacy = #"[{"id":"\#(id.uuidString)","title":"下班打卡","hour":18,"minute":0,"repeats":"everyDay","enabled":true}]"#
        #expect(DailyReminder.decode(Data(legacy.utf8))
            == [DailyReminder(id: id, title: "下班打卡", hour: 18, minute: 0, repeats: .everyDay)])
    }

    @Test func listsOf2_1_0ReadWithoutTheirOwnSpans() {
        let id = UUID()
        let saved = #"[{"id":"\#(id.uuidString)","title":"喝水","hour":10,"minute":0,"repeats":"workdays","every":{"minutes":60,"endHour":18,"endMinute":0},"restartsWhenAway":true,"enabled":true}]"#
        #expect(DailyReminder.decode(Data(saved.utf8))
            == [DailyReminder(id: id, title: "喝水", hour: 10, minute: 0, every: .init(minutes: 60))])
    }

    // MARK: Every so often, at the computer, through the working day

    /// 9:00 to 18:00, lunch 12:00 to 13:30. One id per test, so what went out matches
    /// what comes due.
    let water = DailyReminder(title: "喝水", hour: 9, minute: 0, every: .init(minutes: 60))
    /// At the computer since 8:00.
    let seated = DailyReminder.Presence(lastAway: DailyReminderTests.eight)
    static let eight: Date = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 8))!
    }()

    @Test func everySoOftenCountsFromTheStartOfWork() {
        #expect(DailyReminder.due([water], now: at(9, 59), sent: [], calendar: calendar, presence: seated).isEmpty)
        let first = DailyReminder.due([water], now: at(10, 0), sent: [], calendar: calendar, presence: seated)
        #expect(first.map(\.timeText) == ["10:00"])
        // Then a full stretch after its last time.
        #expect(DailyReminder.due([water], now: at(10, 59), sent: [first[0].key], calendar: calendar,
                                  presence: seated).isEmpty)
        #expect(DailyReminder.due([water], now: at(11, 0), sent: [first[0].key], calendar: calendar,
                                  presence: seated).count == 1)
    }

    @Test func comingBackStartsTheCountAgain() {
        let back = DailyReminder.Presence(lastAway: at(9, 40))
        #expect(DailyReminder.due([water], now: at(10, 30), sent: [], calendar: calendar, presence: back).isEmpty)
        #expect(DailyReminder.due([water], now: at(10, 40), sent: [], calendar: calendar, presence: back).count == 1)
        // Away right now: nobody is there.
        #expect(DailyReminder.due([water], now: at(10, 40), sent: [], calendar: calendar,
                                  presence: .init(away: true, lastAway: at(10, 40))).isEmpty)
    }

    @Test func quietAtLunchAndAfterWorkAndCountingAgainAfterLunch() {
        // At the desk all through lunch: nothing then, and counted from 13:30 after.
        #expect(DailyReminder.due([water], now: at(12, 30), sent: [], calendar: calendar, presence: seated).isEmpty)
        #expect(DailyReminder.due([water], now: at(14, 29), sent: [], calendar: calendar, presence: seated).isEmpty)
        #expect(DailyReminder.due([water], now: at(14, 30), sent: [], calendar: calendar, presence: seated).count == 1)
        #expect(DailyReminder.due([water], now: at(18, 30), sent: [], calendar: calendar, presence: seated).isEmpty)
        // Lunch switched off, the morning runs on into the afternoon.
        var noLunch = WorkSchedule.standard
        noLunch.lunchOn = false
        #expect(DailyReminder.due([water], now: at(12, 30), sent: [], calendar: calendar, presence: seated,
                                  schedule: noLunch).count == 1)
    }

    @Test func oneAtATimeOfDayIgnoresLunchAndBeingAway() {
        let lunch = reminder("去吃午饭", hour: 12, minute: 0)
        #expect(DailyReminder.due([lunch], now: at(12, 0), sent: [], calendar: calendar,
                                  presence: .init(away: true)).count == 1)
    }

    @Test func everySoOftenHasNoNextTime() {
        #expect(water.next(after: at(9, 0), calendar: calendar) == nil)
    }

    @Test func togetherJoinsTheWordsAndKeepsOneOfADayUp() {
        let lunch = reminder("该点外卖了", hour: 11, minute: 0)
        let due = DailyReminder.due([lunch, water], now: at(11, 0), sent: [], calendar: calendar, presence: seated)
        let together = DailyReminder.Together(due)
        #expect(together?.title == "该点外卖了、喝水")
        #expect(together?.kind == .reminder)
        #expect(DailyReminder.Together(due.filter { $0.reminder.every != nil })?.kind == .lightReminder)
        #expect(DailyReminder.Together([]) == nil)
    }

    @Test func workingStretchesLeaveLunchOut() {
        #expect(WorkSchedule.standard.stretches == [540..<720, 810..<1080])
        var odd = WorkSchedule.standard
        odd.lunchStart = 19 * 60
        odd.lunchEnd = 20 * 60
        #expect(odd.stretches == [540..<1080])
        #expect(WorkSchedule.decode(Data("garbage".utf8)) == .standard)
    }

    @Test func scheduleSaysWhyItWouldNotRing() {
        #expect(WorkSchedule.standard.problem == nil)
        var schedule = WorkSchedule.standard
        schedule.lunchOn = false
        schedule.lunchStart = 20 * 60
        #expect(schedule.problem == nil)

        var backwards = WorkSchedule.standard
        backwards.end = backwards.start
        #expect(backwards.stretches.isEmpty)
        #expect(backwards.problem?.contains("下班时间") == true)

        var lunch = WorkSchedule.standard
        lunch.lunchEnd = lunch.lunchStart
        #expect(lunch.problem?.contains("午休结束") == true)

        lunch.lunchStart = 19 * 60
        lunch.lunchEnd = 20 * 60
        #expect(lunch.problem?.contains("不在上班时间") == true)
    }

    @Test func clearingTheTitleDropsOnlyANewReminder() {
        let saved = DailyReminder(title: "下班打卡", hour: 18, minute: 0)
        var cleared = saved
        cleared.title = "  "
        cleared.hour = 19
        // An existing one gets its words back and keeps the other edits.
        let restored = cleared.finishedEditing(original: saved)
        #expect(restored?.title == "下班打卡")
        #expect(restored?.hour == 19)
        // A new one left blank is dropped.
        #expect(cleared.finishedEditing(original: nil) == nil)
        // Words typed in are kept either way.
        var renamed = saved
        renamed.title = "记得打卡"
        #expect(renamed.finishedEditing(original: saved) == renamed)
        #expect(renamed.finishedEditing(original: nil) == renamed)
    }
}
