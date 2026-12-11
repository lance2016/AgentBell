import BellCore
import BellSupport
import Foundation

/// 今天的会, its help card button and the small-talk calendar tool: each person's own
/// meetings, read with their own grant. A calendar is personal, so it only ever shows in
/// that person's direct chat.
@MainActor
final class RemoteCalendar {
    enum Outcome {
        case ready([FeishuCalendar.Meeting])
        /// They have not agreed yet; says what happened about it.
        case needsGrant(String)
        case failed(String)
    }

    weak var channel: FeishuChannel?
    private let log = AppLog("feishu")

    /// The person's meetings in `range`, through the bot with this App ID. Without a grant,
    /// a link to agree goes to their direct chat when `ask`.
    func meetings(of openID: String, via botID: String, in range: FeishuCalendar.Range, ask: Bool = true) async -> Outcome {
        guard let channel, let client = channel.bot(botID)?.client else { return .failed("机器人没有连接") }
        let needed = FeishuUserAuth.calendarScopes
        guard let token = await channel.userGrants.token(for: openID, needing: needed, client: client) else {
            guard ask else { return .needsGrant("还没授权看日历") }
            do {
                let sent = try await channel.userGrants.ask(openID, purpose: .calendar, needing: needed, client: client) { [weak channel] card in
                    await channel?.send(card, to: .person(openID), outcome: "日程授权")
                }
                return .needsGrant((sent ? "已经私聊发你授权链接" : "之前已经私聊发过授权链接") + "，授权后再问一次就行")
            } catch {
                log.error("asking \(openID) for a calendar grant failed: \(FeishuChannel.describe(error))")
                return .failed("没能发出授权链接（\(FeishuChannel.describe(error))）")
            }
        }
        do {
            let list = try await client.meetings(in: range, userToken: token)
            log.info("read \(list.count) meetings of \(openID)")
            return .ready(list)
        } catch let failure as FeishuAPI.Failure where [99_991_668, 99_991_677].contains(failure.code) {
            channel.userGrants.remove(openID)
            return .failed("你的授权失效了，再问一次会重新私聊发授权链接")
        } catch let failure as FeishuAPI.Failure where [99_991_672, 99_991_679].contains(failure.code) {
            return .failed("机器人应用缺少用户身份的日历权限（calendar:calendar:readonly），请管理员在飞书开放平台开通后发布新版本")
        } catch {
            let reason = FeishuChannel.describe(error)
            log.error("reading the calendar of \(openID) failed: \(reason)")
            return .failed(reason)
        }
    }

    /// 「今天的会」「明天的会」. Asked in a group, the card goes to the asker's direct chat
    /// and the group is told where it went.
    func answer(_ message: RemoteMessage, day offset: Int) async {
        guard let channel else { return }
        let card = await dayCard(for: message.senderID, via: message.bot, offset: offset)
        guard message.chatKind == .group else {
            await channel.reply(card, to: message, outcome: "已回复日程")
            return
        }
        let sent = await channel.send(card, to: .person(message.senderID), outcome: "日程已私聊发出") != nil
        let note = sent ? "日程只在私聊里看，已经私聊发给你了。" : "日程只在私聊里看。私聊没发出去，直接私聊机器人发「今天的会」。"
        await channel.reply(FeishuCard(title: "", tone: .grey, blocks: [note]), to: message,
                            outcome: sent ? "日程改为私聊发送" : "日程没能私聊发出")
    }

    /// The help card's 今天的会: always to the clicker's direct chat.
    func sendToday(to openID: String, via botID: String) async {
        let card = await dayCard(for: openID, via: botID, offset: 0)
        await channel?.send(card, to: .person(openID), outcome: "已私聊回复菜单 meetings")
    }

    private func dayCard(for openID: String, via botID: String, offset: Int) async -> FeishuCard {
        let day = Calendar.current.date(byAdding: .day, value: offset, to: Date()) ?? Date()
        switch await meetings(of: openID, via: botID, in: .day(of: day)) {
        case .ready(let list): return FeishuCalendar.dayCard(list, day: day)
        case .needsGrant(let text): return FeishuCard(title: "", tone: .grey, blocks: ["查日程要先授权：\(text)。"])
        case .failed(let reason): return FeishuCalendar.failedCard(reason)
        }
    }

    /// The model's `read_my_calendar`: the asker's meetings as text, or why there are none.
    func tool(_ arguments: String, for message: RemoteMessage, card: AnswerCard) async -> String {
        guard message.chatKind == .direct else {
            return "没有查：日程是个人信息，只在私聊里查。请提问人私聊机器人再问"
        }
        let range: FeishuCalendar.Range
        do {
            range = try FeishuCalendar.range(arguments: arguments)
        } catch {
            return "参数不对：\(FeishuChat.describe(error))"
        }
        card.show("正在看你的日程…")
        log.info("audit: \(message.senderID) had the model read their calendar from \(Int(range.start.timeIntervalSince1970)) "
            + "to \(Int(range.end.timeIntervalSince1970))")
        switch await meetings(of: message.senderID, via: message.bot, in: range) {
        case .ready(let list): return FeishuCalendar.text(list, range: range)
        case .needsGrant(let text): return "读取失败：提问人还没授权看他的日历，\(text)"
        case .failed(let reason): return "读取失败：\(reason)"
        }
    }
}
