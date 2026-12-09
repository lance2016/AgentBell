import Foundation

/// The cards the Feishu bot sends about requirements. A draft's text is the asking
/// person's own words, sent back into the chat they came from.
public enum RequirementCards {
    /// The words a reply to a draft can start with to submit or drop it.
    static let confirmWords = ["确认", "确认提交", "提交", "确定", "ok", "好", "好的", "可以", "没问题", "行"]
    static let cancelWords = ["取消", "放弃", "撤回", "不要了"]

    public enum ReplyIntent: Equatable, Sendable {
        case confirm
        case cancel
        /// Anything else: more about the requirement.
        case supplement(String)
    }

    public static func intent(of reply: String) -> ReplyIntent {
        let trimmed = reply.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "。.!！~"))
        let lowered = trimmed.lowercased()
        if confirmWords.contains(lowered) { return .confirm }
        // 确认，谢谢 and the like: a short reply that starts by confirming.
        if lowered.count <= 8, ["确认", "确定", "提交"].contains(where: lowered.hasPrefix) { return .confirm }
        if cancelWords.contains(lowered) { return .cancel }
        return .supplement(trimmed)
    }

    public static func draft(_ requirement: Requirement, failure: String?) -> FeishuCard {
        var blocks = ["**\(escape(requirement.title))**"]
        for field in RequirementBody.Field.allCases {
            let text = requirement.body[field].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            blocks.append("**\(field.rawValue)**\n\(escape(String(text.prefix(800))))")
        }
        let missing = requirement.body.missing
        if !missing.isEmpty {
            blocks.append("还缺：\(missing.map(\.rawValue).joined(separator: "、"))。回复这张卡片补上会更清楚，也可以直接确认")
        }
        if let failure {
            blocks.append("没能自动整理（\(escape(failure))），先按原话记下，确认后由开发整理")
        }
        return FeishuCard(title: "需求草稿 \(requirement.code)", tone: .blue, blocks: blocks,
                          note: "提出人回复这张卡片：发「确认」提交，发「取消」放弃，发别的话补充内容")
    }

    public static func submitted(_ requirement: Requirement) -> FeishuCard {
        FeishuCard(title: "已提交 \(requirement.code)", tone: .green,
                   blocks: ["**\(escape(requirement.title))**", "开发会在麦麦里评估，状态有变化时不会另行通知。"])
    }

    public static func withdrawn(_ requirement: Requirement) -> FeishuCard {
        FeishuCard(title: "已取消 \(requirement.code)", tone: .grey, blocks: ["**\(escape(requirement.title))** 不会提交。"])
    }

    public static func notReporter(_ requirement: Requirement) -> FeishuCard {
        let who = requirement.reporter?.name.isEmpty == false ? requirement.reporter!.name : "提出人"
        return FeishuCard(title: "只有\(escape(who))能改这条需求", tone: .grey,
                          blocks: ["\(requirement.code) 由\(escape(who))提出。你有别的需求，发「提需求 内容」另提一条。"])
    }

    public static func closed(_ requirement: Requirement) -> FeishuCard {
        FeishuCard(title: "\(requirement.code) 已经是「\(requirement.status.title)」", tone: .grey,
                   blocks: ["这张草稿已经处理过了。有新的想法，发「提需求 内容」另提一条。"])
    }

    public static func busy(_ requirement: Requirement) -> FeishuCard {
        FeishuCard(title: "\(requirement.code) 还在整理", tone: .grey,
                   blocks: ["上一条补充还没整理完，等新的草稿卡片出来再回复它。"])
    }

    public static let missingText = FeishuCard(title: "要提什么需求", tone: .grey, blocks: [
        "在「提需求」后面写上内容，比如：`提需求 登录页勾了记住密码，重启后还要重新输`",
    ])

    public static let unknownCard = FeishuCard(title: "找不到这条需求", tone: .grey, blocks: [
        "这张卡片对应的需求已经删掉了。发「提需求 内容」重新提一条。",
    ])

    /// lark_md treats these as markup.
    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }
}
