import AppKit
import BellCore
import BellSupport
import BellUI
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
        /// A sound with each: the banner's own, or a beep when only bubbles show.
        static let sound = "notify.sound"
        /// An MR asks the user to review it, or a colleague nudges about one.
        static let assigned = "notify.assigned"
        /// A colleague sends a report or a message.
        static let peers = "notify.peers"
    }

    private(set) var permission: Permission = .unknown
    /// macOS "显示预览" is "never": banners then say only "1 个通知". "When unlocked"
    /// shows them whenever the user is there to read them.
    private(set) var previewsHidden = false
    private(set) var systemCanPresent = false
    private var systemCenterAvailable = false
    /// Sounds for this app are off in macOS's notification settings: the beep keeps quiet too.
    private var systemSoundOff = false

    var systemChannelAvailable: Bool { Self.isOn(Key.system) && systemCanPresent }
    var bubbleChannelEnabled: Bool { Entry.desktop && Self.isOn(Key.bubble) }
    var hasEnabledDeliveryChannel: Bool { systemChannelAvailable || bubbleChannelEnabled }
    /// A notification was clicked; the session id it was about.
    @ObservationIgnored var onOpen: ((String) -> Void)?
    /// A notification about a review, a weekly report or a task was clicked; which, and its id.
    @ObservationIgnored var onOpenBackground: ((BackgroundWork, String) -> Void)?
    /// The one banner that stood for several was clicked.
    @ObservationIgnored var onOpenWorkspace: (() -> Void)?
    /// What to post and take back, for the bubbles beside the desktop icon.
    @ObservationIgnored var onChanges: ((Notices.Changes) -> BubbleOffer?)?

    /// The sessions as last seen. Nil until the first poll, which only sets the baseline:
    /// a restart must not announce everything that was already so.
    @ObservationIgnored private var previous: [String: Session]?
    /// Notices waiting on the check whether their terminal is in view, by id, with the
    /// check each belongs to.
    @ObservationIgnored private var checking: [String: Int] = [:]
    @ObservationIgnored private var checkCount = 0
    /// What came in during 会议模式, shown when it ends.
    @ObservationIgnored private var held = HeldNotices()
    private struct Receipt {
        let expiresAt: Date?
        let resolve: (Bool) -> Void
        var isCurrent: Bool { expiresAt.map { $0 > Date() } ?? true }
    }
    @ObservationIgnored private var heldReceipts: [String: Receipt] = [:]
    @ObservationIgnored private var snoozedNotices: [String: SnoozedNotice] = [:]
    @ObservationIgnored private var snoozes: [String: Task<Void, Never>] = [:]
    /// The notices the last summary banner stands for; once none is left, it goes too.
    @ObservationIgnored private var summarized: Set<String> = []
    @ObservationIgnored private var lastShowsContent = Notifier.isOn(Key.showContent)
    @ObservationIgnored private var privacyEpoch = 0
    @ObservationIgnored private let log = AppLog("notify")

    private var center: UNUserNotificationCenter { .current() }

    static var settingsURL: URL? {
        URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(Bundle.main.bundleIdentifier ?? "")")
    }

    /// A reminder's banner has the bubble's two buttons.
    nonisolated static let reminderCategory = "reminder"
    nonisolated static let dismissAction = "reminder.dismiss"
    nonisolated static let snoozeAction = "reminder.snooze"
    /// The banner that stands for several at once.
    nonisolated static let summaryID = "lumo.summary"
    /// Reminders put off, kept for a restart (`SnoozedNotice`).
    private static let snoozedKey = "notify.snoozed"

    override init() {
        super.init()
        center.delegate = self
        let dismiss = UNNotificationAction(identifier: Self.dismissAction, title: "知道了", options: [])
        let snooze = UNNotificationAction(identifier: Self.snoozeAction, title: "10 分钟后再提醒", options: [])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.reminderCategory, actions: [dismiss, snooze], intentIdentifiers: []),
        ])
        MeetingMode.shared.onEnd = { [weak self] in self?.releaseHeld() }
        NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshPrivacy() }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in await self?.refresh() }
        }
        Task { await refresh() }
        restoreSnoozed()
    }

    func update(_ live: [String: Session]) {
        guard let previous else {
            previous = live
            return
        }
        self.previous = live
        let changes = Notices.changes(from: previous, to: live, prefs: Self.prefs)
        withdraw(changes.withdraw)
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

    /// Notices no longer true: gone from the bubbles, the meeting's hold and the center.
    private func withdraw(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        var unsnoozed = false
        for id in ids {
            checking[id] = nil
            heldReceipts.removeValue(forKey: id)?.resolve(false)
            snoozes.removeValue(forKey: id)?.cancel()
            if snoozedNotices.removeValue(forKey: id) != nil { unsnoozed = true }
        }
        if unsnoozed { saveSnoozed() }
        held.apply(Notices.Changes(withdraw: ids))
        _ = onChanges?(Notices.Changes(withdraw: ids))
        center.removePendingNotificationRequests(withIdentifiers: ids)
        center.removeDeliveredNotifications(withIdentifiers: ids)
        clearSummary(of: ids)
    }

    /// Background notices of `kind` that are no longer true, such as an MR gone from 待我审查.
    func withdrawBackground(_ work: BackgroundWork, ids: [String], kind: Notice.Kind) {
        withdraw(ids.map { Notice.id(work.prefix + $0, kind) })
    }

    /// A bubble was put away or opened: its copy in Notification Center is done with.
    func clearDelivered(_ id: String) {
        center.removeDeliveredNotifications(withIdentifiers: [id])
        clearSummary(of: [id])
    }

    /// The summary banner goes once nothing it stood for is left.
    private func clearSummary(of ids: [String]) {
        guard !summarized.isEmpty else { return }
        summarized.subtract(ids)
        if summarized.isEmpty { center.removeDeliveredNotifications(withIdentifiers: [Self.summaryID]) }
    }

    private func visiblePayload(_ notice: Notice) -> Notice {
        Self.isOn(Key.showContent) ? notice : notice.redacted()
    }

    private func refreshPrivacy() {
        let showsContent = Self.isOn(Key.showContent)
        guard showsContent != lastShowsContent else { return }
        lastShowsContent = showsContent
        guard !showsContent else { return }
        privacyEpoch += 1
        let scrub = Notices.Changes(redactQueued: true)
        held.apply(scrub)
        snoozedNotices = snoozedNotices.mapValues { SnoozedNotice(notice: $0.notice.redacted(), until: $0.until) }
        saveSnoozed()
        _ = onChanges?(scrub)
        // macOS cannot edit a delivered card in place. Clear this app's old
        // copies immediately, and scrub a request if its submission was in flight.
        center.removeAllPendingNotificationRequests()
        center.removeAllDeliveredNotifications()
    }

    /// An enabled switch isn't receipt: only an accepted bubble/system request
    /// marks a reminder sent. A meeting queues it without marking it sent.
    private func deliver(_ notices: [Notice], sound: Bool, receipts: [String: Receipt] = [:],
                         afterMeeting: Bool = false) {
        let current = notices.filter { notice in
            guard let receipt = receipts[notice.id], !receipt.isCurrent else { return true }
            receipt.resolve(false)
            return false
        }.map(visiblePayload)
        guard !current.isEmpty else { return }
        let kinds = current.map(\.kind.rawValue).joined(separator: ",")
        if MeetingMode.shared.isOn {
            let holdable = current.filter { $0.kind != .done && $0.kind != .lightReminder }
            for notice in current {
                guard let receipt = receipts[notice.id] else { continue }
                guard hasEnabledDeliveryChannel, holdable.contains(where: { $0.id == notice.id }) else {
                    receipt.resolve(false)
                    continue
                }
                heldReceipts.updateValue(receipt, forKey: notice.id)?.resolve(false)
            }
            held.apply(Notices.Changes(post: holdable.filter { receipts[$0.id] == nil || heldReceipts[$0.id] != nil }))
            log.info("held \(holdable.count) \(kinds) during a meeting")
            return
        }

        let bubbles = onChanges?(Notices.Changes(post: current)) ?? BubbleOffer()
        var routes = current.map { notice in
            NoticeRoute.system(for: notice.kind, available: systemChannelAvailable,
                               bubblePresented: bubbles.presented.contains(notice.id),
                               centerAvailable: systemCenterAvailable)
        }
        // Several banners at once: one that stands for them all, sounding once.
        let banners = zip(current, routes).filter { $0.1 == .banner }.map(\.0)
        let summarizes = BannerBatch.coalesce(routes, centerAvailable: systemCenterAvailable)
        if let summarizes { routes = summarizes }
        if sound && Self.isOn(Key.sound) && !systemSoundOff && !bubbles.presented.isEmpty && banners.isEmpty {
            NSSound.beep()
        }
        log.info("deliver \(kinds): on-screen bubbles=\(bubbles.presented.count), banners=\(banners.count)")
        Task { @MainActor [weak self] in
            let summarized = summarizes == nil ? false
                : await self?.postSummary(of: banners, afterMeeting: afterMeeting) ?? false
            for (notice, route) in zip(current, routes) {
                let viaSystem = await self?.post(notice, route: route) ?? false
                let inSummary = summarized && banners.contains { $0.id == notice.id }
                receipts[notice.id]?.resolve(bubbles.accepted.contains(notice.id) || viaSystem || inSummary)
            }
        }
    }

    /// One banner for several notices: how many, and the first few titles.
    private func postSummary(of notices: [Notice], afterMeeting: Bool) async -> Bool {
        guard systemChannelAvailable else { return false }
        let content = UNMutableNotificationContent()
        content.title = BannerBatch.title(count: notices.count, afterMeeting: afterMeeting,
                                          sessionsOnly: notices.allSatisfy { BackgroundWork.parse($0.session) == nil })
        content.body = BannerBatch.body(notices.map { visiblePayload($0).title })
        content.userInfo = ["summary": true]
        let sounds = notices.contains { !Self.isSilent($0) }
        content.sound = sounds && Self.isOn(Key.sound) ? .default : nil
        let request = UNNotificationRequest(identifier: Self.summaryID, content: content, trigger: nil)
        let accepted = await withCheckedContinuation { continuation in
            center.add(request) { [log] error in
                if let error { log.error("posting a summary failed: \(String(describing: error))") }
                continuation.resume(returning: error == nil)
            }
        }
        if accepted { summarized = Set(notices.map(\.id)) }
        return accepted
    }

    /// A finished round of a session is good news; a light reminder says nothing aloud. A
    /// review or a report that finished still sounds: nobody watched it.
    private static func isSilent(_ notice: Notice) -> Bool {
        notice.kind == .lightReminder || (notice.silent && BackgroundWork.parse(notice.session) == nil)
    }

    /// A previously accepted sticky reminder may be evicted from the desktop stack.
    func evicted(_ notices: [Notice]) {
        guard systemChannelAvailable, systemCenterAvailable else { return }
        Task { @MainActor [weak self] in
            for notice in notices where notice.kind == .reminder {
                _ = await self?.post(notice, route: .centerOnly)
            }
        }
    }

    private func releaseHeld() {
        let notices = held.release()
        let receipts = heldReceipts
        heldReceipts = [:]
        deliver(notices, sound: true, receipts: receipts, afterMeeting: true)
    }

    func redeliverSnoozed(_ notice: Notice) {
        deliver([notice], sound: true)
    }

    func snooze(_ notice: Notice) {
        schedule(SnoozedNotice(notice: visiblePayload(notice), until: Date().addingTimeInterval(BubbleQueue.snooze)))
        saveSnoozed()
    }

    /// `minimumDelay` gives the bubbles and the permission check time at launch.
    private func schedule(_ item: SnoozedNotice, minimumDelay: TimeInterval = 0) {
        let id = item.notice.id
        snoozes.removeValue(forKey: id)?.cancel()
        snoozedNotices[id] = item
        snoozes[id] = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(minimumDelay, item.until.timeIntervalSinceNow))) } catch { return }
            guard let self, let item = self.snoozedNotices.removeValue(forKey: id) else { return }
            self.snoozes[id] = nil
            self.saveSnoozed()
            self.redeliverSnoozed(item.notice)
        }
    }

    /// What was put off before a restart comes back on time, or soon after launch if
    /// that time has passed.
    private func restoreSnoozed() {
        for item in SnoozedNotice.decode(UserDefaults.standard.data(forKey: Self.snoozedKey)) {
            schedule(item, minimumDelay: 5)
        }
    }

    private func saveSnoozed() {
        if snoozedNotices.isEmpty {
            UserDefaults.standard.removeObject(forKey: Self.snoozedKey)
        } else {
            UserDefaults.standard.set(SnoozedNotice.encode(Array(snoozedNotices.values)), forKey: Self.snoozedKey)
        }
    }

    /// Show the macOS prompt only when the user asks for it.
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
        let (status, previews, alerts, inCenter, soundOff) = await withCheckedContinuation { continuation in
            center.getNotificationSettings { settings in
                continuation.resume(returning: (settings.authorizationStatus, settings.showPreviewsSetting,
                                                settings.alertSetting == .enabled && settings.alertStyle != .none,
                                                settings.notificationCenterSetting == .enabled,
                                                settings.soundSetting == .disabled))
            }
        }
        switch status {
        case .notDetermined: permission = .notAsked
        case .denied: permission = .denied
        default: permission = .allowed
        }
        previewsHidden = previews == .never
        systemCanPresent = permission == .allowed && (alerts || inCenter)
        systemCenterAvailable = permission == .allowed && inCenter
        systemSoundOff = permission == .allowed && soundOff
    }

    /// Exercises the system notification channel independently of Claude hooks.
    func sendTestNotification() async -> Bool {
        await refresh()
        guard systemChannelAvailable else { return false }
        let content = UNMutableNotificationContent()
        content.title = "\(AppBrand.displayName) 测试通知"
        content.body = "看到这条通知，说明 macOS 通知可以送达。"
        content.sound = .default
        let request = UNNotificationRequest(identifier: "lumo.test-notification", content: content, trigger: nil)
        return await withCheckedContinuation { continuation in
            center.add(request) { error in
                continuation.resume(returning: error == nil)
            }
        }
    }

    /// A code review or a weekly report ended, or a task needs a look. None of them is a
    /// session LUMO lists, so this goes around `Notices`, to the same places the
    /// switches in Settings choose.
    /// `key` tells apart several notices about the same item, such as two milestones of a
    /// task, so one does not replace the other.
    func postBackground(_ work: BackgroundWork, id: String, key: String? = nil, title: String, body: String,
                        clock: String? = nil, kind: Notice.Kind, expiresAt: Date? = nil,
                        onReceipt: ((Bool) -> Void)? = nil) {
        guard Self.wants(work, kind: kind) else {
            onReceipt?(false)
            return
        }
        let suffix = key.map { "#" + NoticeTransportKey.opaque($0) } ?? ""
        let notice = Notice(session: work.prefix + id + suffix,
                            kind: kind, title: title, body: body, clock: clock, privacyTitle: work.privateHeadline)
        let receipts = onReceipt.map { [notice.id: Receipt(expiresAt: expiresAt, resolve: $0)] } ?? [:]
        deliver([notice], sound: kind != .lightReminder, receipts: receipts)
    }

    /// Every switch defaults to on.
    nonisolated static func isOn(_ key: String) -> Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? true
    }

    /// Settings › 通知 › 什么时候通知, for work outside the sessions: a review, a report or
    /// a summary ending follows 做完 and 出错; MRs and colleagues have switches of their own.
    static func wants(_ work: BackgroundWork, kind: Notice.Kind, isOn: (String) -> Bool = isOn) -> Bool {
        switch work {
        case .review, .weekly, .task:
            switch kind {
            case .done: isOn(Key.done)
            case .failed: isOn(Key.failed)
            default: true
            }
        case .assigned: isOn(Key.assigned)
        case .incoming, .message, .requirement, .access: isOn(Key.peers)
        case .reminder, .update, .setup: true
        }
    }

    private static var prefs: NoticePrefs {
        NoticePrefs(
            waiting: isOn(Key.waiting),
            failed: isOn(Key.failed),
            done: isOn(Key.done),
            showContent: isOn(Key.showContent),
            longRound: UserDefaults.standard.object(forKey: Key.longRound) as? Double ?? NoticePrefs.longRoundChoices[0]
        )
    }

    private func post(_ input: Notice, route: NoticeRoute) async -> Bool {
        guard route != .none, systemChannelAvailable else { return false }
        let notice = visiblePayload(input)
        let postingEpoch = privacyEpoch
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
        info["privacyTitle"] = notice.privacyTitle
        if route == .centerOnly {
            content.interruptionLevel = .passive
            info["centerOnly"] = true
        }
        content.userInfo = info
        content.sound = (route == .centerOnly || Self.isSilent(notice) || !Self.isOn(Key.sound)) ? nil : .default
        let request = UNNotificationRequest(identifier: notice.id, content: content, trigger: nil)
        let kind = notice.kind.rawValue
        let accepted = await withCheckedContinuation { continuation in
            center.add(request) { [log] error in
                if let error { log.error("posting \(kind) failed: \(String(describing: error))") }
                continuation.resume(returning: error == nil)
            }
        }
        if accepted, postingEpoch != privacyEpoch || !Self.isOn(Key.showContent), notice != notice.redacted() {
            // A request submitted just before the switch may complete after scrubbing.
            center.removePendingNotificationRequests(withIdentifiers: [notice.id])
            center.removeDeliveredNotifications(withIdentifiers: [notice.id])
            return await post(notice.redacted(), route: route)
        }
        if accepted { log.debug("posted \(kind)") }
        return accepted
    }
}

