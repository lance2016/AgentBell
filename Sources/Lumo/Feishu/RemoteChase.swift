import BellCore
import BellSupport
import Foundation

/// 催审查 from Feishu: an admin asks, the bot reads their open MRs on GitLab and answers
/// with who still owes a review; after 「发送」 each reviewer gets a card in a direct chat,
/// found by company email, so they need neither LUMO nor to have written to the bot.
@MainActor
final class RemoteChase {
    enum Key {
        /// The company's email domain: a reviewer is `<GitLab username>@<domain>`.
        static let domain = "feishu.chase.emailDomain"
        /// Exceptions as typed, one `username email` per line.
        static let overrides = "feishu.chase.emails"
        /// 「已看过」: by MR link, by reviewer username, the commit it was clicked at.
        static let seen = "feishu.chase.seen"
        /// Reviewer cards sent, `[message id, username]`, newest last, so a click can be
        /// checked against the card it came from.
        static let cards = "feishu.chase.cards"
    }

    /// Reviewer cards remembered for their 「已看过」.
    static let cardMemory = 300

    weak var channel: FeishuChannel?
    /// Whether this reviewer sent back a report of the MR at this commit over the LAN.
    var reportedBy: ((_ mergeRequest: String, _ head: String, _ reviewer: ReviewChase.Reviewer) -> Bool)?

    /// A list card waiting for 「发送」, by its message id. Only in memory: after a restart
    /// the list is asked for again.
    private struct Pending {
        let groups: [ReviewChase.Group]
        let bot: String
        let asker: String
    }

    private var pending: [String: Pending] = [:]
    private let nudges = NudgeLog()
    private let defaults: UserDefaults
    private let log = AppLog("feishu")

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    // MARK: Asking

    /// Answers under `messageID` with the list. `mark` puts the working mark on it while
    /// GitLab is read: a message, not a help card's button.
    func start(replyingTo messageID: String, via bot: String, asker openID: String, mark: Bool) async {
        guard let channel else { return }
        log.info("audit: chase asked by \(openID)")
        let working = mark ? await channel.markWorking(messageID, via: bot) : nil
        let card: FeishuCard
        var groups: [ReviewChase.Group] = []
        do {
            groups = try await owed()
            card = ChaseCards.list(groups)
        } catch {
            card = ChaseCards.failed(error.localizedDescription)
        }
        let id = await channel.reply(card, to: messageID, via: bot, outcome: "催审查清单，\(groups.count) 人")
        if let id, groups.contains(where: \.canSend) {
            pending[id] = Pending(groups: groups, bot: bot, asker: channel.name(of: openID) ?? "管理员")
        }
        if mark { await channel.settle(messageID, via: bot, mark: working, ok: id != nil) }
    }

    /// The admin's open MRs read from GitLab, by the reviewers who still owe them a review.
    func owed() async throws -> [ReviewChase.Group] {
        let (requests, usernames) = try await ReviewChase.fetch()
        forgetSeen(except: Set(requests.map(\.url)))
        return ReviewChase.plan(requests, me: usernames, sent: nudges.load().sent) { [weak self] request, reviewer in
            self?.isDone(request, reviewer) ?? false
        }
    }

    private func isDone(_ request: ReviewChase.Request, _ reviewer: ReviewChase.Reviewer) -> Bool {
        if !request.head.isEmpty, seen[request.url]?[reviewer.username] == request.head { return true }
        return reportedBy?(request.url, request.head, reviewer) ?? false
    }

    // MARK: Clicks

