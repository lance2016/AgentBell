import BellCore
import Foundation

/// Requirements asked for in Feishu. `提需求 …` is tidied into a draft and answered with a
/// card; the person who asked replies to it to confirm, cancel or add to it. Only that
/// person may; nothing reaches the requirement list as 待评估 until they confirm.
@MainActor
final class RemoteRequirements {
    private let channel: FeishuChannel
    private let store: RequirementStore
    /// Tells the user a requirement came in.
    private let notify: (Requirement) -> Void
    private let log = AppLog("feishu")
    /// Requirements a supplement is being tidied for: one at a time each, so two quick
    /// replies never tidy the same old text and lose one another.
    private var busy: Set<UUID> = []

    init(channel: FeishuChannel, store: RequirementStore, notify: @escaping (Requirement) -> Void) {
        self.channel = channel
        self.store = store
        self.notify = notify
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
            await channel.reply(RequirementCards.missingText, to: message.messageID, outcome: "提需求没写内容")
            return
        }
        let result = await RequirementTidier.tidy(text, many: false, chat: channel.chat)
        let reporter = person(message.senderID)
        let draft = result.drafts[0]
        let requirement = store.add(draft, status: .draft, reporter: reporter, source: await source(of: message, reporter: reporter),
                                    original: text, actor: Self.actor(reporter),
                                    event: "在飞书里提出，机器人整理成草稿" + (result.failure.map { "（没能自动整理：\($0)）" } ?? ""))
        log.info("requirement draft \(requirement.code) from \(message.senderID)"
            + (result.failure.map { ", untidied: \($0)" } ?? ""))
        await send(RequirementCards.draft(requirement, failure: result.failure), about: requirement.id,
                   to: message.messageID, outcome: "已整理成草稿 \(requirement.code)")
    }

    private func reply(_ message: RemoteMessage, text: String, card: String) async {
        guard let requirement = store.requirement(card: card) else {
            await channel.reply(RequirementCards.unknownCard, to: message.messageID, outcome: "需求已删除")
            return
        }
        guard requirement.reporter?.feishuOpenID == message.senderID else {
            await channel.reply(RequirementCards.notReporter(requirement), to: message.messageID,
                                outcome: "不是 \(requirement.code) 的提出人")
            return
        }
        guard requirement.status == .draft else {
            await channel.reply(RequirementCards.closed(requirement), to: message.messageID,
                                outcome: "\(requirement.code) 已经处理过")
            return
        }
        let actor = Self.actor(requirement.reporter)
        switch RequirementCards.intent(of: text) {
        case .confirm:
            store.setStatus(.new, of: requirement.id, by: actor)
            log.info("requirement \(requirement.code) confirmed by \(message.senderID)")
            await send(RequirementCards.submitted(requirement), about: requirement.id, to: message.messageID,
                       outcome: "\(requirement.code) 已提交")
            if let submitted = store.requirement(requirement.id) { notify(submitted) }
        case .cancel:
            store.setStatus(.withdrawn, of: requirement.id, by: actor)
            await send(RequirementCards.withdrawn(requirement), about: requirement.id, to: message.messageID,
                       outcome: "\(requirement.code) 已取消")
        case .supplement(let addition):
            guard !busy.contains(requirement.id) else {
                await channel.reply(RequirementCards.busy(requirement), to: message.messageID,
                                    outcome: "\(requirement.code) 还在整理上一条补充")
                return
            }
            busy.insert(requirement.id)
            defer { busy.remove(requirement.id) }
            let current = RequirementDraft(title: requirement.title, body: requirement.body, priority: requirement.priority)
            let result = await RequirementTidier.supplement(current, with: addition, chat: channel.chat)
            let merged = result.drafts[0]
            // Confirmed, cancelled or deleted while the model worked: leave it as it is.
            guard let fresh = store.requirement(requirement.id), fresh.status == .draft else {
                if let fresh = store.requirement(requirement.id) {
                    await channel.reply(RequirementCards.closed(fresh), to: message.messageID,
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
            await send(RequirementCards.draft(updated, failure: result.failure), about: requirement.id,
                       to: message.messageID, outcome: "\(requirement.code) 已补充")
        }
    }

    /// Replies, and remembers the card so a reply to it finds the requirement again.
    private func send(_ card: FeishuCard, about id: UUID, to messageID: String, outcome: String) async {
        guard let cardID = await channel.reply(card, to: messageID, outcome: outcome) else { return }
        store.update(id) { requirement in
            var next = requirement
            next.cardMessageIDs.append(cardID)
            return next
        }
    }

    private func person(_ openID: String) -> RequirementPerson {
        RequirementPerson(name: channel.name(of: openID) ?? "", feishuOpenID: openID)
    }

    private func source(of message: RemoteMessage, reporter: RequirementPerson) async -> RequirementSource {
        let place = message.chatKind == .group ? await channel.groupName(message.chatID) ?? "群聊" : "私聊"
        return RequirementSource(kind: .feishuMessage, capturedAt: Date(), capturedBy: RequirementStore.bot,
                                 reporter: reporter, title: place,
                                 details: ["chatID": message.chatID, "chatKind": message.chatKind.rawValue,
                                           "messageID": message.messageID,
                                           "sentAt": ISO8601DateFormatter().string(from: message.sentAt)])
    }

    private static func actor(_ reporter: RequirementPerson?) -> String {
        reporter.flatMap { $0.name.isEmpty ? nil : $0.name } ?? "飞书用户"
    }
}
