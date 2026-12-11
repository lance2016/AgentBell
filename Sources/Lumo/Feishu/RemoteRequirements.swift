import AppKit
import BellCore
import BellSupport
import BellUI

/// Requirements asked for in Feishu. `提需求 …` is tidied into a draft and answered with a
/// card; the person who asked replies to it to confirm, cancel or add to it. Only that
/// person may; nothing reaches the requirement list as 待评估 until they confirm.
@MainActor
final class RemoteRequirements {
    private let channel: FeishuChannel
    private let store: RequirementStore
    /// The development task by id, for how far a requirement got.
    private let task: (UUID) -> DevTask?
    /// Tells the user a requirement came in.
    private let notify: (Requirement) -> Void
    private let log = AppLog("feishu")
    /// Requirements a supplement is being tidied for: one at a time each, so two quick
    /// replies never tidy the same old text and lose one another.
    private var busy: Set<UUID> = []
    /// Status changes waiting to be told, by requirement, with the status before the first
    /// of them: a slip corrected within the wait is never sent.
    private var pendingNews: [UUID: (from: Requirement.Status, wait: Task<Void, Never>)] = [:]
    /// How long a change waits before its reporter hears of it.
    static let newsDelay: Duration = .seconds(30)
    /// How often drafts left alone are looked at (see `DraftReminder`).
    private static let sweepInterval: TimeInterval = 30 * 60
    private var sweepTimer: Timer?
    private var sweeping = false

    init(channel: FeishuChannel, store: RequirementStore, task: @escaping (UUID) -> DevTask?,
         notify: @escaping (Requirement) -> Void) {
        self.channel = channel
        self.store = store
        self.task = task
        self.notify = notify
    }

    /// `我的需求`: the requirements this person asked for in Feishu.
    func list(for openID: String) -> FeishuCard {
        RequirementProgress.list(store.requirements.filter { $0.reporter?.feishuOpenID == openID }, tasks: task)
    }

    /// A status changed in the app. When it ends up somewhere worth telling, the person who
    /// asked for it hears in a direct chat, after a short wait.
    func statusChanged(from before: Requirement, to after: Requirement) {
        guard after.reporter?.feishuOpenID?.isEmpty == false else { return }
        let from = pendingNews[after.id]?.from ?? before.status
        pendingNews[after.id]?.wait.cancel()
        let wait = Task { [weak self] in
            try? await Task.sleep(for: Self.newsDelay)
            guard !Task.isCancelled else { return }
            await self?.tell(after.id, from: from)
        }
        pendingNews[after.id] = (from, wait)
    }

    private func tell(_ id: UUID, from: Requirement.Status) async {
        pendingNews[id] = nil
        guard let requirement = store.requirement(id), let openID = requirement.reporter?.feishuOpenID,
              RequirementProgress.isNews(from: from, to: requirement.status) else { return }
        let card = RequirementProgress.notice(requirement, tasks: requirement.taskIDs.compactMap(task))
        let sent = await channel.send(card, to: .person(openID), outcome: "需求 \(requirement.code) 的进展") != nil
        log.info("progress of \(requirement.code) (\(requirement.status.rawValue)) to \(openID): \(sent ? "sent" : "not sent")")
        guard sent else { return }
        store.update(id) { $0.noting("已私聊告诉提出人：\(requirement.status.title)", by: RequirementStore.bot) }
    }

    // MARK: Drafts left alone

