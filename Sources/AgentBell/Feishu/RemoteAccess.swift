import BellCore
import Foundation
import Observation

/// Asking for access from Feishu. A stranger's 还没有开通 card has 申请开通; a click files a
/// request, which every admin gets as a card with a button per role, and which Settings lists
/// too. Whoever answers first decides; the applicant hears under the card they clicked.
@MainActor
@Observable
final class RemoteAccess {
    static let key = "feishu.accessRequests"
    /// Pending at once; past it new clicks are told to try later.
    static let limit = 20

    private(set) var pending: [AccessRequest] = RemoteAccess.load()

    @ObservationIgnored weak var channel: FeishuChannel?
    /// A new request came in: tells the user on this Mac.
    @ObservationIgnored var onRequest: ((AccessRequest) -> Void)?
    @ObservationIgnored private let log = AppLog("feishu")

    /// A button click on one of the bot's cards. The answer goes back in the acknowledgement,
    /// so this must not wait on the network; what needs it runs after. Nil for a button that
    /// is not about access.
    func handle(_ click: FeishuEvent.CardAction) -> Data? {
        guard let channel, let action = AccessAction.parse(click.value) else { return nil }
        switch action {
        case .apply:
            return apply(click, channel: channel)
        case .grant(let id, let role):
            return answer(click, request: id, role: role, channel: channel)
        case .deny(let id):
            return answer(click, request: id, role: nil, channel: channel)
        }
    }

    /// From Settings, or a card: removes the request, adds the person with the role's
    /// permissions, and tells them. `role` nil refuses.
    func decide(_ id: UUID, role: RemoteRole?, by admin: String) {
        guard let channel, let request = pending.first(where: { $0.id == id }) else { return }
        pending.removeAll { $0.id == id }
        save()
        if let role {
            let name = request.name.isEmpty ? channel.name(of: request.openID) ?? "" : request.name
            channel.allow(request.openID, name: name, capabilities: role.capabilities)
        }
        log.info("audit: access request of \(request.openID) \(role.map { "granted \($0.rawValue)" } ?? "refused") by \(admin)")
        Task {
            await channel.reply(role.map(AccessCards.granted) ?? AccessCards.refused, to: request.replyTo,
                                outcome: role == nil ? "申请开通被拒绝" : "已开通")
        }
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
        let request = AccessRequest(openID: who, name: channel.name(of: who) ?? "", replyTo: click.messageID)
        pending.append(request)
        save()
        log.info("audit: access request from \(who) in \(click.chatID)")
        Task { await announce(request, channel: channel) }
        return FeishuAPI.cardAnswer(toast: "已提交申请", kind: .success, card: AccessCards.applied)
    }

    private func answer(_ click: FeishuEvent.CardAction, request id: UUID, role: RemoteRole?, channel: FeishuChannel) -> Data {
        guard let admin = channel.people.first(where: { $0.id == click.operatorID && $0.isAdmin }) else {
            log.info("audit: denied an access decision to \(click.operatorID): not an admin")
            return FeishuAPI.cardAnswer(toast: "只有管理员能审批", kind: .error, card: nil)
        }
        guard let request = pending.first(where: { $0.id == id }) else {
            return FeishuAPI.cardAnswer(toast: "已经处理过了", kind: .info, card: AccessCards.alreadyDecided)
        }
        let name = admin.name.isEmpty ? "管理员" : admin.name
        decide(id, role: role, by: name)
        return FeishuAPI.cardAnswer(toast: role == nil ? "已拒绝" : "已开通", kind: .success,
                                    card: AccessCards.decided(request, role: role, by: name))
    }

    /// Looks up the name, then sends the approval card to every admin and tells this Mac.
    private func announce(_ request: AccessRequest, channel: FeishuChannel) async {
        var request = request
        if request.name.isEmpty {
            do {
                request.name = try await channel.lookUpName(request.openID)
            } catch {
                request.nameProblem = FeishuChannel.describe(error)
                log.warning("no name for \(request.openID): \(request.nameProblem ?? "")")
            }
            if let index = pending.firstIndex(where: { $0.id == request.id }) {
                pending[index].name = request.name
                pending[index].nameProblem = request.nameProblem
                save()
            }
        }
        onRequest?(request)
        let admins = channel.people.filter(\.isAdmin)
        if admins.isEmpty { log.info("no admin to send access request \(request.id) to: only Settings lists it") }
        for admin in admins {
            await channel.send(AccessCards.approval(request), to: .person(admin.id), outcome: "申请开通已发给管理员")
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(pending) { UserDefaults.standard.set(data, forKey: Self.key) }
    }

    private static func load() -> [AccessRequest] {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([AccessRequest].self, from: $0) } ?? []
    }
}
