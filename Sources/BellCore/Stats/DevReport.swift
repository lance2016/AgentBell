import Foundation

/// The figures for one period, summed from the ledger.
public struct DevReport: Sendable, Equatable {
    public struct Day: Sendable, Equatable, Identifiable {
        public let date: Date
        public var id: Date { date }
        public var claudePrompts = 0
        public var codexPrompts = 0
        /// Sessions with a prompt or work that day.
        public var sessions = 0
        public var projects = 0
        /// Every session's working time added up: three sessions for an hour make three.
        public var busyMinutes = 0
        /// Time at least one session was working: three sessions for an hour make one.
        public var activeMinutes = 0
        /// The most sessions working in one five-minute slot.
        public var peak = 0
        public var input = 0
        public var cached = 0
        public var output = 0

        public var prompts: Int { claudePrompts + codexPrompts }
    }

    public struct Project: Sendable, Equatable, Identifiable {
        public let root: String
        public var id: String { root }
        public var name: String { (root as NSString).lastPathComponent }
        public var prompts = 0
        public var sessions = 0
        public var busyMinutes = 0
        public var tokens = 0
    }

    public struct Totals: Sendable, Equatable {
        public var prompts = 0
        public var sessions = 0
        public var projects = 0
        public var busyMinutes = 0
        public var activeMinutes = 0
        public var peak = 0
        public var input = 0
        public var cached = 0
        public var output = 0
        /// Days with at least one prompt.
        public var activeDays = 0

        /// The share of input read from the cache, 0 to 1; nil with no input.
        public var cacheHitRate: Double? { input > 0 ? Double(cached) / Double(input) : nil }
    }

    /// The day with the highest `peak`, and how many sessions worked in each of its slots.
    public struct Busiest: Sendable, Equatable {
        public let date: Date
        public let concurrency: [Int]
    }

    public var days: [Day] = []
    /// Most working time first.
    public var projects: [Project] = []
    /// Prompts by weekday, Monday first, and hour.
    public var heat = [[Int]](repeating: [Int](repeating: 0, count: 24), count: 7)
    public var totals = Totals()
    public var busiest: Busiest?

    public var isEmpty: Bool { totals.prompts == 0 && totals.busyMinutes == 0 && totals.output == 0 }

    public static func build(_ ledger: StatsLedger, interval: DateInterval, calendar: Calendar = StatsDay.calendar) -> DevReport {
        var report = DevReport()
        var projects: [String: Project] = [:]
        var sessions: Set<String> = []
        var allProjects: Set<String> = []
        let counted = ledger.entries.filter { $0.value.project != nil }
        for date in StatsDay.days(in: interval, calendar: calendar) {
            let key = StatsDay.key(date, calendar: calendar)
            var day = Day(date: date)
            var concurrency = [Int](repeating: 0, count: UsageTally.slotsPerDay)
            var dayProjects: Set<String> = []
            for (path, entry) in counted {
                guard let tally = entry.days[key], let root = entry.project else { continue }
                var row = projects[root] ?? Project(root: root)
                day.input += tally.input
                day.cached += tally.cached
                day.output += tally.output
                row.tokens += tally.input + tally.output
                if !entry.subagent, tally.prompts > 0 || tally.busySlots > 0 {
                    if entry.agent == .claude { day.claudePrompts += tally.prompts } else { day.codexPrompts += tally.prompts }
                    day.sessions += 1
                    day.busyMinutes += tally.busySlots * UsageTally.slotMinutes
                    for slot in 0..<UsageTally.slotsPerDay where tally.isBusy(slot) { concurrency[slot] += 1 }
                    let weekday = (calendar.component(.weekday, from: date) + 5) % 7
                    for hour in 0..<24 { report.heat[weekday][hour] += tally.hours[hour] }
                    row.prompts += tally.prompts
                    row.busyMinutes += tally.busySlots * UsageTally.slotMinutes
                    if sessions.insert(path).inserted { row.sessions += 1 }
                    dayProjects.insert(root)
                }
                projects[root] = row
            }
            day.projects = dayProjects.count
            day.peak = concurrency.max() ?? 0
            day.activeMinutes = concurrency.count { $0 > 0 } * UsageTally.slotMinutes
            allProjects.formUnion(dayProjects)
            if day.peak > (report.busiest.map { $0.concurrency.max() ?? 0 } ?? 0) {
                report.busiest = Busiest(date: date, concurrency: concurrency)
            }
            report.days.append(day)
        }
        report.projects = projects.values
            .filter { $0.prompts > 0 || $0.busyMinutes > 0 || $0.tokens > 0 }
            .sorted { ($0.busyMinutes, $0.prompts, $0.root) > ($1.busyMinutes, $1.prompts, $1.root) }
        report.totals = Totals(
            prompts: report.days.reduce(0) { $0 + $1.prompts },
            sessions: sessions.count,
            projects: allProjects.count,
            busyMinutes: report.days.reduce(0) { $0 + $1.busyMinutes },
            activeMinutes: report.days.reduce(0) { $0 + $1.activeMinutes },
            peak: report.days.map(\.peak).max() ?? 0,
            input: report.days.reduce(0) { $0 + $1.input },
            cached: report.days.reduce(0) { $0 + $1.cached },
            output: report.days.reduce(0) { $0 + $1.output },
            activeDays: report.days.count { $0.prompts > 0 })
        return report
    }

    /// The stretch before `interval` that lines up with it, in whole days: for this week
    /// on a Wednesday, the Monday to Wednesday before; for a whole month, the month before.
    public static func previous(_ interval: DateInterval, now: Date, isMonth: Bool, calendar: Calendar = StatsDay.calendar) -> DateInterval {
        let unit: Calendar.Component = isMonth ? .month : .weekOfYear
        let start = calendar.date(byAdding: unit, value: -1, to: interval.start) ?? interval.start
        let endOfToday = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now
        let end = min(interval.end, endOfToday)
        // As many days as shown so far, so the 29th of March lines up with all of February.
        let days = calendar.dateComponents([.day], from: interval.start, to: end).day ?? 0
        let elapsed = calendar.date(byAdding: .day, value: days, to: start) ?? start
        return DateInterval(start: start, end: max(start, min(elapsed, interval.start)))
    }
}
