import AppKit
import BellCore

/// Posts a notification the day before a task's milestone and on the day (see
/// `MilestoneReminder`). Looks every few minutes and when the Mac wakes; what went out is
/// remembered here, not in the task's files, so a restart does not post it again.
@MainActor
final class MilestoneReminders {
    private static let sentKey = "milestones.reminded"
    private static let interval: TimeInterval = 10 * 60

    private let tasks: TaskStore
    private let notifier: Notifier
    private var timer: Timer?
    private var inFlight: Set<String> = []

    init(tasks: TaskStore, notifier: Notifier) {
        self.tasks = tasks
        self.notifier = notifier
    }

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        // The notification permission is read in the background at launch.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            self?.check()
        }
    }

    func check(now: Date = Date()) {
        // Until the permission is known a notification could be dropped, yet counted as sent.
        guard Notifier.isOn(Notifier.Key.milestone), notifier.permission != .unknown else { return }
        let before = Set(UserDefaults.standard.stringArray(forKey: Self.sentKey) ?? [])
        let sent = before.subtracting(MilestoneReminder.stale(before, now: now))
        if sent != before { UserDefaults.standard.set(sent.sorted(), forKey: Self.sentKey) }
        let expires = Calendar.current.dateInterval(of: .day, for: now)?.end
        for due in MilestoneReminder.due(tasks: tasks.tasks, now: now, sent: sent.union(inFlight)) {
            inFlight.insert(due.key)
            notifier.postBackground(.task, id: due.taskID.uuidString, key: due.key, title: due.title, body: due.body,
                                    kind: .reminder, expiresAt: expires) { [weak self] accepted in
                guard let self else { return }
                self.inFlight.remove(due.key)
                guard accepted else { return }
                var current = Set(UserDefaults.standard.stringArray(forKey: Self.sentKey) ?? [])
                current.insert(due.key)
                UserDefaults.standard.set(current.sorted(), forKey: Self.sentKey)
            }
        }
    }
}
