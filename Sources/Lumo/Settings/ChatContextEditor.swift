import BellCore
import BellUI
import SwiftUI

/// Everything small talk puts in front of the model, as a list the way an admin console
/// shows it: one row per prompt or tool, with its first line and whether it was changed.
/// A row opens its own sheet, which saves on its own. Below them, how much each chat
/// remembers and what it remembers now. Only the time is added by code.
struct ChatContextEditor: View {
    let feishu: FeishuChannel

    @Environment(\.dismiss) private var dismiss
    @State private var editing: Item?
    @State private var showingMemory = false
    @State private var previewing = false

    private var chat: FeishuChat { feishu.chat }

    /// What a row opens.
    enum Item: Identifiable {
        case prompt(ChatPrompt)
        case tool(RemoteChatTool)

        var id: String {
            switch self {
            case .prompt(let prompt): "prompt-\(prompt.rawValue)"
            case .tool(let tool): "tool-\(tool.rawValue)"
            }
        }
    }

    var body: some View {
        SettingsSheet(title: "提示词和工具", scrolls: true) {
            Section {
                promptRow(.persona)
                promptRow(.rules)
                ListRow(title: "发给模型的完整内容", detail: "选一个人和聊天，看拼好的提示词和给他的工具",
                        changed: false) { previewing = true }
            } header: {
                Text("提示词")
            } footer: {
                SheetNote("每次请求依次发：人设、规则、提问人能用的工具说明、这个聊天最近几轮，然后是这条消息")
            }
            Section {
                ForEach(RemoteChatTool.allCases, id: \.self) { toolRow($0) }
            } header: {
                Text("工具")
            } footer: {
                SheetNote("模型只拿到提问人有权限的工具，自己决定要不要调用")
            }
            Section {
                promptRow(.projectAnalysis)
            } header: {
                Text("问项目")
            } footer: {
                SheetNote("Claude 在这台 Mac 上读代码回答前先看到这段，不经过闲聊模型")
            }
            Section {
                promptRow(.devBrief)
                promptRow(.devBriefMerge)
                promptRow(.devSession)
            } header: {
                Text("飞书里开发")
            } footer: {
                SheetNote("确认卡片上的说明由闲聊模型整理，不带人设和聊天记录；点「开始开发」后，Claude Code 第一轮先看到「给 Claude」")
            }
            Section {
                promptRow(.tidyMany)
                promptRow(.tidyOne)
                promptRow(.tidyMerge)
            } header: {
                Text("整理需求")
            } footer: {
                SheetNote("提需求和需求页整理文字时用，不带人设和聊天记录")
            }
            memorySection
        } buttons: {
            Spacer()
            Button("完成") { dismiss() }
                .keyboardShortcut(.defaultAction)
        }
        .frame(height: 620)
        .sheet(item: $editing) { item in
            switch item {
            case .prompt(let prompt): PromptSheet(chat: chat, prompt: prompt)
            case .tool(let tool): ToolSheet(chat: chat, tool: tool, status: status(of: tool))
            }
        }
        .sheet(isPresented: $showingMemory) { MemorySheet(chat: chat) }
        .sheet(isPresented: $previewing) { ChatPromptPreview(feishu: feishu) }
    }

    // MARK: Rows

    private func promptRow(_ prompt: ChatPrompt) -> some View {
        ListRow(title: prompt.title, detail: Self.firstLine(chat.prompts.text(prompt)),
                changed: !chat.prompts.isDefault(prompt)) { editing = .prompt(prompt) }
    }

    private func toolRow(_ tool: RemoteChatTool) -> some View {
        let parts = tool.prompts
        return ListRow(title: tool.title, code: tool.rawValue, detail: tool.audience,
                       changed: parts.contains { !chat.prompts.isDefault($0) }) { editing = .tool(tool) }
    }

    /// What keeps a tool from being offered right now, beyond the asker's permissions.
    private func status(of tool: RemoteChatTool) -> String? {
        let noProjects = feishu.questions.projects.isEmpty
        switch tool {
        case .startDevelopment:
            return !feishu.dev.isEnabled ? "现在没打开" : noProjects ? "还没添加项目" : "已打开"
        case .askProject:
            return noProjects ? "还没添加项目" : nil
        default:
            return nil
        }
    }

    private var memorySection: some View {
        Section("上下文") {
            Picker("记住最近", selection: Binding(get: { chat.rounds }, set: { chat.saveMemory(rounds: $0, idleMinutes: chat.idleMinutes) })) {
                ForEach(FeishuChat.roundChoices, id: \.self) { Text($0 == 0 ? "不记" : "\($0) 轮").tag($0) }
            }
            Picker("多久没说话就清空", selection: Binding(get: { chat.idleMinutes }, set: { chat.saveMemory(rounds: chat.rounds, idleMinutes: $0) })) {
                ForEach(FeishuChat.idleChoices, id: \.self) { Text(Self.minutes($0)).tag($0) }
            }
            let remembered = chat.memory.snapshot().count
            LabeledContent {
                Button("查看…") { showingMemory = true }
                    .disabled(remembered == 0)
            } label: {
                Text("现在记着的")
                Text(remembered == 0 ? "没有" : "\(remembered) 个聊天，只在内存里，重启就没了")
            }
        }
    }