    /// A click on a list card or a reviewer card; nil when it is neither.
    func handleCard(_ click: FeishuEvent.CardAction) -> Data? {
        if click.value["action"] == ChaseCards.Name.seen { return markSeen(click) }
        guard [ChaseCards.Name.send, ChaseCards.Name.cancel].contains(click.name) else { return nil }
        guard channel?.people.first(where: { $0.id == click.operatorID })?.isAdmin == true else {
            log.info("audit: denied a chase list to \(click.operatorID)")
            return FeishuAPI.cardAnswer(toast: "只有管理员能操作", kind: .error, card: nil)
        }
        guard let plan = pending.removeValue(forKey: click.messageID) else {
            return FeishuAPI.cardAnswer(toast: "这张清单已经处理过或过期了，重新发「催审查」", kind: .info,
                                        card: ChaseCards.closed("这张清单已经处理过或过期了。"))
        }
        if click.name == ChaseCards.Name.cancel {
            return FeishuAPI.cardAnswer(toast: "已取消", kind: .info, card: ChaseCards.closed("已取消，没有发给任何人。"))
        }
        let picked = Set((click.formValue[ChaseCards.Name.people] ?? "").split(separator: ",").map {
            $0.trimmingCharacters(in: .whitespaces)
        })
        let chosen = plan.groups.filter { $0.canSend && picked.contains($0.reviewer.username) }
        guard !chosen.isEmpty else {
            pending[click.messageID] = plan
            return FeishuAPI.cardAnswer(toast: "至少选一个人", kind: .warning, card: nil)
        }
        log.info("audit: chase sent by \(click.operatorID) to \(chosen.count) reviewers")
        Task { await deliver(chosen, plan: plan, under: click.messageID) }
        let names = chosen.map(\.reviewer.displayName).joined(separator: "、")
        return FeishuAPI.cardAnswer(toast: "正在发送", kind: .info,
                                    card: ChaseCards.closed("正在私聊 \(names)，结果见下面的回复。"))
    }

    private func deliver(_ chosen: [ReviewChase.Group], plan: Pending, under listCard: String) async {
        guard let channel else { return }
        let domain = defaults.string(forKey: Key.domain) ?? ""
        let overrides = ReviewChase.parseOverrides(defaults.string(forKey: Key.overrides) ?? "")
        var sent: [String] = []
        var failed: [(name: String, reason: String)] = []
        for group in chosen {
            let reviewer = group.reviewer
            let key = ReviewChase.key(of: reviewer.username)
            // A second list sent meanwhile may have reminded them already.
            let recent = nudges.load().sent
            if group.requests.contains(where: { NudgePolicy.nextAllowed(recent, mergeRequest: $0.url, to: key) != nil }) {
                failed.append((reviewer.displayName, "刚催过"))
                continue
            }
            guard let email = ReviewChase.email(of: reviewer.username, domain: domain, overrides: overrides) else {
                failed.append((reviewer.displayName, "不知道他的邮箱，先在 LUMO 设置 › 飞书机器人 › 催审查里填公司邮箱后缀"))
                continue
            }
            let card = ChaseCards.reminder(for: reviewer, requests: group.requests, from: plan.asker)
            switch await channel.send(card, toEmail: email, via: plan.bot, outcome: "催审查 \(group.requests.count) 个 MR") {
            case .success(let id):
                sent.append(reviewer.displayName)
                rememberCard(id, for: reviewer.username)
                for request in group.requests {
                    _ = try? nudges.add(sent: NudgeNote(mergeRequest: request.url, person: key, at: Date()))
                }
            case .failure(let failure):
                failed.append((reviewer.displayName, failure.reason))
            }
        }
        await channel.reply(ChaseCards.result(sent: sent, failed: failed), to: listCard, via: plan.bot,
                            outcome: "催审查发出 \(sent.count) 人，失败 \(failed.count) 人")
    }

    /// 「已看过」 on a reviewer card: that MR is left out of lists until it gets a new commit.
    private func markSeen(_ click: FeishuEvent.CardAction) -> Data? {
        guard let url = click.value["mr"], let head = click.value["head"], let user = click.value["user"],
              cards.contains(where: { $0.first == click.messageID && $0.last == user }) else {
            return FeishuAPI.cardAnswer(toast: "这张卡片过期了", kind: .info, card: nil)
        }
        var marks = seen
        marks[url, default: [:]][user] = head
        seen = marks
        log.info("audit: chase card marked seen by \(click.operatorID)")
        return FeishuAPI.cardAnswer(toast: "好的，这个 MR 有新提交之前不再提醒你", kind: .success, card: nil)
    }

    // MARK: Stored

    private var seen: [String: [String: String]] {
        get { defaults.dictionary(forKey: Key.seen) as? [String: [String: String]] ?? [:] }
        set { defaults.set(newValue, forKey: Key.seen) }
    }

    /// Marks of MRs no longer open are dropped.
    private func forgetSeen(except open: Set<String>) {
        let kept = seen.filter { open.contains($0.key) }
        if kept.count != seen.count { seen = kept }
    }

    private var cards: [[String]] {
        defaults.array(forKey: Key.cards) as? [[String]] ?? []
    }

    private func rememberCard(_ id: String, for username: String) {
        defaults.set(Array((cards + [[id, username]]).suffix(Self.cardMemory)), forKey: Key.cards)
    }
}
