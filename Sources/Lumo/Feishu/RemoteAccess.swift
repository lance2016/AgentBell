import BellCore
import BellSupport
import Foundation
import Observation

/// Asking for access from Feishu. A stranger's 还没有开通 card is a form: their name, what
/// they want to use, and why. Someone already on the list who is refused a feature gets a
/// 没有权限 card whose button asks for just that one. Either files a request, which every
/// admin gets as a card with 同意 and 拒绝, and which Settings lists too. Whoever answers
/// first decides; the applicant hears under the card they clicked, and the answer goes
/// into 申请记录. Agreeing adds to what a member had, it never takes anything away.
@MainActor
@Observable
final class RemoteAccess {
    static let key = "feishu.accessRequests"
    static let historyKey = "feishu.accessHistory"
    /// Pending at once; past it new forms are told to try later.
    static let limit = 20
    /// Answered requests kept for 申请记录.
    static let historyLimit = 50

    private(set) var pending: [AccessRequest] = RemoteAccess.load(key)
    /// Newest first.
    private(set) var history: [AccessRecord] = RemoteAccess.load(historyKey)

    @ObservationIgnored weak var channel: FeishuChannel?
    /// A new request came in: tells the user on this Mac.
    @ObservationIgnored var onRequest: ((AccessRequest) -> Void)?
    @ObservationIgnored private let log = AppLog("feishu")

    /// A form or button on one of the bot's cards. The answer goes back in the
    /// acknowledgement, so this must not wait on the network; what needs it runs after.
    /// Nil for a click that is not about access.
    func handle(_ click: FeishuEvent.CardAction) -> Data? {
        guard let channel else { return nil }
        if click.name == AccessForm.submit { return apply(click, channel: channel) }
        switch AccessAction.parse(click.value) {
        case .grant(let id): return answer(click, request: id, grant: true, channel: channel)
        case .deny(let id): return answer(click, request: id, grant: false, channel: channel)
        case .want(let capability): return want(capability, click, channel: channel)
        case nil: return nil
        }
    }

    /// From Settings or a card: removes the request, adds the person with `granted`, and
    /// tells them. `granted` nil refuses. `name` and `isAdmin` are what Settings set; nil
    /// keeps the typed name and whatever admin mark they had.
    /// False when the request is gone, answered meanwhile by an admin in Feishu.
    @discardableResult
    func decide(_ id: UUID, granted: Set<RemoteCapability>?, name: String? = nil, isAdmin: Bool? = nil,
                tools: Set<String>? = nil, by admin: String) -> Bool {
        guard let channel, let request = pending.first(where: { $0.id == id }) else { return false }
        pending.removeAll { $0.id == id }
        history = Array(([AccessRecord(request: request, granted: granted, decidedBy: admin)] + history).prefix(Self.historyLimit))
        save()
        if let granted {
            channel.allow(request.openID, bot: request.bot, name: name ?? request.name, capabilities: granted, isAdmin: isAdmin,
                          tools: tools)
        }
        // What they can do now, sessions included for an admin, is what their card lists.
        let usable = granted.map { _ in channel.capabilities(of: request.openID) }
        log.info("audit: access request of \(request.openID) "
            + (granted.map { "granted \($0.sorted().map(\.rawValue).joined(separator: ","))" } ?? "refused") + " by \(admin)")
        Task {
            await channel.reply(usable.map(AccessCards.granted) ?? AccessCards.refused, to: request.replyTo, via: request.bot,
                                outcome: granted == nil ? "申请开通被拒绝" : "已开通")
        }
        return true
    }

    /// Clears 申请记录, of one bot or of all.
    func clearHistory(bot: String? = nil) {
        history.removeAll { bot == nil || $0.request.bot == bot }
        save()
    }

    /// A bot was removed: its requests go too, nobody is left to answer them through.
    func forget(bot: String) {
        pending.removeAll { $0.bot == bot }
        clearHistory(bot: bot)
    }

    private func apply(_ click: FeishuEvent.CardAction, channel: FeishuChannel) -> Data {
        let who = click.operatorID
        if !channel.capabilities(of: who).isEmpty {
            return FeishuAPI.cardAnswer(toast: "你已经开通了，直接发消息就行", kind: .info, card: nil)
        }
        if pending.contains(where: { $0.openID == who }) {
            return FeishuAPI.cardAnswer(toast: "已经申请过了，等管理员处理", kind: .info, card: AccessCards.applied)
        }
        guard pending.count < Self.limit else {
            log.warning("access request from \(who) turned away: \(Self.limit) already pending")
            return FeishuAPI.cardAnswer(toast: "申请的人太多，稍后再试", kind: .warning, card: nil)
        }
        let form: (name: String, capabilities: Set<RemoteCapability>, reason: String)
        switch AccessForm.read(click.formValue) {
        case .success(let read): form = read
        case .failure(let problem): return FeishuAPI.cardAnswer(toast: problem.toast, kind: .warning, card: nil)
        }
        let request = AccessRequest(openID: who, name: form.name, capabilities: form.capabilities, reason: form.reason,
                                    replyTo: click.messageID, bot: click.bot)
        return file(request, in: click.chatID, channel: channel)
    }

