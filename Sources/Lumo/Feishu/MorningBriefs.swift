import AppKit
import BellCore
import BellSupport
import Foundation

/// 早报: each admin's morning card in their direct chat. Sent by itself on workdays at the
/// start of the working day set in Settings › 定时提醒, or soon after the Mac wakes if it
/// slept through it; and whenever an admin asks with 「早报」 or the help card's button.
@MainActor
final class MorningBriefs {
    enum Key {
        /// Whether it goes out by itself; on unless switched off.
        static let auto = "feishu.brief.auto"
        /// `MorningBrief.day(of:)` of the last one sent.
        static let sentOn = "feishu.brief.sentOn"
    }

    /// How often the time is looked at.
    private static let interval: TimeInterval = 60
    /// After a failed try, the next waits this long: a brief reads GitLab every time.
    private static let retryAfter: TimeInterval = 10 * 60

    weak var channel: FeishuChannel?
    /// 待我审查, asked again for each brief.
    weak var assigned: AssignedReviewStore?
    var holidays: HolidayUpdater?
    /// Requirements in and not looked at yet.
    var newRequirements: () -> [Requirement] = { [] }

    private var timer: Timer?
    private var sending = false
    private var triedAt: Date?
    private let defaults: UserDefaults
    private let log = AppLog("feishu")

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    static var isAuto: Bool { UserDefaults.standard.object(forKey: Key.auto) as? Bool ?? true }

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            // The network is not always back the moment the Mac wakes.
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(20))
                self?.check()
            }
        }
    }

    /// Sends today's brief to every admin when it is due.
    func check(now: Date = Date()) {
        guard Self.isAuto, !sending, let channel, let holidays else { return }
        if let triedAt, now.timeIntervalSince(triedAt) < Self.retryAfter { return }
        let admins = channel.people.filter(\.isAdmin)
        guard admins.contains(where: { channel.bot($0.bot)?.isConnected == true }) else { return }
        Task { await holidays.refresh() }
        let schedule = WorkSchedule.decode(defaults.data(forKey: DailyReminders.scheduleKey) ?? Data())
        guard MorningBrief.isDue(now: now, schedule: schedule, isWorkday: holidays.calendar.isWorkday(now),
                                 sentOn: defaults.string(forKey: Key.sentOn)) else { return }
        sending = true
        triedAt = now
        log.info("morning brief due for \(admins.count) admins")
        Task {
            for admin in admins { await send(to: admin.id) }
            sending = false
        }
    }

    /// 「早报」 from an admin. Asked in a group, it goes to their direct chat and the group is
    /// told where; reading GitLab takes a few seconds, so the message is marked meanwhile.
    func answer(_ message: RemoteMessage) async {
        guard let channel else { return }
        let working = await channel.markWorking(message.messageID, via: message.bot)
        let card = MorningBrief.card(await content(for: message.senderID, via: message.bot))
        let ok: Bool
        if message.chatKind == .group {
            ok = await deliver(card, to: message.senderID)
            let note = ok ? "早报只在私聊里看，已经私聊发给你了。" : "早报只在私聊里看。私聊没发出去，直接私聊机器人发「早报」。"
            await channel.reply(FeishuCard(title: "", tone: .grey, blocks: [note]), to: message,
                                outcome: ok ? "早报改为私聊发送" : "早报没能私聊发出")
        } else {
            ok = await channel.reply(card, to: message, outcome: "已回复早报") != nil
            if ok { noteSent() }
        }
        await channel.settle(message.messageID, via: message.bot, mark: working, ok: ok)
    }

    /// Builds the brief for one admin and sends it to their direct chat.
    @discardableResult
    func send(to openID: String) async -> Bool {
        guard let bot = channel?.bot(for: openID)?.appID else { return false }
        return await deliver(MorningBrief.card(await content(for: openID, via: bot)), to: openID)
    }

    private func deliver(_ card: FeishuCard, to openID: String) async -> Bool {
        guard await channel?.send(card, to: .person(openID), outcome: "早报") != nil else { return false }
        noteSent()
        return true
    }

    /// One sent today, by itself or asked for, is enough: the automatic one is not repeated.
    private func noteSent() {
        defaults.set(MorningBrief.day(of: Date()), forKey: Key.sentOn)
    }

    private func content(for openID: String, via botID: String) async -> MorningBrief.Content {
        guard let channel else {
            return .init(meetings: .ready([]), reviews: .ready([]), owed: .ready([]), live: [], newRequirements: [], tasks: [],
                         showContent: false)
        }
        let meetings: MorningBrief.Meetings = switch await channel.meetings.meetings(of: openID, via: botID, in: .day(of: Date()), ask: false) {
        case .ready(let list): .ready(list)
        case .needsGrant: .notGranted
        case .failed(let reason): .failed(reason)
        }
        var reviews: MorningBrief.Part<[AssignedMergeRequest]> = .ready([])
        if let assigned {
            do {
                reviews = .ready(try await assigned.fetchWaiting())
            } catch {
                reviews = .failed(error.localizedDescription)
            }
        }
        let owed: MorningBrief.Part<[ReviewChase.Group]>
        do {
            owed = .ready(try await channel.chase.owed())
        } catch {
            owed = .failed(error.localizedDescription)
        }
        let (live, _, tasks) = channel.readState?() ?? ([], [], [])
        return .init(meetings: meetings, reviews: reviews, owed: owed, live: live, newRequirements: newRequirements(), tasks: tasks,
                     showContent: defaults.bool(forKey: FeishuChannel.Key.showContent))
    }
}
