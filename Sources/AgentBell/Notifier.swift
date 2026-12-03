import AppKit
import BellCore
import Observation
import UserNotifications

/// Posts and withdraws the system notifications (DESIGN.md §3.5, UI_DESIGN.md §5).
@MainActor
@Observable
final class Notifier: NSObject {
    enum Permission: Equatable {
        case unknown
        case notAsked
        case allowed
        case denied
    }

    /// Keys of the switches in Settings; all default to on.
    enum Key {
        static let waiting = "notify.waiting"
        static let failed = "notify.failed"
        static let done = "notify.done"
        static let showContent = "notify.showContent"
        /// A task's milestone is tomorrow or today.
        static let milestone = "notify.milestone"
        /// Seconds a round must run before its end is worth a notification.
        static let longRound = "notify.longRound"
        /// Where they go: macOS notifications, and the bubbles beside the desktop icon.
        static let system = "notify.system"
        static let bubble = "notify.bubble"
    }

    private(set) var permission: Permission = .unknown
    /// macOS "显示预览" is "never": banners then say only "1 个通知". "When unlocked"
    /// shows them whenever the user is there to read them.
    private(set) var previewsHidden = false
    /// A notification was clicked; the session id it was about.
    @ObservationIgnored var onOpen: ((String) -> Void)?
    /// A notification about a review, a weekly report or a task was clicked; which, and its id.
    @ObservationIgnored var onOpenBackground: ((BackgroundWork, String) -> Void)?
    /// What to post and take back, for the bubbles beside the desktop icon.
    @ObservationIgnored var onChanges: ((Notices.Changes) -> Void)?

    /// The sessions as last seen. Nil until the first poll, which only sets the baseline:
    /// a restart must not announce everything that was already so.
    @ObservationIgnored private var previous: [String: Session]?
    /// Notices waiting on the check whether their terminal is in view, by id, with the
    /// check each belongs to.
    @ObservationIgnored private var checking: [String: Int] = [:]
    @ObservationIgnored private var checkCount = 0
    /// What came in during 会议模式, shown when it ends.
    @ObservationIgnored private var held = HeldNotices()
    @ObservationIgnored private let log = AppLog("notify")

    private var center: UNUserNotificationCenter { .current() }

    static var settingsURL: URL? {
        URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(Bundle.main.bundleIdentifier ?? "")")
    }

    /// A reminder's banner has the bubble's two buttons.
    nonisolated static let reminderCategory = "reminder"
    nonisolated static let dismissAction = "reminder.dismiss"
    nonisolated static let snoozeAction = "reminder.snooze"

