import Foundation

/// The cards of a dev session started from Feishu. Unlike session notices they carry
/// Claude's words, cut short: without them nobody could answer it from a phone.
public enum DevCards {
    static let replyLimit = 2500
    static let detailLimit = 1200
    static let planLimit = 4000

    // MARK: Confirmation

    public struct Choices: Equatable, Sendable {
        public let projects: [String]
        public let project: String?
        public let model: String
        public let mode: DevStartMode

        public init(projects: [String], project: String?, model: String, mode: DevStartMode) {
            self.projects = projects
            self.project = project
            self.model = model
            self.mode = mode
        }
    }

    /// The brief as a form to correct, with what to start it with. `failure` says why the
    /// model did not tidy it, when it did not.
    public static func confirm(_ brief: DevBrief, choices: Choices, failure: String? = nil) -> FeishuCard {
        var blocks = ["我理解你要做的是下面这件事。改好、选好再点「开始开发」；也可以直接回复这张卡片补充，我重新整理一张。"]
        if let failure { blocks.append("<font color='orange'>没能自动整理（\(RemoteReport.escape(failure))），下面是原话。</font>") }
        let form = FeishuCard.Form(fields: [
            .text(name: "title", label: "标题", value: brief.title, required: true),
            .text(name: "task", label: "要做的事", value: brief.task, multiline: true, required: true),
            .choice(name: "project", label: "项目", options: choices.projects.map { .init(value: $0, title: $0) },
                    selected: choices.project ?? choices.projects.first),
            .text(name: "branch", label: "新分支", value: brief.branch, required: true),
            .choice(name: "model", label: "模型", options: DevModel.options.map { .init(value: $0.value.isEmpty ? "default" : $0.value, title: $0.title) },
                    selected: choices.model.isEmpty ? "default" : choices.model),
            .choice(name: "mode", label: "开始方式", options: DevStartMode.allCases.map { .init(value: $0.rawValue, title: $0.title) },
                    selected: choices.mode.rawValue),
        ], buttons: [
            .init(name: DevAction.startName, text: "开始开发", style: .primary),
            .init(name: DevAction.cancelName, text: "取消"),
        ])
        return FeishuCard(title: "确认开发 · \(brief.title)", tone: .blue, blocks: blocks,
                          note: "从 origin 上项目的分支新建 worktree，在这台 Mac 上跑 Claude Code。权限和你在终端里一样，要确认的会发卡片给你",
                          form: form)
    }

