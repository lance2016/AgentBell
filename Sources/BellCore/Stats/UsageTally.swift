import Foundation

/// What one session did on one day: counts only, never what was said.
public struct UsageTally: Sendable, Equatable, Codable {
    public static let slotMinutes = 5
    public static let slotsPerDay = 24 * 60 / slotMinutes
    static let words = (slotsPerDay + 63) / 64

    /// Questions the user asked (or sent through `claude -p` / `codex exec`).
    public var prompts = 0
    /// `prompts` by hour of the day, 0 to 23.
    public var hours = [Int](repeating: 0, count: 24)
    /// Input tokens, the cached ones included.
    public var input = 0
    /// The part of `input` read from the prompt cache.
    public var cached = 0
    public var output = 0
    /// The five-minute slots of the day the session was working, bit `i % 64` of word `i / 64`.
    public var busy = [UInt64](repeating: 0, count: words)

    public init() {}

    public var isEmpty: Bool { prompts == 0 && input == 0 && output == 0 && busySlots == 0 }

    public var busySlots: Int { busy.reduce(0) { $0 + $1.nonzeroBitCount } }

    public func isBusy(_ slot: Int) -> Bool {
        busy[slot / 64] & (1 << UInt64(slot % 64)) != 0
    }

    mutating func markBusy(_ slot: Int) {
        busy[slot / 64] |= 1 << UInt64(slot % 64)
    }

    mutating func countPrompt(hour: Int) {
        prompts += 1
        hours[hour] += 1
    }

    /// Only the tokens: what a subagent's file adds to its session.
    var tokensOnly: UsageTally {
        var tally = UsageTally()
        tally.input = input
        tally.cached = cached
        tally.output = output
        return tally
    }

    static func + (lhs: UsageTally, rhs: UsageTally) -> UsageTally {
        var sum = lhs
        sum.prompts += rhs.prompts
        sum.hours = zip(lhs.hours, rhs.hours).map(+)
        sum.input += rhs.input
        sum.cached += rhs.cached
        sum.output += rhs.output
        sum.busy = zip(lhs.busy, rhs.busy).map { $0 | $1 }
        return sum
    }
}

/// One session file's tallies by day, read from the file alone.
public struct SessionTally: Sendable, Equatable {
    /// The folder the session started in; nil when no line says.
    public var cwd: String?
    /// By day, as `StatsDay.key`.
    public var days: [String: UsageTally] = [:]

    public init(cwd: String? = nil, days: [String: UsageTally] = [:]) {
        self.cwd = cwd
        self.days = days
    }

    /// Lines further apart than this are not one stretch of work.
    static let maxGap: TimeInterval = 30 * 60

    mutating func countPrompt(at date: Date, calendar: Calendar) {
        days[StatsDay.key(date, calendar: calendar), default: UsageTally()]
            .countPrompt(hour: calendar.component(.hour, from: date))
    }

    mutating func addTokens(input: Int, cached: Int, output: Int, at date: Date, calendar: Calendar) {
        let key = StatsDay.key(date, calendar: calendar)
        days[key, default: UsageTally()].input += input
        days[key, default: UsageTally()].cached += cached
        days[key, default: UsageTally()].output += output
    }

    /// Marks the slots from `start` to `end` busy, across midnight if need be. Steps
    /// through real time in five-minute strides and asks the calendar only which day and
    /// slot each falls in, so a day that gains or loses an hour cannot loop or skip.
    mutating func markBusy(from start: Date, to end: Date, calendar: Calendar) {
        let stride = TimeInterval(UsageTally.slotMinutes * 60)
        var cursor = Date(timeIntervalSince1970: (start.timeIntervalSince1970 / stride).rounded(.down) * stride)
        repeat {
            days[StatsDay.key(cursor, calendar: calendar), default: UsageTally()]
                .markBusy(StatsDay.slot(cursor, calendar: calendar))
            cursor += stride
        } while cursor <= end
    }
}

/// Days as the ledger keys them: `2026-12-10`, Gregorian in the user's time zone.
public enum StatsDay {
    /// Gregorian whatever the user's calendar setting, so keys stay the same if it changes.
    public static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }

    public static func key(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    public static func slot(_ date: Date, calendar: Calendar) -> Int {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return ((parts.hour ?? 0) * 60 + (parts.minute ?? 0)) / UsageTally.slotMinutes
    }

    /// Every day the interval touches, first to last.
    public static func days(in interval: DateInterval, calendar: Calendar) -> [Date] {
        var days: [Date] = []
        var cursor = calendar.startOfDay(for: interval.start)
        while cursor < interval.end {
            days.append(cursor)
            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
            cursor = next
        }
        return days
    }
}