    override init() {
        super.init()
        center.delegate = self
        let dismiss = UNNotificationAction(identifier: Self.dismissAction, title: "知道了", options: [])
        let snooze = UNNotificationAction(identifier: Self.snoozeAction, title: "10 分钟后再提醒", options: [])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.reminderCategory, actions: [dismiss, snooze], intentIdentifiers: []),
        ])
        MeetingMode.shared.onEnd = { [weak self] in self?.releaseHeld() }
        Task { await refresh() }
    }

    func update(_ live: [String: Session]) {
        guard let previous else {
            previous = live
            return
        }
        self.previous = live
        let changes = Notices.changes(from: previous, to: live, prefs: Self.prefs)
        if !changes.withdraw.isEmpty {
            for id in changes.withdraw { checking[id] = nil }
            held.apply(Notices.Changes(withdraw: changes.withdraw))
            onChanges?(Notices.Changes(withdraw: changes.withdraw))
            // Taken back even with system notifications off: some may be from before.
            center.removeDeliveredNotifications(withIdentifiers: changes.withdraw)
        }
        guard !changes.post.isEmpty else { return }
        checkCount += 1
        let check = checkCount
        for notice in changes.post { checking[notice.id] = check }
        let sessions = changes.post.compactMap { live[$0.session] }
        Task {
            let watched = await TerminalJumper.watched(sessions)
            // Dropped meanwhile: taken back, or replaced by a newer notice.
            let post = changes.post.filter { checking[$0.id] == check && !watched.contains($0.session) }
            for notice in changes.post where checking[notice.id] == check { checking[notice.id] = nil }
            if !watched.isEmpty { log.info("held back \(changes.post.count - post.count) for a watched terminal") }
            guard !post.isEmpty else { return }
            self.deliver(post, sound: post.contains { !$0.silent })
        }
    }

    /// To the bubbles and the banners; held instead while 会议模式 is on.
    private func deliver(_ notices: [Notice], sound: Bool) {
        let kinds = notices.map(\.kind.rawValue).joined(separator: ",")
        if MeetingMode.shared.isOn {
            log.info("held \(kinds) during a meeting")
            held.apply(Notices.Changes(post: notices))
            return
        }
        onChanges?(Notices.Changes(post: notices))
        guard Self.isOn(Key.system) else {
            log.info("deliver \(kinds): bubbles only, system notifications off")
            return
        }
        let bubbleShows = Self.bubbleShowsIt
        let banners = notices.filter { Self.needsBanner($0, bubbleShows: bubbleShows) }
        log.info("deliver \(kinds): bubble=\(Self.bubblesOn ? (bubbleShows ? "shown" : "away") : "off") banners=\(banners.count)")
        banners.forEach { post($0) }
        // The bubble is silent; keep the sound the banner would have made.
        if bubbleShows && sound && banners.isEmpty { NSSound.beep() }
    }

    /// Pushed out of the bubbles by what matters more. A reminder still has to be said,
    /// so it goes to Notification Center, quietly; a session stays in the panel.
    func evicted(_ notices: [Notice]) {
        guard Self.isOn(Key.system) else { return }
        let reminders = notices.filter { $0.kind == .reminder }
        if !reminders.isEmpty { log.info("\(reminders.count) reminder(s) pushed out of the bubbles, sent to Notification Center") }
        reminders.forEach { post($0, quiet: true) }
    }

    /// The bubble already shows it to someone at the computer, so a banner would say it
    /// twice (HIG); away, the banner waits in Notification Center. A reminder every so
    /// often has a banner only where there are no bubbles: later it is no use.
    private static func needsBanner(_ notice: Notice, bubbleShows: Bool) -> Bool {
        switch notice.kind {
        case .lightReminder: !bubblesOn
        case .waiting, .failed, .done, .reminder: !bubbleShows
        }
    }

    /// The meeting is over: what is still true, said now.
    private func releaseHeld() {
        let notices = held.release()
        guard !notices.isEmpty else { return }
        log.info("meeting over, showing \(notices.count) held")
        deliver(notices, sound: true)
    }

    /// 10 分钟后再提醒 on a banner: back the way it came, unless a meeting holds it.
    private func snooze(_ notice: Notice) {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(BubbleQueue.snooze))
            self?.deliver([notice], sound: true)
        }
    }

    /// Shows the system's own prompt. Asked only once the user connected the hooks.
    func requestPermission() async {
        // The completion form: the async one sends the center across actors.
        let failure: (any Error)? = await withCheckedContinuation { continuation in
            center.requestAuthorization(options: [.alert, .sound]) { _, error in
                continuation.resume(returning: error)
            }
        }
        if let failure {
            log.error("notification authorization failed: \(String(describing: failure))")
        }
        await refresh()
    }

    func refresh() async {
        // The settings object is not Sendable; only the two values cross over.
        let (status, previews) = await withCheckedContinuation { continuation in
            center.getNotificationSettings { settings in
                continuation.resume(returning: (settings.authorizationStatus, settings.showPreviewsSetting))
            }
        }
        switch status {
        case .notDetermined: permission = .notAsked
        case .denied: permission = .denied
        default: permission = .allowed
        }
        previewsHidden = previews == .never
    }

    /// Exercises the system notification channel independently of Claude hooks.
    func sendTestNotification() async -> Bool {
        await refresh()
        guard permission == .allowed else { return false }
        let content = UNMutableNotificationContent()
        content.title = "\(AppBrand.displayName) 测试提醒"
        content.body = "看到这条提醒，说明 macOS 通知可以送达。"
        content.sound = .default
        let request = UNNotificationRequest(identifier: "agentbell.test-notification", content: content, trigger: nil)
        return await withCheckedContinuation { continuation in
            center.add(request) { error in
                continuation.resume(returning: error == nil)
            }
        }
    }

    /// A code review or a weekly report ended, or a task needs a look. None of them is a
    /// session AgentBell lists, so this goes around `Notices`, to the same places the
    /// switches in Settings choose.
    /// `key` tells apart several notices about the same item, such as two milestones of a
    /// task, so one does not replace the other.
    func postBackground(_ work: BackgroundWork, id: String, key: String? = nil, title: String, body: String,
                        clock: String? = nil, kind: Notice.Kind) {
        let notice = Notice(session: work.prefix + id + (key.map { "#" + $0 } ?? ""),
                            kind: kind, title: title, body: body, clock: clock)
        // The bubbles check their own switch. A light reminder never rings.
        deliver([notice], sound: kind != .lightReminder)
    }

    /// Every switch defaults to on.
    static func isOn(_ key: String) -> Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? true
    }

    /// The bubble beside the desktop icon already shows the notice to someone at the
    /// computer; a banner as well would say it twice (HIG). Away, the banner still goes
    /// out and waits in Notification Center.
    private static var bubbleShowsIt: Bool {
        bubblesOn && BubbleController.userIsActive
    }

    private static var bubblesOn: Bool { Entry.desktop && isOn(Key.bubble) }

    private static var prefs: NoticePrefs {
        NoticePrefs(
            waiting: isOn(Key.waiting),
            failed: isOn(Key.failed),
            done: isOn(Key.done),
            showContent: isOn(Key.showContent),
            longRound: UserDefaults.standard.object(forKey: Key.longRound) as? Double ?? NoticePrefs.longRoundChoices[0]
        )
    }

    /// `quiet` for one said already, in a bubble.
    private func post(_ notice: Notice, quiet: Bool = false) {
        let content = UNMutableNotificationContent()
        content.title = notice.title
        if let subtitle = notice.subtitle { content.subtitle = subtitle }
        if let body = notice.body { content.body = body }
        // A review, a report, a task or a reminder: a click opens it, not a session.
        let background = BackgroundWork.parse(notice.session)
        content.threadIdentifier = background?.work.rawValue ?? notice.session
        var info: [AnyHashable: Any] = background.map { [$0.work.rawValue: $0.id] } ?? ["session": notice.session]
        if notice.kind.snoozes {
            content.categoryIdentifier = Self.reminderCategory
            // Enough to post it again from 10 分钟后再提醒.
            info["notice"] = notice.session
            if let clock = notice.clock { info["clock"] = clock }
        }
        content.userInfo = info
        // Background work always rang; a session's finished round is good news, so quiet,
        // and so is a light reminder.
        let silent = notice.kind == .lightReminder || (notice.silent && background == nil)
        content.sound = quiet || silent ? nil : .default
        let request = UNNotificationRequest(identifier: notice.id, content: content, trigger: nil)
        let kind = notice.kind.rawValue
        center.add(request) { [log] error in
            if let error {
                log.error("posting \(kind) failed: \(String(describing: error))")
            }
        }
        log.debug("posted \(kind)")
    }
}

