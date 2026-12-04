import Foundation

/// A reminder of your own: at a time of day, such as ordering lunch or clocking out, or
/// every so often through the working day, such as drinking water or standing up. It
/// goes to the bubbles and notifications like any other notice.
///
/// Two kinds and nothing to tune: one at a time of day stays until put away; one every
/// so often keeps to the working day (`WorkSchedule`), counts time at the computer, says
/// nothing aloud and fades once seen.
public struct DailyReminder: Sendable, Equatable, Identifiable {
    /// Which days it goes off.
    public enum Repeat: String, Sendable, Codable, CaseIterable {
        /// Official working days: public holidays off, weekend days worked in lieu on.
        case workdays
        case everyDay
        /// The days of the week in `weekdays`, holidays or not.
        case weekly
        /// The one day in `day`.
        case once

        public var title: String {
            switch self {
            case .workdays: "工作日"
            case .everyDay: "每天"
            case .weekly: "每周几"
            case .once: "指定日期"
            }
        }
    }

    /// A day on the calendar, for a reminder that goes off once.
    public struct Day: Sendable, Hashable, Codable {
        public var year: Int
        public var month: Int
        public var day: Int

        public init(year: Int, month: Int, day: Int) {
            self.year = year
            self.month = month
            self.day = day
        }

        public init(_ date: Date, calendar: Calendar = .current) {
            let parts = calendar.dateComponents([.year, .month, .day], from: date)
            self.init(year: parts.year ?? 0, month: parts.month ?? 0, day: parts.day ?? 0)
        }

        public func date(calendar: Calendar = .current) -> Date? {
            calendar.date(from: DateComponents(year: year, month: month, day: day))
        }
    }

    /// Each time you have been at the computer this long, within the working day.
    public struct Every: Sendable, Hashable, Codable {
        public var minutes: Int

        public init(minutes: Int) {
            self.minutes = minutes
        }

        public static let choices = [15, 20, 30, 45, 60, 90, 120]
    }

    public let id: UUID
    public var title: String
    /// The time it goes off; not used every so often.
    public var hour: Int
    public var minute: Int
    public var repeats: Repeat
    /// For `weekly`: `Calendar` weekdays, 1 being Sunday.
    public var weekdays: Set<Int>
    /// For `once`.
    public var day: Day?
    /// Nil goes off once a day, at `hour`:`minute`.
    public var every: Every?
    public var enabled: Bool

    public init(id: UUID = UUID(), title: String, hour: Int, minute: Int, repeats: Repeat = .workdays,
                weekdays: Set<Int> = [], day: Day? = nil, every: Every? = nil, enabled: Bool = true) {
        self.id = id
        self.title = title
        self.hour = hour
        self.minute = minute
        self.repeats = repeats
        self.weekdays = weekdays
        self.day = day
        self.every = every
        self.enabled = enabled
    }

    /// The same reminder under an id of its own, so one preset can be added twice.
    public func copy() -> DailyReminder {
        DailyReminder(title: title, hour: hour, minute: minute, repeats: repeats, weekdays: weekdays,
                      day: day, every: every, enabled: enabled)
    }

    /// What to keep once its editor closes. A reminder left without words never goes off:
    /// a new one is dropped (nil), one that had words gets them back.
    public func finishedEditing(original: DailyReminder?) -> DailyReminder? {
        guard title.trimmingCharacters(in: .whitespaces).isEmpty else { return self }
        guard let original, !original.title.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        var restored = self
        restored.title = original.title
        return restored
    }

    /// The bubble it becomes: one every so often is said in passing.
    public var kind: Notice.Kind { every == nil ? .reminder : .lightReminder }

    /// The reminders the add menu offers, once a day.
    public static let presets: [DailyReminder] = [
        DailyReminder(title: "该点外卖了", hour: 11, minute: 0),
        DailyReminder(title: "去吃午饭", hour: 12, minute: 0),
        DailyReminder(title: "吃完饭了，起来走走", hour: 13, minute: 0),
        DailyReminder(title: "下班记得打卡", hour: 18, minute: 0),
    ]

