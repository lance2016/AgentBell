import Foundation

/// The working day the every-so-often reminders keep to, in minutes from midnight.
/// Lunch, when on, is left out of it.
public struct WorkSchedule: Sendable, Equatable, Codable {
    public var start: Int
    public var end: Int
    public var lunchOn: Bool
    public var lunchStart: Int
    public var lunchEnd: Int

    public init(start: Int, end: Int, lunchOn: Bool, lunchStart: Int, lunchEnd: Int) {
        self.start = start
        self.end = end
        self.lunchOn = lunchOn
        self.lunchStart = lunchStart
        self.lunchEnd = lunchEnd
    }

    /// 9:00 to 18:00, lunch 12:00 to 13:30.
    public static let standard = WorkSchedule(start: 9 * 60, end: 18 * 60, lunchOn: true,
                                              lunchStart: 12 * 60, lunchEnd: 13 * 60 + 30)

    /// The working stretches of the day, in order: before and after lunch, or the whole
    /// day when lunch is off or falls outside it. Each is from its start up to, not
    /// including, its end.
    public var stretches: [Range<Int>] {
        guard start < end else { return [] }
        guard lunchOn, lunchStart < lunchEnd, lunchStart < end, lunchEnd > start else { return [start..<end] }
        return [start..<max(start, lunchStart), min(end, lunchEnd)..<end].filter { !$0.isEmpty }
    }

    /// "09:00–18:00".
    public var hoursText: String { "\(DailyReminder.timeText(start))–\(DailyReminder.timeText(end))" }
    /// "12:00–13:30".
    public var lunchText: String { "\(DailyReminder.timeText(lunchStart))–\(DailyReminder.timeText(lunchEnd))" }

    /// Nothing saved, or unreadable, is the standard day.
    public static func decode(_ data: Data) -> WorkSchedule {
        (try? JSONDecoder().decode(WorkSchedule.self, from: data)) ?? .standard
    }
}
