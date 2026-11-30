import AppKit
import BellCore

/// Posts the user's own reminders at their time of day (see `DailyReminder`), to the
/// bubbles and notifications. Looks every half minute and when the Mac wakes; what went
/// out today is remembered, so a restart does not post it again. Whether you are at the
/// computer decides the every-so-often ones (`DailyReminder.Presence`).
@MainActor
final class DailyReminders {
    /// The list Settings › 提醒 edits, as JSON.
    static let listKey = "reminders.daily"
    /// The working day the every-so-often ones keep to, as JSON (`WorkSchedule`).
    static let scheduleKey = "reminders.workday"
    private static let sentKey = "reminders.sent"
    private static let interval: TimeInterval = 30

    private let notifier: Notifier
    private let holidays: HolidayUpdater
    private var timer: Timer?
    /// When you were last seen away. Launching counts: what came before is not known.
    private var lastAway = Date()

    init(notifier: Notifier, holidays: HolidayUpdater) {
        self.notifier = notifier
        self.holidays = holidays
    }

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                // Asleep, nobody was sitting at it.
                self?.lastAway = Date()
                self?.check()
            }
        }
        // The notification permission is read in the background at launch.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            self?.check()
        }
    }

    func check(now: Date = Date()) {
        // Until the permission is known a notification could be dropped, yet counted as sent.
        guard notifier.permission != .unknown else { return }
        let reminders = DailyReminder.decode(UserDefaults.standard.data(forKey: Self.listKey) ?? Data())
        // Only someone with a 工作日 reminder needs the holiday schedule downloaded.
        if reminders.contains(where: { $0.enabled && $0.repeats == .workdays }) {
            Task { await holidays.refresh() }
        }
        let before = Set(UserDefaults.standard.stringArray(forKey: Self.sentKey) ?? [])
        var sent = before.subtracting(DailyReminder.stale(before, now: now))
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        let away = idle >= DailyReminder.awayAfter
        if away { lastAway = now }
        let presence = DailyReminder.Presence(away: away, lastAway: lastAway)
        let schedule = WorkSchedule.decode(UserDefaults.standard.data(forKey: Self.scheduleKey) ?? Data())
        let due = DailyReminder.due(reminders, now: now, sent: sent, holidays: holidays.calendar, presence: presence,
                                    schedule: schedule)
        sent.formUnion(due.map(\.key))
        // Several at once, such as 点外卖 and 喝水 at 11:00, are one bubble.
        if let together = DailyReminder.Together(due) {
            notifier.postBackground(.reminder, id: together.id.uuidString, title: together.title,
                                    body: "定时提醒 · \(together.timeText)", clock: together.timeText,
                                    kind: together.kind)
        }
        // Every write tells the whole app that settings changed; most checks change nothing.
        if sent != before { UserDefaults.standard.set(sent.sorted(), forKey: Self.sentKey) }
    }
}