    /// The add menu's 久坐, through the working day.
    public static let presetsInDay: [DailyReminder] = [
        DailyReminder(title: "坐太久了，起来活动一下", hour: 9, minute: 0, every: Every(minutes: 45)),
    ]

    /// No key or pointer event for this long and you count as away from the computer.
    public static let awayAfter: TimeInterval = 5 * 60
    /// A reminder missed by more than this, such as while the Mac slept, is let go.
    static let window: TimeInterval = 15 * 60

    /// Monday first, the way a Chinese calendar reads.
    public static let weekOrder = [2, 3, 4, 5, 6, 7, 1]

    /// "一" for Monday (2) through "日" for Sunday (1).
    public static func weekdayName(_ weekday: Int) -> String {
        ["日", "一", "二", "三", "四", "五", "六"][(weekday - 1 + 7) % 7]
    }

    public var timeText: String { Self.timeText(hour * 60 + minute) }

    /// Its time, or the working hours when it goes off every so often.
    public func spanText(_ schedule: WorkSchedule) -> String {
        every == nil ? timeText : schedule.hoursText
    }

    /// Goes off at all: switched on and saying something.
    public var isLive: Bool {
        enabled && !title.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// Whether `date`'s day is one it goes off on.
    public func goesOff(on date: Date, calendar: Calendar = .current, holidays: HolidayCalendar = .bundled) -> Bool {
        switch repeats {
        case .workdays: holidays.isWorkday(date, calendar: calendar)
        case .everyDay: true
        case .weekly: weekdays.contains(calendar.component(.weekday, from: date))
        case .once: day == Day(date, calendar: calendar)
        }
    }

    /// The day and time are in the key: each time goes out once a day, and a new time reminds again.
    public func key(on day: Date, at time: Int, calendar: Calendar = .current) -> String {
        "\(id.uuidString)|\(Self.dayText(day, calendar: calendar))|\(Self.timeText(time))"
    }

    /// Whether you are at the computer.
    public struct Presence: Sendable, Equatable {
        /// Away now: no key or pointer event for `awayAfter`, or the Mac asleep.
        public var away: Bool
        /// The last time you were seen away; you have been at the computer since.
        public var lastAway: Date?

        public init(away: Bool = false, lastAway: Date? = nil) {
            self.away = away
            self.lastAway = lastAway
        }
    }

    /// One time a reminder is due.
    public struct Firing: Sendable, Equatable {
        public let reminder: DailyReminder
        /// Minutes from midnight.
        public let time: Int
        public let key: String

        public var timeText: String { DailyReminder.timeText(time) }

        /// A held fixed reminder may wait only for its original grace window. Periodic
        /// nudges are meaningful now, not queued until after a meeting.
        public func expires(on day: Date, calendar: Calendar = .current) -> Date? {
            DailyReminder.date(at: time, on: day, calendar: calendar)?
                .addingTimeInterval(reminder.every == nil ? DailyReminder.window : 60)
        }
    }

    /// What is said when several come due at once: one bubble and one sound, their words
    /// joined, at the latest of their times. One at a time of day among them keeps the
    /// bubble up until put away.
    public struct Together: Sendable, Equatable {
        public let title: String
        public let kind: Notice.Kind
        public let time: Int
        /// The first reminder's, so putting it off brings back this same bubble.
        public let id: UUID

        public var timeText: String { DailyReminder.timeText(time) }

        /// Nil for nothing to say.
        public init?(_ firings: [Firing]) {
            guard let first = firings.first else { return nil }
            title = firings.map(\.reminder.title).joined(separator: "、")
            kind = firings.contains { $0.reminder.every == nil } ? .reminder : .lightReminder
            time = firings.map(\.time).max() ?? first.time
            id = first.reminder.id
        }
    }

    /// `holidays` tells working days: public holidays off, weekend days worked in lieu on.
    public static func due(_ reminders: [DailyReminder], now: Date, sent: Set<String>,
                           calendar: Calendar = .current, holidays: HolidayCalendar = .bundled,
                           presence: Presence = Presence(), schedule: WorkSchedule = .standard) -> [Firing] {
        reminders.compactMap { reminder in
            guard reminder.isLive, reminder.goesOff(on: now, calendar: calendar, holidays: holidays) else { return nil }
            if reminder.every != nil {
                return reminder.dueAtTheComputer(now: now, sent: sent, calendar: calendar, presence: presence,
                                                 schedule: schedule)
            }
            let time = reminder.hour * 60 + reminder.minute
            guard let at = date(at: time, on: now, calendar: calendar), at <= now,
                  now.timeIntervalSince(at) < window
            else { return nil }
            let key = reminder.key(on: now, at: time, calendar: calendar)
            return sent.contains(key) ? nil : Firing(reminder: reminder, time: time, key: key)
        }
    }

    /// Within a stretch of the working day and at the computer, once `every` has passed
    /// since the latest of coming back, its last time today and the start of the stretch:
    /// lunch starts the count again.
    private func dueAtTheComputer(now: Date, sent: Set<String>, calendar: Calendar, presence: Presence,
                                  schedule: WorkSchedule) -> Firing? {
        let parts = calendar.dateComponents([.hour, .minute], from: now)
        let minuteNow = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        guard let every, !presence.away,
              let stretch = schedule.stretches.first(where: { $0.contains(minuteNow) })
        else { return nil }
        let stretchStart = Self.date(at: stretch.lowerBound, on: now, calendar: calendar)
        let lastTime = Self.lastTime(of: id, in: sent, on: now, calendar: calendar)
            .flatMap { Self.date(at: $0, on: now, calendar: calendar) }
        let since = [presence.lastAway, lastTime, stretchStart].compactMap { $0 }.max()
        if let since, now.timeIntervalSince(since) < TimeInterval(every.minutes * 60) { return nil }
        let key = key(on: now, at: minuteNow, calendar: calendar)
        return sent.contains(key) ? nil : Firing(reminder: self, time: minuteNow, key: key)
    }

    /// The latest time `id` went out on `day`, read back from the sent keys.
    private static func lastTime(of id: UUID, in sent: Set<String>, on day: Date, calendar: Calendar) -> Int? {
        let prefix = "\(id.uuidString)|\(dayText(day, calendar: calendar))|"
        return sent.compactMap { key -> Int? in
            guard key.hasPrefix(prefix) else { return nil }
            let parts = key.dropFirst(prefix.count).split(separator: ":").compactMap { Int($0) }
            return parts.count == 2 ? parts[0] * 60 + parts[1] : nil
        }.max()
    }

    /// Keys from before today: they cannot come due again.
    public static func stale(_ keys: Set<String>, now: Date, calendar: Calendar = .current) -> Set<String> {
        let today = dayText(now, calendar: calendar)
        return keys.filter { $0.split(separator: "|").dropFirst().first.map(String.init) != today }
    }

    /// When it goes off next, after `now`.
    public struct Next: Sendable, Equatable {
        public let date: Date
        /// A working day was skipped on the way, for a public holiday.
        public let skipsHoliday: Bool
    }

    /// A long holiday plus its weekends stays well inside this.
    static let lookAhead = 31

    /// Nil when it is off, its day has passed, or no day of the week is picked; also every
    /// so often, which only time at the computer can tell.
    public func next(after now: Date, calendar: Calendar = .current,
                     holidays: HolidayCalendar = .bundled) -> Next? {
        guard isLive, every == nil else { return nil }
        let today = calendar.startOfDay(for: now)
        if repeats == .once {
            guard let date = day?.date(calendar: calendar) else { return nil }
            return time(on: date, after: now, calendar: calendar).map { Next(date: $0, skipsHoliday: false) }
        }
        var skipped = false
        for offset in 0..<Self.lookAhead {
            guard let date = calendar.date(byAdding: .day, value: offset, to: today) else { return nil }
            if goesOff(on: date, calendar: calendar, holidays: holidays) {
                if let next = time(on: date, after: now, calendar: calendar) {
                    return Next(date: next, skipsHoliday: skipped)
                }
            } else if repeats == .workdays && !calendar.isDateInWeekend(date) {
                skipped = true
            }
        }
        return nil
    }

    /// Which days, and how often: "工作日 · 上班时间每 45 分钟", "每周一、三、五".
    public func scheduleText(now: Date, calendar: Calendar = .current) -> String {
        let days: String
        switch repeats {
        case .workdays, .everyDay:
            days = repeats.title
        case .weekly:
            let picked = Self.weekOrder.filter(weekdays.contains)
            days = picked.isEmpty ? "没选星期" : "每周" + picked.map(Self.weekdayName).joined(separator: "、")
        case .once:
            days = day?.date(calendar: calendar).map { Self.dateText($0, now: now, calendar: calendar) } ?? "没选日期"
        }
        guard let every else { return days }
        return "\(days) · 上班时间每 \(every.minutes) 分钟"
    }

    /// "今天 14:45", "明天 11:00", "周一 11:00", "12月8日 11:00", plus a note when it skips a holiday.
    public static func nextText(_ next: Next, now: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: next.date)
        let time = timeText((parts.hour ?? 0) * 60 + (parts.minute ?? 0))
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now),
                                           to: calendar.startOfDay(for: next.date)).day ?? 0
        let day: String
        switch days {
        case 0: day = "今天"
        case 1: day = "明天"
        case 2..<7: day = "周" + weekdayName(calendar.component(.weekday, from: next.date))
        default: day = dateText(next.date, now: now, calendar: calendar)
        }
        return "\(day) \(time)" + (next.skipsHoliday ? "（跳过假日）" : "")
    }

    /// The saved list; nothing saved, or unreadable, is no reminders.
    public static func decode(_ data: Data) -> [DailyReminder] {
        (try? JSONDecoder().decode([DailyReminder].self, from: data)) ?? []
    }

    static func timeText(_ time: Int) -> String {
        String(format: "%02d:%02d", time / 60, time % 60)
    }

    /// Its time on `day`, if that is after `now`.
    private func time(on day: Date, after now: Date, calendar: Calendar) -> Date? {
        Self.date(at: hour * 60 + minute, on: day, calendar: calendar).flatMap { $0 > now ? $0 : nil }
    }

    private static func date(at time: Int, on day: Date, calendar: Calendar) -> Date? {
        calendar.date(bySettingHour: time / 60, minute: time % 60, second: 0, of: day)
    }

    /// "12月8日", with the year when it is not this one.
    private static func dateText(_ date: Date, now: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        let text = "\(parts.month ?? 0)月\(parts.day ?? 0)日"
        return parts.year == calendar.component(.year, from: now) ? text : "\(parts.year ?? 0)年" + text
    }

    private static func dayText(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}

/// Lists saved before 每周几 and 指定日期 had no such fields; they read as before. Fields of
/// 2.1.0 no longer used, such as an every-so-often's own span, are passed over.
extension DailyReminder: Codable {
    private enum CodingKeys: String, CodingKey {
        case id, title, hour, minute, repeats, weekdays, day, every, enabled
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try container.decode(UUID.self, forKey: .id),
                  title: try container.decode(String.self, forKey: .title),
                  hour: try container.decode(Int.self, forKey: .hour),
                  minute: try container.decode(Int.self, forKey: .minute),
                  repeats: try container.decode(Repeat.self, forKey: .repeats),
                  weekdays: try container.decodeIfPresent(Set<Int>.self, forKey: .weekdays) ?? [],
                  day: try container.decodeIfPresent(Day.self, forKey: .day),
                  every: try container.decodeIfPresent(Every.self, forKey: .every),
                  enabled: try container.decode(Bool.self, forKey: .enabled))
    }
}
