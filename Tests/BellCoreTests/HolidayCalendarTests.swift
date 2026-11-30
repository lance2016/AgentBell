import Foundation
import Testing
@testable import BellCore

struct HolidayCalendarTests {
    let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }()

    func day(_ year: Int, _ month: Int, _ day: Int, hour: Int = 10) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    @Test func holidaysAreOffAndMakeUpDaysAreWorked() {
        let holidays = HolidayCalendar.bundled
        #expect(!holidays.isWorkday(day(2026, 10, 1), calendar: calendar))  // National Day, a Thursday
        #expect(holidays.isWorkday(day(2026, 10, 10), calendar: calendar))  // worked Saturday
        #expect(holidays.isWorkday(day(2026, 12, 1), calendar: calendar))   // plain Tuesday
        #expect(!holidays.isWorkday(day(2026, 12, 5), calendar: calendar))  // plain Saturday
        #expect(!holidays.isWorkday(day(2027, 2, 8), calendar: calendar))   // Spring Festival, a Monday
        #expect(holidays.isWorkday(day(2027, 2, 14), calendar: calendar))   // worked Sunday
    }

    @Test func aYearWithoutItsScheduleCountsMondayToFriday() {
        let holidays = HolidayCalendar.bundled
        #expect(holidays.lastYear == 2027)
        #expect(holidays.isWorkday(day(2028, 1, 3), calendar: calendar))   // Monday
        #expect(!holidays.isWorkday(day(2028, 1, 1), calendar: calendar))  // Saturday
    }

    @Test func theDayIsTheOneWhereTheUserIs() {
        // 2026-10-01 00:30 in Shanghai is still 2026-09-30, a working Wednesday, in UTC.
        let justAfterMidnight = day(2026, 10, 1, hour: 0) + 30 * 60
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        #expect(!HolidayCalendar.bundled.isWorkday(justAfterMidnight, calendar: calendar))
        #expect(HolidayCalendar.bundled.isWorkday(justAfterMidnight, calendar: utc))
    }

    @Test func aDownloadedYearReplacesTheSameYearWhole() throws {
        let revised = try HolidayCalendar.parse(Data(#"{"holidays":{"2027-03-01":"新假"},"workdays":{}}"#.utf8), year: 2027)
        let added = try HolidayCalendar.parse(Data(#"{"holidays":{"2028-01-03":"元旦"},"workdays":{}}"#.utf8), year: 2028)
        let holidays = HolidayCalendar.bundled.replacing(with: revised).replacing(with: added)
        #expect(!holidays.isWorkday(day(2027, 3, 1), calendar: calendar))
        // The bundled 2027 Spring Festival is gone with the year it was replaced in.
        #expect(holidays.isWorkday(day(2027, 2, 8), calendar: calendar))
        #expect(!holidays.isWorkday(day(2026, 10, 1), calendar: calendar))
        #expect(!holidays.isWorkday(day(2028, 1, 3), calendar: calendar))
        #expect(holidays.lastYear == 2028)
    }

    @Test func looksForThisYearAndFromOctoberTheNext() {
        let holidays = HolidayCalendar.bundled
        #expect(holidays.missingYears(now: day(2027, 9, 30), calendar: calendar) == [])
        #expect(holidays.missingYears(now: day(2027, 10, 1), calendar: calendar) == [2028])
        #expect(holidays.missingYears(now: day(2028, 1, 2), calendar: calendar) == [2028])
        #expect(holidays.missingYears(now: day(2029, 11, 1), calendar: calendar) == [2029, 2030])
    }

    @Test func aYearFileMustBeForThatYear() throws {
        let file = Data(#"{"holidays":{"2029-01-01":"元旦"},"workdays":{}}"#.utf8)
        #expect(try HolidayCalendar.parse(file, year: 2029).daysOff == ["2029-01-01"])
        #expect(throws: (any Error).self) { try HolidayCalendar.parse(file, year: 2030) }
        #expect(throws: (any Error).self) { try HolidayCalendar.parse(Data(#"{"holidays":{},"workdays":{}}"#.utf8), year: 2029) }
    }
}
