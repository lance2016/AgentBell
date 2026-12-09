import Foundation

/// The fields of a requirement form, and its buttons, by name.
public enum RequirementForm {
    public static let submit = "req_submit"
    public static let cancel = "req_cancel"
    /// The blank form's 提交: a new requirement.
    public static let create = "req_create"
    static let title = "title"
    static let priority = "priority"

    public enum Action: Equatable, Sendable {
        case submit, cancel, create

        public init?(name: String) {
            switch name {
            case RequirementForm.submit: self = .submit
            case RequirementForm.cancel: self = .cancel
            case RequirementForm.create: self = .create
            default: return nil
            }
        }
    }

    static func key(_ field: RequirementBody.Field) -> String {
        switch field {
        case .background: "background"
        case .expectation: "expectation"
        case .acceptance: "acceptance"
        case .notes: "notes"
        }
    }

    static func placeholder(_ field: RequirementBody.Field) -> String {
        switch field {
        case .background: "现在是什么情况，为什么要做"
        case .expectation: "希望变成什么样"
        case .acceptance: "怎样算做完"
        case .notes: "截图说明、相关链接、其他"
        }
    }

    static func fields(title: String, body: RequirementBody, priority: DevTask.Priority?) -> [FeishuCard.Form.Field] {
        [.text(name: Self.title, label: "标题", value: title, placeholder: "一句话说清要什么", required: true)]
            + RequirementBody.Field.allCases.map { field in
                .text(name: key(field), label: field.rawValue, value: body[field], placeholder: placeholder(field), multiline: true)
            }
            + [.choice(name: Self.priority, label: "优先级",
                       options: DevTask.Priority.allCases.map { .init(value: $0.rawValue, title: $0.title) },
                       selected: (priority ?? .p2).rawValue)]
    }

    /// A submitted form as text, kept as the requirement's original.
    public static func text(of draft: RequirementDraft) -> String {
        ([draft.title] + RequirementBody.Field.allCases.compactMap { field in
            draft.body[field].isEmpty ? nil : "\(field.rawValue)：\(draft.body[field])"
        }).joined(separator: "\n")
    }

    /// What was submitted, trimmed. Not tidied: the reporter wrote it as they want it.
    public static func draft(from value: [String: String]) -> RequirementDraft {
        let read = { (key: String) in (value[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        var body = RequirementBody()
        for field in RequirementBody.Field.allCases { body[field] = read(key(field)) }
        return RequirementDraft(title: read(title), body: body, priority: DevTask.Priority(rawValue: read(priority)))
    }
}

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

    /// The draft as a form filled with what the model made of it: the reporter corrects it
    /// in place and submits, or cancels. Replying to the card still adds to it.
    public static func draft(_ requirement: Requirement, failure: String?) -> FeishuCard {
        var lines: [String] = []
        let missing = requirement.body.missing
        if !missing.isEmpty {
            lines.append("还缺：\(missing.map(\.rawValue).joined(separator: "、"))。直接在下面补上，或者回复这张卡片说给机器人整理。")
        }
        if let failure {
            lines.append("没能自动整理（\(escape(failure))），先按原话填好了，改完再提交。")
        }
        if lines.isEmpty { lines.append("看看下面整理得对不对，改完点「提交」。") }
        return FeishuCard(title: "需求草稿 \(requirement.code)", tone: .blue, blocks: [lines.joined(separator: "\n")],
                          note: "只有提出人能提交或取消。回复这张卡片发「确认」「取消」也行",
                          form: FeishuCard.Form(
                              fields: RequirementForm.fields(title: requirement.title, body: requirement.body,
                                                             priority: requirement.priority),
                              buttons: [.init(name: RequirementForm.submit, text: "提交", style: .primary),
                                        .init(name: RequirementForm.cancel, text: "取消")]))
    }

    /// An empty form from the menu's 提需求: whoever submits it is the reporter.
    public static let blankForm = FeishuCard(
        title: "提需求", tone: .blue, blocks: ["写清楚现在是什么情况、想要什么、怎样算做完。标题必填，其余能填多少填多少。"],
        note: "提交后进麦麦的需求页，开发会在那里评估",
        form: FeishuCard.Form(fields: RequirementForm.fields(title: "", body: RequirementBody(), priority: nil),
                              buttons: [.init(name: RequirementForm.create, text: "提交", style: .primary)]))

    /// A submitted form that left the title empty.
    public static let missingTitle = "标题不能为空"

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