    /// What the form sent back: the brief as corrected and what to start it with.
    public static func confirmed(_ values: [String: String]) -> (brief: DevBrief, project: String, model: String, mode: DevStartMode) {
        let value = { (key: String) in (values[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        let model = value("model") == "default" ? "" : value("model")
        return (DevBrief(title: value("title"), task: value("task"), branch: value("branch")),
                value("project"), model, DevStartMode(rawValue: value("mode")) ?? .direct)
    }

    public static func preparing(_ title: String, project: String, branch: String) -> FeishuCard {
        FeishuCard(title: "准备开发 · \(title)", tone: .grey,
                   blocks: ["正在新建 worktree（\(project) · `\(branch)`），好了就开始。"])
    }

    public static let cancelled = FeishuCard(title: "已取消", tone: .grey, blocks: ["这次不开发了。"])
    public static let outdated = FeishuCard(title: "这张卡片已经过期", tone: .grey,
                                            blocks: ["回复后有了新的确认卡片，或者 LUMO 重启过。请在最新那张上操作，或者重新发「开发 …」。"])

    public static func refused(_ reason: String) -> FeishuCard {
        FeishuCard(title: "没能开始开发", tone: .red, blocks: [RemoteReport.escape(reason)])
    }

    // MARK: While it runs

    public static func started(_ record: DevSessionRecord, mode: DevStartMode) -> FeishuCard {
        FeishuCard(title: "开始开发 · \(record.title)", tone: .blue, blocks: [
            "**项目**　\(RemoteReport.escape(record.project))　**分支**　`\(record.branch)`\n**模型**　\(DevModel.title(record.model))"
                + "　**方式**　\(mode.title)",
            "要你确认、有问题、出了方案或做完一轮，都会发卡片给你。",
        ], note: footer(record), buttons: [FeishuCard.Button("停下这一轮", style: .danger, value: DevAction.stop(session: record.id).value)])
    }

    /// Claude waits for a yes. `decided` is what the user chose, once they have.
    public static func permission(_ request: HostedClaude.Request, token: String, record: DevSessionRecord,
                                  decided: String? = nil) -> FeishuCard {
        var blocks: [String] = []
        if let description = request.description { blocks.append(RemoteReport.escape(clip(description, 300))) }
        blocks.append("**\(RemoteReport.escape(request.tool))**\n" + code(request.detail, limit: detailLimit))
        var buttons: [FeishuCard.Button] = []
        if decided == nil {
            buttons.append(.init("允许", style: .primary, value: DevAction.allow(token).value))
            if request.suggestions != nil { buttons.append(.init("允许，以后不再问", value: DevAction.always(token).value)) }
            buttons.append(.init("拒绝", style: .danger, value: DevAction.deny(token).value))
        }
        return FeishuCard(title: "要你确认 · \(record.title)", tone: decided == nil ? .orange : .grey, blocks: blocks,
                          note: decided ?? "回复这张卡片写上原因，就是拒绝并把原因告诉它", buttons: buttons)
    }

    /// `AskUserQuestion`: one question with buttons, several as a form.
    public static func questions(_ questions: [HostedClaude.Question], token: String, record: DevSessionRecord,
                                 decided: String? = nil) -> FeishuCard {
        let title = "有问题问你 · \(record.title)"
        let tone: FeishuCard.Tone = decided == nil ? .orange : .grey
        if let decided {
            return FeishuCard(title: title, tone: tone, blocks: questions.map { "**\(RemoteReport.escape($0.text))**" }, note: decided)
        }
        if questions.count == 1, let question = questions.first, !question.multiSelect {
            let buttons = question.options.enumerated().map { index, option in
                FeishuCard.Button(option, style: index == 0 ? .primary : .default, value: DevAction.pick(token, option: index).value)
            }
            return FeishuCard(title: title, tone: tone, blocks: ["**\(RemoteReport.escape(question.text))**"],
                              note: "都不合适就回复这张卡片，直接写你的回答", buttons: buttons)
        }
        // Options go by number: Feishu joins several with commas, and a label may hold one.
        let fields: [FeishuCard.Form.Field] = questions.enumerated().map { index, question in
            let options = question.options.enumerated().map { FeishuCard.Form.Option(value: String($0.offset), title: $0.element) }
            let label = "**\(RemoteReport.escape(question.text))**"
            return question.multiSelect
                ? .choices(name: "q\(index)", label: label, options: options, selected: [])
                : .choice(name: "q\(index)", label: label, options: options, selected: question.options.isEmpty ? nil : "0")
        }
        return FeishuCard(title: title, tone: tone, blocks: ["Claude 有几个问题要你选。"],
                          note: "也可以回复这张卡片，用文字回答",
                          form: .init(fields: fields, buttons: [.init(name: DevAction.answerName, text: "提交回答", style: .primary)]))
    }

    /// The answers a questions form sent back, by question text; multiple choices joined
    /// with 、. A single choice left alone is its first option; several left alone, none.
    public static func answers(_ values: [String: String], to questions: [HostedClaude.Question]) -> [String: String] {
        var answers: [String: String] = [:]
        for (index, question) in questions.enumerated() {
            let picked = (values["q\(index)"] ?? "").split(separator: ",")
                .compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
                .filter(question.options.indices.contains)
                .map { question.options[$0] }
            let fallback = question.multiSelect ? "" : question.options.first ?? ""
            answers[question.text] = picked.isEmpty ? fallback : picked.joined(separator: "、")
        }
        return answers
    }

    public static func plan(_ plan: String, token: String, record: DevSessionRecord, decided: String? = nil) -> FeishuCard {
        let buttons: [FeishuCard.Button] = decided == nil ? [
            .init("按方案开始", style: .primary, value: DevAction.allow(token).value),
            .init("先别做", value: DevAction.deny(token).value),
        ] : []
        return FeishuCard(title: "方案 · \(record.title)", tone: decided == nil ? .blue : .grey,
                          blocks: [RemoteChat.cardText(plan, limit: planLimit)],
                          note: decided ?? "回复这张卡片写修改意见，它会改了方案再给你", buttons: buttons)
    }

    // MARK: Rounds

    public static func roundDone(_ result: HostedClaude.Result, record: DevSessionRecord) -> FeishuCard {
        let text = result.text.isEmpty ? "（这一轮没有写总结）" : RemoteChat.cardText(result.text, limit: replyLimit)
        return FeishuCard(title: "做完一轮 · \(record.title)", tone: .green, blocks: [text],
                          note: stats(result) + "\n回复这张卡片接着说", buttons: roundButtons(record))
    }

    public static func failed(_ reason: String, record: DevSessionRecord) -> FeishuCard {
        FeishuCard(title: "出错了 · \(record.title)", tone: .red, blocks: [RemoteReport.escape(clip(reason, detailLimit))],
                   note: "回复这张卡片就是让它接着试", buttons: roundButtons(record))
    }

    public static func stopped(_ record: DevSessionRecord) -> FeishuCard {
        FeishuCard(title: "已停下 · \(record.title)", tone: .grey, blocks: ["这一轮停下了，改动都还在。"],
                   note: "回复这张卡片接着说", buttons: roundButtons(record))
    }

    public static func ended(_ record: DevSessionRecord, atDesk: Bool = false) -> FeishuCard {
        let lead = atDesk ? "已在电脑上打开终端接着做，飞书里不再接这个会话。" : "飞书里不再接这个会话，改动都在 worktree 里。"
        return FeishuCard(title: "已结束 · \(record.title)", tone: .grey, blocks: [
            lead,
            "**目录**　`\(record.directory)`\n**分支**　`\(record.branch)`",
            "在终端里接着做：\n" + code(record.resumeCommand, limit: 400),
        ], note: "推送和提 MR 请回 LUMO 的开发任务里做")
    }

    public static func busy(_ record: DevSessionRecord) -> FeishuCard {
        FeishuCard(title: "", tone: .grey, blocks: ["「\(RemoteReport.escape(record.title))」还在做这一轮，做完会发卡片，到时候再回复。"])
    }

    public static func endedAlready(_ record: DevSessionRecord) -> FeishuCard {
        FeishuCard(title: "", tone: .grey, blocks: ["「\(RemoteReport.escape(record.title))」已经结束了。要接着做，在电脑上打开终端：\n"
            + code(record.resumeCommand, limit: 400)])
    }

    private static func roundButtons(_ record: DevSessionRecord) -> [FeishuCard.Button] {
        [.init("结束", value: DevAction.end(session: record.id).value),
         .init("回电脑接着做", value: DevAction.desk(session: record.id).value)]
    }

    static func stats(_ result: HostedClaude.Result) -> String {
        var parts = ["用时 " + duration(result.duration)]
        if let cost = result.cost { parts.append(String(format: "花费 $%.2f", cost)) }
        return parts.joined(separator: " · ")
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        return total < 60 ? "\(total) 秒" : "\(total / 60) 分 \(total % 60) 秒"
    }

    private static func footer(_ record: DevSessionRecord) -> String {
        "会话 \(record.id.prefix(8)) · \(record.directory)"
    }

    static func clip(_ text: String, _ limit: Int) -> String {
        text.count > limit ? String(text.prefix(limit)) + "…" : text
    }

    /// A code block that cannot be closed early by what it holds.
    static func code(_ text: String, limit: Int) -> String {
        "```\n" + clip(text, limit).replacingOccurrences(of: "```", with: "'''") + "\n```"
    }
}