extension Notifier: UNUserNotificationCenterDelegate {
    /// The panel makes LUMO the active app; banners still show then.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        if notification.request.content.userInfo["centerOnly"] as? Bool == true { return [.list] }
        return [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let content = response.notification.request.content
        let info = content.userInfo
        if info["summary"] as? Bool == true {
            await MainActor.run { onOpenWorkspace?() }
            return
        }
        // Dealt with on the banner: its bubble is done with too.
        let id = response.notification.request.identifier
        await MainActor.run { _ = onChanges?(Notices.Changes(withdraw: [id])) }
        switch response.actionIdentifier {
        case Self.dismissAction:
            return
        case Self.snoozeAction:
            guard let session = info["notice"] as? String else { return }
            let notice = Notice(session: session, kind: .reminder, title: content.title,
                                subtitle: content.subtitle.isEmpty ? nil : content.subtitle,
                                body: content.body.isEmpty ? nil : content.body, clock: info["clock"] as? String,
                                privacyTitle: info["privacyTitle"] as? String)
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

/// Work LUMO runs in the background, outside any session it lists.
enum BackgroundWork: String, CaseIterable, Sendable {
    case review
    case weekly
    /// A development task, by its id: a milestone coming up, or its summary written.
    case task
    /// One of the user's own reminders, by its id: nothing to open, it only says it.
    case reminder
    /// A newer LUMO, by its version: a click installs it.
    case update
    /// A review report a colleague sent, by its inbox id: a click opens it.
    case incoming
    /// A chat message from a colleague, by its conversation id: a click opens the conversation.
    case message
    /// An MR naming the user as a reviewer, by its link, or empty for several: a click
    /// readies a review of it, or shows 待我审查.
    case assigned
    /// A requirement someone confirmed in Feishu, by its id: a click opens it.
    case requirement
    /// Someone asked for access to the Feishu bot, by the request's id: a click opens
    /// Settings › 飞书机器人, where it waits.
    case access
    /// A setup step that is off, by the step: a click opens the setup window.
    case setup

    /// What clicking its bubble does.
    var openTitle: String {
        switch self {
        case .review: "打开审查"
        case .weekly: "打开周报"
        case .task: "打开任务"
        case .reminder: "知道了"
        case .update: "安装更新"
        case .incoming: "查看"
        case .message: "回复"
        case .assigned: "去审查"
        case .requirement: "查看需求"
        case .access: "去审批"
        case .setup: "去打开"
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

private extension BackgroundWork {
    var privateHeadline: String {
        switch self {
        case .review: "有一条代码审查更新"
        case .weekly: "有一条周报更新"
        case .task: "有一条开发任务提醒"
        case .reminder: "有一条定时提醒"
        case .update: "有一条软件更新提醒"
        case .incoming: "有同事发来报告"
        case .message: "有同事发来消息"
        case .assigned: "有 MR 等你审查"
        case .requirement: "有新的需求"
        case .access: "有人申请开通飞书机器人"
        case .setup: "有一项设置没打开"
        }
    }
}
