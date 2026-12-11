import Foundation

/// The cards of 催审查: the list an admin checks before anything goes out, the card each
/// reviewer gets, and what came of sending.
public enum ChaseCards {
    /// Names of the list card's form and buttons, and of the reviewer card's button.
    public enum Name {
        public static let people = "chase_people"
        public static let send = "chase_send"
        public static let cancel = "chase_cancel"
        public static let seen = "chase_seen"
    }

    /// MRs a reviewer card lists before saying how many more there are.
    static let cardLimit = 10

    /// The admin's list: who still owes a review of which MR. Those reminded too recently
    /// are shown but cannot be picked.
    public static func list(_ groups: [ReviewChase.Group], now: Date = Date(), calendar: Calendar = .current) -> FeishuCard {
        guard !groups.isEmpty else {
            return FeishuCard(title: "没有要催的", tone: .green,
                              blocks: ["你提的 MR 里，审查人都批准了、发回了报告或点过「已看过」，或者还没指定审查人。草稿 MR 不算。"])
        }
        let blocks = groups.map { group -> String in
            var lines = ["**\(RemoteReport.escape(group.reviewer.displayName))** · \(group.requests.count) 个"]
            lines += group.requests.map(link)
            if let next = group.nextAllowed {
                lines.append("<font color='grey'>刚催过，\(NudgePolicy.waitText(until: next, now: now, calendar: calendar)) 后可以再催</font>")
            }
            return lines.joined(separator: "\n")
        }
        let ready = groups.filter(\.canSend)
        let total = Set(groups.flatMap { $0.requests.map(\.url) }).count
        var card = FeishuCard(title: "\(groups.count) 人还没审你的 \(total) 个 MR", tone: .orange, blocks: blocks,
                              note: "每人私聊一张卡片，列出他要审的 MR。同一个 MR 对同一个人半小时只催一次，一天最多 3 次")
        if !ready.isEmpty {
            card.form = .init(fields: [
                .choices(name: Name.people, label: "发给谁",
                         options: ready.map { .init(value: $0.reviewer.username, title: $0.reviewer.displayName) },
                         selected: ready.map(\.reviewer.username)),
            ], buttons: [.init(name: Name.send, text: "发送", style: .primary), .init(name: Name.cancel, text: "取消")])
        }
        return card
    }

    /// What a reviewer gets: the MRs they owe, each with 「已看过」.
    public static func reminder(for reviewer: ReviewChase.Reviewer, requests: [ReviewChase.Request], from asker: String) -> FeishuCard {
        let shown = requests.prefix(cardLimit)
        var blocks = ["\(RemoteReport.escape(asker)) 在等你审查这些 MR：\n" + shown.map(link).joined(separator: "\n")]
        if requests.count > cardLimit { blocks.append("还有 \(requests.count - cardLimit) 个没列出，到 GitLab 上看指派给你审查的 MR。") }
        return FeishuCard(title: "请你审查 \(requests.count) 个 MR", tone: .orange, blocks: blocks,
                          note: "审完在 GitLab 上点批准，或者点「已看过」：这个 MR 有新提交之前不会再提醒你",
                          buttons: shown.map { request in
                              .init("已看过 !\(request.iid)", value: [
                                  "action": Name.seen, "mr": request.url, "head": request.head, "user": reviewer.username,
                              ])
                          })
    }

    /// GitLab could not be read.
    public static func failed(_ reason: String) -> FeishuCard {
        FeishuCard(title: "查不到你的 MR", tone: .red, blocks: [RemoteReport.escape(reason)])
    }

    /// The list once sent or cancelled: buttons gone, so it cannot go twice.
    public static func closed(_ text: String) -> FeishuCard {
        FeishuCard(title: "催审查", tone: .grey, blocks: [text])
    }

    /// What came of sending, under the list card.
    public static func result(sent: [String], failed: [(name: String, reason: String)]) -> FeishuCard {
        var blocks: [String] = []
        if !sent.isEmpty { blocks.append("已私聊：" + sent.map(RemoteReport.escape).joined(separator: "、")) }
        if !failed.isEmpty {
            blocks.append("没发出去：\n" + failed.map { "· \(RemoteReport.escape($0.name))：\(RemoteReport.escape($0.reason))" }
                .joined(separator: "\n"))
        }
        let tone: FeishuCard.Tone = failed.isEmpty ? .green : sent.isEmpty ? .red : .orange
        let note = failed.isEmpty ? nil : "对方要在飞书应用的可用范围内；按邮箱找不到人时，在 LUMO 设置 › 飞书机器人 › 催审查里单独填他的邮箱"
        return FeishuCard(title: failed.isEmpty ? "催审查已发出" : "催审查有人没发出去", tone: tone, blocks: blocks, note: note)
    }

    private static func link(_ request: ReviewChase.Request) -> String {
        "· [!\(request.iid) \(RemoteReport.escape(RemoteReport.clip(request.title, 60)))](\(request.url))"
    }
}