extension Notifier: UNUserNotificationCenterDelegate {
    /// The panel makes AgentBell the active app; banners still show then.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let content = response.notification.request.content
        let info = content.userInfo
        switch response.actionIdentifier {
        case Self.dismissAction:
            return
        case Self.snoozeAction:
            guard let session = info["notice"] as? String else { return }
            let notice = Notice(session: session, kind: .reminder, title: content.title,
                                subtitle: content.subtitle.isEmpty ? nil : content.subtitle,
                                body: content.body.isEmpty ? nil : content.body, clock: info["clock"] as? String)
            await MainActor.run { snooze(notice) }
            return
        default:
            break
        }
        for work in BackgroundWork.allCases {
            guard let id = info[work.rawValue] as? String else { continue }
            await MainActor.run { onOpenBackground?(work, id) }
            return
        }
        guard let session = info["session"] as? String else { return }
        await MainActor.run { onOpen?(session) }
    }
}

/// Work AgentBell runs in the background, outside any session it lists.
enum BackgroundWork: String, CaseIterable, Sendable {
    case review
    case weekly
    /// A development task, by its id: a milestone coming up, or its summary written.
    case task
    /// One of the user's own reminders, by its id: nothing to open, it only says it.
    case reminder
    /// A newer AgentBell, by its version: a click installs it.
    case update

    /// What clicking its bubble does.
    var openTitle: String {
        switch self {
        case .review: "打开审查"
        case .weekly: "打开周报"
        case .task: "打开任务"
        case .reminder: "知道了"
        case .update: "安装更新"
        }
    }

    /// Bubble notices carry the id behind this prefix in place of a session.
    var prefix: String { rawValue + ":" }

    /// Whose a bubble notice is, and the id behind its prefix; nil for a session's own.
    static func parse(_ notice: String) -> (work: BackgroundWork, id: String)? {
        allCases.first { notice.hasPrefix($0.prefix) }.map { work in
            let rest = notice.dropFirst(work.prefix.count)
            return (work, String(rest.prefix { $0 != "#" }))
        }
    }
}
