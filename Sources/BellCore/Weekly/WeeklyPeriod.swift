import Foundation

/// The week or month a report covers. Weeks run Monday to Sunday, as weekly reports at
/// work do, whatever the first weekday in the user's region settings.
public enum WeeklyPeriod: String, CaseIterable, Sendable, Codable {
    case thisWeek
    case lastWeek
    case thisMonth
    case lastMonth

    public var title: String {
        switch self {
        case .thisWeek: "本周"
        case .lastWeek: "上周"
        case .thisMonth: "本月"
        case .lastMonth: "上月"
        }
    }

    /// The period after: what a report's plan is for.
    public var nextTitle: String {
        switch self {
        case .thisWeek: "下周"
        case .lastWeek: "本周"
        case .thisMonth: "下月"
        case .lastMonth: "本月"
        }
    }

    public var isMonth: Bool { self == .thisMonth || self == .lastMonth }

    /// 周报 or 月报.
    public var kind: String { isMonth ? "月报" : "周报" }

    public func interval(now: Date = Date(), timeZone: TimeZone = .current) -> DateInterval {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = timeZone
        let unit: Calendar.Component = isMonth ? .month : .weekOfYear
        let current = calendar.dateInterval(of: unit, for: now)!
        switch self {
        case .thisWeek, .thisMonth:
            return current
        case .lastWeek, .lastMonth:
            let start = calendar.date(byAdding: unit, value: -1, to: current.start)!
            return DateInterval(start: start, end: current.start)
        }
    }

    /// The Monday-to-Sunday weeks that touch `interval`, each cut to it.
    public static func weeks(in interval: DateInterval, timeZone: TimeZone = .current) -> [DateInterval] {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = timeZone
        var weeks: [DateInterval] = []
        var cursor = interval.start
        while cursor < interval.end, let week = calendar.dateInterval(of: .weekOfYear, for: cursor) {
            weeks.append(DateInterval(start: max(week.start, interval.start), end: min(week.end, interval.end)))
            cursor = week.end
        }
        return weeks
    }

    /// "11月23日 – 11月29日": the first and the last day, both included.
    public static func days(_ interval: DateInterval, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = timeZone
        formatter.dateFormat = "M月d日"
        let last = interval.end.addingTimeInterval(-1)
        return "\(formatter.string(from: interval.start)) – \(formatter.string(from: last))"
    }
}