    static func firstLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
    }

    static func minutes(_ value: Int) -> String {
        value < 60 ? "\(value) 分钟" : "\(value / 60) 小时"
    }
}

/// One row of the list: a title (and a function name for tools), one line of what is in
/// it, 已修改 when it differs from the default, and a chevron. The whole row opens it.
private struct ListRow: View {
    let title: String
    var code: String?
    let detail: String
    let changed: Bool
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(title)
                        if let code {
                            Text(code).font(.system(size: 11, design: .monospaced)).foregroundStyle(.tertiary)
                        }
                    }
                    Text(detail)
                        .font(.rowDetail)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 8)
                if changed {
                    Text("已修改").font(.rowDetail).foregroundStyle(.secondary)
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// One prompt in a large editor, with its default one click away.
private struct PromptSheet: View {
    let chat: FeishuChat
    let prompt: ChatPrompt

    @Environment(\.dismiss) private var dismiss
    @State private var text: String

    init(chat: FeishuChat, prompt: ChatPrompt) {
        self.chat = chat
        self.prompt = prompt
        _text = State(initialValue: chat.prompts.text(prompt))
    }

    var body: some View {
        let original = prompt.defaultText(name: chat.prompts.name)
        SettingsSheet(title: prompt.title) {
            Section {
                PromptTextEditor(text: $text, json: prompt.isJSON, height: 300)
            } footer: {
                SheetNote(prompt.note)
            }
        } buttons: {
            Button("恢复默认") { text = original }
                .disabled(text == original)
            Spacer()
            Button("取消", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button("保存") {
                chat.savePrompts([prompt: text])
                dismiss()
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
        }
    }
}

/// One tool: its parts one at a time behind a segmented control, the way a console shows
/// a function's settings. All parts are saved together.
private struct ToolSheet: View {
    let chat: FeishuChat
    let tool: RemoteChatTool
    /// Whether it is offered at all right now, when a setting decides that.
    let status: String?

    @Environment(\.dismiss) private var dismiss
    @State private var texts: [ChatPrompt: String]
    @State private var part: ChatPrompt

    init(chat: FeishuChat, tool: RemoteChatTool, status: String?) {
        self.chat = chat
        self.tool = tool
        self.status = status
        _texts = State(initialValue: Dictionary(uniqueKeysWithValues: tool.prompts.map { ($0, chat.prompts.text($0)) }))
        _part = State(initialValue: tool.rulePrompt)
    }

    private var broken: Bool {
        tool.prompts.contains { $0.isJSON && !ChatPrompt.isJSONObject(texts[$0] ?? "") }
    }

    var body: some View {
        let original = part.defaultText(name: chat.prompts.name)
        SettingsSheet(title: tool.title, code: tool.rawValue) {
            Section {
                LabeledContent {
                    if let status { Text(status).foregroundStyle(.secondary) }
                } label: {
                    Text("谁能用")
                    Text(tool.audience)
                }
            }
            Section {
                Picker("部分", selection: $part) {
                    ForEach(tool.prompts, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                PromptTextEditor(text: Binding(get: { texts[part] ?? "" }, set: { texts[part] = $0 }),
                                 json: part.isJSON, height: 220)
            } footer: {
                SheetNote(part.note + (texts[part] == original ? "" : " · 已修改"))
            }
        } buttons: {
            Button("恢复这一段默认") { texts[part] = original }
                .disabled(texts[part] == original)
            Spacer()
            Button("取消", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button("保存") {
                chat.savePrompts(texts)
                dismiss()
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(broken)
        }
    }
}

/// A prompt's text: monospaced for JSON, which has to stay a valid object.
private struct PromptTextEditor: View {
    @Binding var text: String
    let json: Bool
    let height: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            TextEditor(text: $text)
                .font(json ? .system(.callout, design: .monospaced) : .body)
                .scrollContentBackground(.hidden)
                .frame(height: height)
            if json && !ChatPrompt.isJSONObject(text) {
                Text("不是有效的 JSON 对象，改好才能保存").font(.caption).foregroundStyle(Color.bellRed)
            }
        }
    }
}

/// The chats with context right now: where, how many rounds, and the turns themselves.
private struct MemorySheet: View {
    let chat: FeishuChat

    @Environment(\.dismiss) private var dismiss
    @State private var opened: Set<String> = []

    var body: some View {
        let remembered = chat.memory.snapshot()
        SettingsSheet(title: "现在记着的聊天", scrolls: true) {
            Section {
                if remembered.isEmpty {
                    Text("现在没有记着的聊天").foregroundStyle(.secondary)
                }
                ForEach(remembered) { entry in
                    DisclosureGroup(isExpanded: Binding(get: { opened.contains(entry.id) }, set: { open in
                        if open { opened.insert(entry.id) } else { opened.remove(entry.id) }
                    })) {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(entry.turns.indices, id: \.self) { index in
                                let turn = entry.turns[index]
                                Text("\(turn.role == .user ? "对方" : "机器人")：\(turn.text)")
                                    .foregroundStyle(turn.role == .user ? .primary : .secondary)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.label.isEmpty ? "…\(entry.id.suffix(6))" : entry.label)
                                Text("\(entry.turns.count / 2) 轮 · \(entry.at.formatted(date: .omitted, time: .shortened)) 最后一次")
                                    .font(.rowDetail)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("清空") { chat.forget(entry.id) }
                        }
                    }
                }
            } footer: {
                SheetNote("每个私聊、每个群各记各的，只存在内存里，重启就没了")
            }
        } buttons: {
            Button("全部清空", role: .destructive) { chat.forgetAll() }
                .disabled(remembered.isEmpty)
            Spacer()
            Button("完成") { dismiss() }
                .keyboardShortcut(.defaultAction)
        }
        .frame(height: 480)
    }
}

private extension RemoteChatTool {
    /// The parts a tool's sheet edits, in the order they are sent.
    var prompts: [ChatPrompt] {
        [rulePrompt] + [fallbackPrompt].compactMap { $0 } + hintPrompts + [descriptionPrompt, parametersPrompt]
    }
}

private extension ChatPrompt {
    /// As a row or a segment names it.
    var title: String {
        switch self {
        case .persona: "人设"
        case .rules: "规则"
        case .requirementHint: "没权限时"
        case .startDevelopmentInGroup: "群聊里"
        case .startDevelopmentOff: "没打开时"
        case .readMessagesRule, .readDocumentRule, .readCalendarRule, .createRequirementRule, .askProjectRule, .startDevelopmentRule: "使用说明"
        case .readMessagesDescription, .readDocumentDescription, .readCalendarDescription, .createRequirementDescription, .askProjectDescription,
             .startDevelopmentDescription: "工具描述"
        case .readMessagesParameters, .readDocumentParameters, .readCalendarParameters, .createRequirementParameters, .askProjectParameters,
             .startDevelopmentParameters: "参数"
        case .projectAnalysis, .devSession: "给 Claude"
        case .devBrief: "整理说明"
        case .devBriefMerge: "合并补充"
        case .tidyMany: "拆成多条"
        case .tidyOne: "整理成一条"
        case .tidyMerge: "合并补充"
        }
    }

    /// One sentence under the editor: where the text goes.
    var note: String {
        switch self {
        case .persona: "机器人是谁、怎么说话，放在 system 消息最前面"
        case .rules: "接在人设后面，说明能做什么、不能做什么，免得模型答应做不到的事"
        case .requirementHint: "提问人没有「提需求」权限时，改发这句"
        case .startDevelopmentInGroup: "管理员在群里问时，代替使用说明接在规则后面"
        case .startDevelopmentOff: "「飞书里开发」没打开或没有项目时，管理员问就代替使用说明接在规则后面"
        case .readMessagesRule, .readDocumentRule, .readCalendarRule, .createRequirementRule, .askProjectRule, .startDevelopmentRule:
            "接在规则后面，告诉模型什么时候用这个工具"
        case .readMessagesDescription, .readDocumentDescription, .readCalendarDescription, .createRequirementDescription, .askProjectDescription,
             .startDevelopmentDescription:
            "随请求的 tools 发给模型" + ([.askProjectDescription, .startDevelopmentDescription].contains(self) ? "；代码在后面接上配置的项目" : "")
        case .readMessagesParameters, .readDocumentParameters, .readCalendarParameters, .createRequirementParameters, .askProjectParameters,
             .startDevelopmentParameters:
            "JSON Schema。代码按属性名读，只改说明文字"
        case .devBrief:
            "发「开发 …」时，把原话整理成确认卡片上的说明，不带人设和聊天记录。代码按 JSON 读回答，保留输出格式，后面接上配置的项目"
        case .devBriefMerge: "回复确认卡片补充时，接在已有说明和补充内容后面"
        case .devSession: "飞书里发起的开发，Claude Code 第一轮先看到这段，后面由代码接上标题和要做的事"
        case .projectAnalysis:
            "\(ProjectQuestion.modelTitle) 读代码前先看到这段，后面由代码接上项目、提交、提问人的话和引用的消息"
        case .tidyMany: "一段文字里可能有多条需求时用。代码按 JSON 读回答，保留输出格式，否则原文原样存进去"
        case .tidyOne: "只整理成一条需求时用。保留输出格式"
        case .tidyMerge: "合并补充时，接在已有需求和补充内容后面"
        }
    }
}