    /// The button on a 没有权限 card. Whoever clicks asks for themselves, which in a group
    /// need not be the person the card answered.
    private func want(_ capability: RemoteCapability, _ click: FeishuEvent.CardAction, channel: FeishuChannel) -> Data {
        let who = click.operatorID
        guard let member = channel.people.first(where: { $0.id == who && $0.bot == click.bot }) else {
            return FeishuAPI.cardAnswer(toast: "你还不在名单里，私聊机器人发条消息就能申请", kind: .info, card: nil)
        }
        if channel.capabilities(of: who).contains(capability) {
            return FeishuAPI.cardAnswer(toast: "你已经有「\(capability.title)」了，再发一次就行", kind: .info, card: nil)
        }
        if pending.contains(where: { $0.openID == who }) {
            return FeishuAPI.cardAnswer(toast: "你已经有一个申请在等管理员处理", kind: .info, card: nil)
        }
        guard pending.count < Self.limit else {
            log.warning("access request from \(who) turned away: \(Self.limit) already pending")
            return FeishuAPI.cardAnswer(toast: "申请的人太多，稍后再试", kind: .warning, card: nil)
        }
        let request = AccessRequest(openID: who, name: member.name, capabilities: [capability],
                                    replyTo: click.messageID, bot: click.bot)
        return file(request, in: click.chatID, channel: channel)
    }

    private func file(_ request: AccessRequest, in chatID: String, channel: FeishuChannel) -> Data {
        pending.append(request)
        save()
        log.info("audit: access request from \(request.openID) in \(chatID) for "
            + request.capabilities.sorted().map(\.rawValue).joined(separator: ","))
        Task { await announce(request, channel: channel) }
        return FeishuAPI.cardAnswer(toast: "已提交申请", kind: .success, card: AccessCards.applied)
    }

    private func answer(_ click: FeishuEvent.CardAction, request id: UUID, grant: Bool, channel: FeishuChannel) -> Data {
        guard let admin = channel.people.first(where: { $0.id == click.operatorID && $0.isAdmin && $0.bot == click.bot }) else {
            log.info("audit: denied an access decision to \(click.operatorID): not an admin")
            return FeishuAPI.cardAnswer(toast: "只有管理员能审批", kind: .error, card: nil)
        }
        guard let request = pending.first(where: { $0.id == id && $0.bot == click.bot }) else {
            return FeishuAPI.cardAnswer(toast: "已经处理过了", kind: .info, card: AccessCards.alreadyDecided)
        }
        let name = admin.name.isEmpty ? "管理员" : admin.name
        // A member keeps what they had; the card names only what this request added.
        let had = channel.people.first { $0.id == request.openID && $0.bot == request.bot }?.capabilities ?? []
        decide(id, granted: grant ? had.union(request.capabilities) : nil, by: name)
        return FeishuAPI.cardAnswer(toast: grant ? "已开通" : "已拒绝", kind: .success,
                                    card: AccessCards.decided(request, granted: grant ? request.capabilities : nil, by: name))
    }

    /// Sends the approval card to every admin of the same bot, the only ones whose Feishu
    /// can show the applicant, and tells this Mac.
    private func announce(_ request: AccessRequest, channel: FeishuChannel) async {
        onRequest?(request)
        let admins = channel.people.filter { $0.isAdmin && $0.bot == request.bot }
        if admins.isEmpty { log.info("no admin to send access request \(request.id) to: only Settings lists it") }
        let member = channel.people.first { $0.id == request.openID && $0.bot == request.bot }
        for admin in admins {
            await channel.send(AccessCards.approval(request, current: member?.capabilities), to: .person(admin.id),
                               outcome: "申请开通已发给管理员")
        }
    }

    private func save() {
        let defaults = UserDefaults.standard
        if let data = try? JSONEncoder().encode(pending) { defaults.set(data, forKey: Self.key) }
        if let data = try? JSONEncoder().encode(history) { defaults.set(data, forKey: Self.historyKey) }
    }

    /// What was saved; requests from before the form, which had no wishes, are dropped.
    private static func load<Item: Decodable>(_ key: String) -> [Item] {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([Item].self, from: $0) } ?? []
    }
}