    /// Looks at drafts now and then, when the Mac wakes and shortly after launch.
    func start() {
        sweepTimer = Timer.scheduledTimer(withTimeInterval: Self.sweepInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sweepSoon() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.sweepSoon() }
        }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            self?.sweepSoon()
        }
    }

    private func sweepSoon() {
        Task { await sweep() }
    }

    /// Withdraws drafts a week old and tells their reporters; sends the draft itself to
    /// reporters who left one for a day. A reminder that could not be sent is tried again
    /// next time; a withdrawal notice is not.
    func sweep(now: Date = Date()) async {
        guard !sweeping else { return }
        sweeping = true
        defer { sweeping = false }
        for requirement in store.withdrawExpiredDrafts(now: now) {
            guard let openID = requirement.reporter?.feishuOpenID, !openID.isEmpty else { continue }
            let sent = await channel.send(RequirementCards.expired(requirement), to: .person(openID),
                                          outcome: "\(requirement.code) 草稿已自动撤回") != nil
            log.info("expired draft \(requirement.code) told to \(openID): \(sent ? "sent" : "not sent")")
            if sent { store.update(requirement.id) { $0.noting("已私聊告诉提出人：草稿已自动撤回", by: RequirementStore.bot) } }
        }
        for requirement in DraftReminder.due(store.requirements, now: now) {
            guard let openID = requirement.reporter?.feishuOpenID,
                  channel.capabilities(of: openID).contains(.requirements) else { continue }
            guard let cardID = await channel.send(RequirementCards.reminder(requirement), to: .person(openID),
                                                  outcome: "提醒提交 \(requirement.code)") else { continue }
            log.info("reminded \(openID) of draft \(requirement.code)")
            store.update(requirement.id) { current in
                var next = current
                next.cardMessageIDs.append(cardID)
                next.remindedAt = now
                return next.noting("草稿一天没有提交，已私聊提醒提出人", by: RequirementStore.bot)
            }
        }
    }

    func isCard(_ messageID: String) -> Bool {
        store.requirement(card: messageID) != nil
    }

    /// `card` is the requirement card the message replies to, if any.
    func handle(_ message: RemoteMessage, text: String, card: String?) {
        Task {
            if let card {
                await reply(message, text: text, card: card)
            } else {
                await ask(message, text: text)
            }
        }
    }

    private func ask(_ message: RemoteMessage, text: String) async {
        guard !text.isEmpty else {
            await channel.reply(RequirementCards.missingText, to: message, outcome: "提需求没写内容")
            return
        }
        // Tidying takes the model a few seconds: say it was heard.
        let mark = await channel.markWorking(message.messageID, via: message.bot)
        let result = await RequirementTidier.tidy(text, many: false, chat: channel.chat)
        let filed = await file(result.drafts[0], from: message, original: text, failure: result.failure,
                               event: "在飞书里提出，机器人整理成草稿")
        await channel.settle(message.messageID, via: message.bot, mark: mark, ok: filed.sent)
    }

    /// A draft the small-talk model wrote down while chatting: stored and answered like one
    /// asked for with 提需求. After reading a document, that document is its source. Returns
    /// its code, for the model's memory of the chat.
    func written(_ draft: RequirementDraft, from message: RemoteMessage, document: FeishuDocument.Info?) async -> String {
        let event = document == nil ? "在飞书闲聊里提出，模型整理成草稿" : "在飞书闲聊里发来文档，模型读后整理成草稿"
        return await file(draft, from: message, original: message.text ?? "", failure: nil, event: event, document: document).code
    }

    /// Stores the draft and replies with its card under the message. `sent` is false when
    /// the card did not go out.
    private func file(_ draft: RequirementDraft, from message: RemoteMessage, original: String, failure: String?,
                      event: String, document: FeishuDocument.Info? = nil) async -> (code: String, sent: Bool) {
        let reporter = person(message.senderID)
        let source = if let document {
            Self.source(of: document, message: message, reporter: reporter)
        } else {
            await source(of: message, reporter: reporter)
        }
        let requirement = store.add(draft, status: .draft, reporter: reporter, source: source,
                                    original: original, actor: Self.actor(reporter),
                                    event: event + (failure.map { "（没能自动整理：\($0)）" } ?? ""))
        log.info("requirement draft \(requirement.code) from \(message.senderID)"
            + (failure.map { ", untidied: \($0)" } ?? ""))
        let sent = await send(RequirementCards.draft(requirement, failure: failure), about: requirement.id,
                              to: message, outcome: "已整理成草稿 \(requirement.code)")
        return (requirement.code, sent)
    }

    private func reply(_ message: RemoteMessage, text: String, card: String) async {
        guard let requirement = store.requirement(card: card) else {
            await channel.reply(RequirementCards.unknownCard, to: message, outcome: "需求已删除")
            return
        }
        // Submitted: more words are a supplement, from anyone who may ask for requirements.
        if requirement.status != .draft, case .supplement(let addition) = RequirementCards.intent(of: text) {
            // A picture, a sticker or a thank-you is not more of the requirement.
            guard !RequirementCards.isSmallTalk(addition) else { return }
            await supplement(requirement, with: addition, from: message)
            return
        }
        guard requirement.reporter?.feishuOpenID == message.senderID else {
            await channel.reply(RequirementCards.notReporter(requirement), to: message,
                                outcome: "不是 \(requirement.code) 的提出人")
            return
        }
        guard requirement.status == .draft else {
            await channel.reply(RequirementCards.closed(requirement), to: message,
                                outcome: "\(requirement.code) 已经处理过")
            return
        }
        let actor = Self.actor(requirement.reporter)
        switch RequirementCards.intent(of: text) {
        case .confirm:
            store.setStatus(.new, of: requirement.id, by: actor)
            log.info("requirement \(requirement.code) confirmed by \(message.senderID)")
            await send(RequirementCards.submitted(requirement), about: requirement.id, to: message,
                       outcome: "\(requirement.code) 已提交")
            if let submitted = store.requirement(requirement.id) { notify(submitted) }
        case .cancel:
            store.setStatus(.withdrawn, of: requirement.id, by: actor)
            await send(RequirementCards.withdrawn(requirement), about: requirement.id, to: message,
                       outcome: "\(requirement.code) 已取消")
        case .supplement(let addition):
            guard !busy.contains(requirement.id) else {
                await channel.reply(RequirementCards.busy(requirement), to: message,
                                    outcome: "\(requirement.code) 还在整理上一条补充")
                return
            }
            busy.insert(requirement.id)
            defer { busy.remove(requirement.id) }
            let mark = await channel.markWorking(message.messageID, via: message.bot)
            let current = RequirementDraft(title: requirement.title, body: requirement.body, priority: requirement.priority)
            let result = await RequirementTidier.supplement(current, with: addition, chat: channel.chat)
            let merged = result.drafts[0]
            // Confirmed, cancelled or deleted while the model worked: leave it as it is.
            guard let fresh = store.requirement(requirement.id), fresh.status == .draft else {
                await channel.settle(message.messageID, via: message.bot, mark: mark, ok: false)
                if let fresh = store.requirement(requirement.id) {
                    await channel.reply(RequirementCards.closed(fresh), to: message,
                                        outcome: "\(requirement.code) 已经处理过")
                }
                return
            }
            store.update(requirement.id) { stored in
                var next = stored
                next.title = merged.title
                next.body = merged.body
                next.priority = merged.priority ?? stored.priority
                next.needsTidying = stored.needsTidying || result.failure != nil
                return next.noting("补充：\(addition.prefix(200))", by: actor)
            }
            guard let updated = store.requirement(requirement.id) else { return }
            let sent = await send(RequirementCards.draft(updated, failure: result.failure), about: requirement.id,
                                  to: message, outcome: "\(requirement.code) 已补充")
            await channel.settle(message.messageID, via: message.bot, mark: mark, ok: sent)
        }
    }

    /// A reply to a submitted requirement's card, kept as a supplement of its own for the
    /// developer to merge or hand to the task. A reply to a supplement's card adds to the
    /// requirement that supplement is for.
    private func supplement(_ requirement: Requirement, with addition: String, from message: RemoteMessage) async {
        let parent: Requirement
        if let parentID = requirement.parentID {
            guard let found = store.requirement(parentID) else {
                await channel.reply(RequirementCards.unknownCard, to: message, outcome: "原需求已删除")
                return
            }
            parent = found
        } else {
            parent = requirement
        }
        guard [.new, .accepted].contains(parent.status) else {
            await channel.reply(RequirementCards.notSupplementable(parent), to: message, outcome: "\(parent.code) 不再处理")
            return
        }
        let reporter = person(message.senderID)
        let source = await source(of: message, reporter: reporter)
        let added = store.add(.untidied(addition), status: .new, parent: parent.id, reporter: reporter, source: source,
                              original: addition, actor: Self.actor(reporter), event: "在飞书里回复 \(parent.code) 的卡片补充")
        log.info("requirement supplement \(added.code) to \(parent.code) from \(message.senderID)")
        await send(RequirementCards.supplementAdded(added, to: parent), about: added.id, to: message,
                   outcome: "已记为 \(parent.code) 的补充 \(added.code)")
        notify(added)
    }

    /// Replies, and remembers the card so a reply to it finds the requirement again.
    /// False when it could not be sent.
    @discardableResult
    private func send(_ card: FeishuCard, about id: UUID, to message: RemoteMessage, outcome: String) async -> Bool {
        guard let cardID = await channel.reply(card, to: message, outcome: outcome) else { return false }
        store.update(id) { requirement in
            var next = requirement
            next.cardMessageIDs.append(cardID)
            return next
        }
        return true
    }

    // MARK: Forms

    /// A button on a requirement form. The answer goes back with the click, so nothing here
    /// waits on the network or the model: the fields are taken as written. Nil when the
    /// button is not a requirement form's.
    func handleCard(_ click: FeishuEvent.CardAction) -> Data? {
        guard let action = RequirementForm.Action(name: click.name) else { return nil }
        let who = click.operatorID
        guard channel.capabilities(of: who).contains(.requirements) else {
            log.info("audit: denied a requirement form to \(who)")
            return FeishuAPI.cardAnswer(toast: "你还没有「提需求」的权限", kind: .error, card: nil)
        }
        let draft = RequirementForm.draft(from: click.formValue)
        if action != .cancel, draft.title.isEmpty {
            return FeishuAPI.cardAnswer(toast: RequirementCards.missingTitle, kind: .warning, card: nil)
        }
        if action == .create { return create(draft, click) }
        guard let requirement = store.requirement(card: click.messageID) else {
            return FeishuAPI.cardAnswer(toast: "这条需求已经删掉了", kind: .warning, card: RequirementCards.unknownCard)
        }
        guard requirement.reporter?.feishuOpenID == who else {
            return FeishuAPI.cardAnswer(toast: RequirementCards.notReporter(requirement).title, kind: .warning, card: nil)
        }
        guard requirement.status == .draft else {
            return FeishuAPI.cardAnswer(toast: "已经处理过了", kind: .info, card: RequirementCards.closed(requirement))
        }
        // Submitting an older draft card would put back what the reporter has added since.
        if action != .cancel, !requirement.isNewestCard(click.messageID) {
            return FeishuAPI.cardAnswer(toast: "这是旧的草稿卡，请在最新的那张上提交", kind: .warning, card: nil)
        }
        let actor = Self.actor(requirement.reporter)
        log.info("audit: requirement form \(action) for \(requirement.code) from \(who)")
        if action == .cancel {
            store.setStatus(.withdrawn, of: requirement.id, by: actor)
            return FeishuAPI.cardAnswer(toast: "已取消", kind: .info, card: RequirementCards.withdrawn(requirement))
        }
        store.update(requirement.id) { stored in
            var next = stored
            next.title = draft.title
            next.body = draft.body
            next.priority = draft.priority ?? stored.priority
            if stored.kind != .supplement { next.kind = draft.kind ?? stored.kind }
            // The reporter wrote it as they want it.
            next.needsTidying = false
            return next == stored ? next : next.noting("在飞书卡片里改过", by: actor)
        }
        store.setStatus(.new, of: requirement.id, by: actor)
        guard let submitted = store.requirement(requirement.id) else { return nil }
        notify(submitted)
        return FeishuAPI.cardAnswer(toast: "已提交 \(submitted.code)", kind: .success, card: RequirementCards.submitted(submitted))
    }

    /// The blank form from the menu: a requirement straight to 待评估.
    private func create(_ draft: RequirementDraft, _ click: FeishuEvent.CardAction) -> Data {
        // A second click before the card changed: the first one made it.
        if let made = store.requirement(card: click.messageID) {
            return FeishuAPI.cardAnswer(toast: "已经提交过了", kind: .info, card: RequirementCards.submitted(made))
        }
        let reporter = person(click.operatorID)
        let actor = Self.actor(reporter)
        let place = channel.knownGroupName(click.chatID) ?? "飞书"
        let source = RequirementSource(kind: .feishuMessage, capturedAt: Date(), capturedBy: RequirementStore.bot,
                                       reporter: reporter, title: place,
                                       details: ["chatID": click.chatID, "messageID": click.messageID, "via": "form"])
        let requirement = store.add(draft, status: .new, reporter: reporter, source: source,
                                    original: RequirementForm.text(of: draft), actor: actor, event: "在飞书表单里提出")
        store.update(requirement.id) { stored in
            var next = stored
            next.cardMessageIDs.append(click.messageID)
            return next
        }
        log.info("audit: requirement \(requirement.code) created from a form by \(click.operatorID)")
        notify(requirement)
        return FeishuAPI.cardAnswer(toast: "已提交 \(requirement.code)", kind: .success, card: RequirementCards.submitted(requirement))
    }

    private func person(_ openID: String) -> RequirementPerson {
        RequirementPerson(name: channel.name(of: openID) ?? "", feishuOpenID: openID)
    }

    private func source(of message: RemoteMessage, reporter: RequirementPerson) async -> RequirementSource {
        let place = message.chatKind == .group ? await channel.groupName(message.chatID, via: message.bot) ?? "群聊" : "私聊"
        return RequirementSource(kind: .feishuMessage, capturedAt: Date(), capturedBy: RequirementStore.bot,
                                 reporter: reporter, title: place,
                                 details: ["chatID": message.chatID, "chatKind": message.chatKind.rawValue,
                                           "messageID": message.messageID,
                                           "sentAt": ISO8601DateFormatter().string(from: message.sentAt)])
    }

    /// A document read in a chat: where to open it again, and the revision that was read.
    private static func source(of document: FeishuDocument.Info, message: RemoteMessage,
                               reporter: RequirementPerson) -> RequirementSource {
        var details = ["documentID": document.id, "chatID": message.chatID, "messageID": message.messageID]
        if let revision = document.revision { details["revision"] = String(revision) }
        return RequirementSource(kind: .feishuDoc, capturedAt: Date(), capturedBy: RequirementStore.bot,
                                 reporter: reporter, title: document.title, link: document.url, details: details)
    }

    private static func actor(_ reporter: RequirementPerson?) -> String {
        reporter.flatMap { $0.name.isEmpty ? nil : $0.name } ?? "飞书用户"
    }
}
