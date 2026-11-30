import Foundation

/// China's official working days: Monday to Friday, minus public holidays, plus the
/// weekend days worked in lieu (调休). The schedule ships with the app (`HolidayData`);
/// a year without one counts Monday to Friday.
public struct HolidayCalendar: Sendable, Equatable {
    /// Days off, as "yyyy-MM-dd", including those that fall on a weekend.
    public let daysOff: Set<String>
    /// Weekend days that are working days.
    public let daysWorked: Set<String>
    /// Years with an official schedule.
    public let years: Set<Int>

    public static let bundled: HolidayCalendar = {
        // The bundled files are checked by the tests; one that would not read is left out.
        let years = bundledYears.compactMap { year, text in try? parse(Data(text.utf8), year: year) }
        return HolidayCalendar(
            daysOff: years.reduce(into: []) { $0.formUnion($1.daysOff) },
            daysWorked: years.reduce(into: []) { $0.formUnion($1.daysWorked) },
            years: Set(years.flatMap(\.years))
        )
    }()

    /// The last year with an official schedule.
    public var lastYear: Int? { years.max() }

    public func isWorkday(_ date: Date, calendar: Calendar = .current) -> Bool {
        let key = Self.dayKey(date, calendar: calendar)
        if daysOff.contains(key) { return false }
        if daysWorked.contains(key) { return true }
        return !calendar.isDateInWeekend(date)
    }

    /// `other`'s years laid over these: a year it has replaces the same year whole, so a
    /// day taken out of a revised schedule is gone too.
    public func replacing(with other: HolidayCalendar) -> HolidayCalendar {
        let kept = { (day: String) in !other.years.contains(Int(day.prefix(4)) ?? 0) }
        return HolidayCalendar(daysOff: daysOff.filter(kept).union(other.daysOff),
                               daysWorked: daysWorked.filter(kept).union(other.daysWorked),
                               years: years.union(other.years))
    }

    /// The month the next year's schedule is looked for from; it comes out around November.
    static let nextYearFromMonth = 10

    /// Years to download: this one when missing, and from October the next one too.
    public func missingYears(now: Date, calendar: Calendar = .current) -> [Int] {
        let year = calendar.component(.year, from: now)
        let wanted = calendar.component(.month, from: now) >= Self.nextYearFromMonth ? [year, year + 1] : [year]
        return wanted.filter { !years.contains($0) }
    }

    /// One year file of `chinese-days`: `{"holidays": {day: name}, "workdays": {day: name}}`.
    /// Throws unless every day in it is in `year`.
    public static func parse(_ data: Data, year: Int) throws -> HolidayCalendar {
        struct File: Decodable {
            let holidays: [String: String]
            let workdays: [String: String]
        }
        let file = try JSONDecoder().decode(File.self, from: data)
        let days = Array(file.holidays.keys) + Array(file.workdays.keys)
        guard !days.isEmpty, days.allSatisfy({ $0.hasPrefix("\(year)-") && $0.count == 10 }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return HolidayCalendar(daysOff: Set(file.holidays.keys), daysWorked: Set(file.workdays.keys), years: [year])
    }

    private static func dayKey(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}
