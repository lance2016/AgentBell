import BellCore
import SwiftUI

/// Everything small talk puts in front of the model, in the order it is sent, all of it
/// editable: the persona, the rules, each tool's rule, description and parameters, then
/// the chat's recent turns and the message. Only the time is added by code.
/// Also how much each chat remembers, what it remembers now, and the prompts used for
/// tidying requirements.
struct ChatContextEditor: View {
    let chat: FeishuChat

    @Environment(\.dismiss) private var dismiss
    @State private var texts: [ChatPrompt: String]
    @State private var rounds: Int
    @State private var idleMinutes: Int
    @State private var opened: Set<String> = []

    init(chat: FeishuChat) {
        self.chat = chat
        _texts = State(initialValue: Dictionary(uniqueKeysWithValues: ChatPrompt.allCases.map { ($0, chat.prompts.text($0)) }))
        _rounds = State(initialValue: chat.rounds)
        _idleMinutes = State(initialValue: chat.idleMinutes)
    }

    /// Parameters that no longer parse: saving waits until they do.
    private var brokenJSON: Bool {
        ChatPrompt.allCases.contains { $0.isJSON && !ChatPrompt.isJSONObject(texts[$0] ?? "") }
    }

    var body: some View {
        VStack(spacing: 0) {
            Text("闲聊的提示词和上下文").font(.headline).padding(.top, 16)
            Form {
                promptSection("人设", .persona,
                              footer: "机器人是谁、怎么说话。每次请求都放在最前面，作为 system 消息的开头")
                promptSection("规则", .rules,
                              footer: "接在人设后面，说明机器人能做什么、不能做什么，免得模型答应做不到的事。下面各工具的使用说明接在它后面；有工具时最后还会附上当前时间")
                ForEach(RemoteChatTool.allCases, id: \.self) { tool in
                    toolSection(tool)
                }
                Section {
                    Picker("记住最近", selection: $rounds) {
                        ForEach(FeishuChat.roundChoices, id: \.self) { Text($0 == 0 ? "不记" : "\($0) 轮").tag($0) }
                    }
                    Picker("多久没说话就清空", selection: $idleMinutes) {
                        ForEach(FeishuChat.idleChoices, id: \.self) { Text(Self.minutes($0)).tag($0) }
                    }
                } header: {
                    Text("上下文")
                } footer: {
                    note("每次请求依次发送：人设、规则和工具说明，这个聊天最近几轮问答，然后是这条消息。每个私聊、每个群各记各的，只存在内存里，重启就没了")
                }
                rememberedSection
                Section {
                    labeledEditor("一段文字可能有多条需求时", .tidyMany)
                    labeledEditor("只整理成一条时", .tidyOne)
                    labeledEditor("合并补充时，接在已有需求和补充内容后面", .tidyMerge)
                } header: {
                    Text("整理需求")
                } footer: {
                    note("飞书里提需求、需求页粘贴文字和用模型整理时用，不带人设和聊天记录。代码按 JSON 读模型的回答，改的时候保留输出格式，否则整理失败，原文会原样存进去")
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Spacer()
                Button("取消", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("保存") {
                    chat.saveContext(prompts: texts, rounds: rounds, idleMinutes: idleMinutes)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(brokenJSON)
                .keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(width: SettingsWindowController.minContentWidth, height: 620)
    }

    // MARK: Prompts

    private func promptSection(_ title: String, _ prompt: ChatPrompt, footer: String) -> some View {
        Section {
            editor(prompt)
        } header: {
            HStack {
                Text(title)
                Spacer()
                resetButton(prompt)
            }
        } footer: {
            note(footer)
        }
    }

    /// One tool: the sentence it adds to the system message, and the description and
    /// parameters sent in the request's tools.
    private func toolSection(_ tool: RemoteChatTool) -> some View {
        Section {
            labeledEditor("使用说明，接在规则后面", tool.rulePrompt)
            if let fallback = tool.fallbackPrompt {
                labeledEditor("没有这个工具时，改发这句", fallback)
            }
            labeledEditor("工具描述", tool.descriptionPrompt)
            labeledEditor("参数（JSON Schema）", tool.parametersPrompt)
        } header: {
            HStack {
                Text("工具 · \(tool.title)")
                Spacer()
                Text("需要「\(tool.capability.title)」权限").foregroundStyle(.secondary)
            }
        } footer: {
            note(toolNote(tool))
        }
    }

    private func toolNote(_ tool: RemoteChatTool) -> String {
        let common = "模型只拿到提问人有权限的工具，自己决定要不要调用。参数里的属性名代码要按名字读，只改说明文字"
        switch tool {
        case .readMessages:
            return common + "。只能读提问所在的这个群或私聊，一次最多 \(ChatHistory.maxLimit) 条"
        case .readDocument:
            return common + "。先以机器人应用的身份读，没权限时用提问人自己的授权读，没授权就私聊发授权链接；只读新版文档，一次最多 \(FeishuDocument.textLimit) 字"
        case .createRequirement:
            return common + "。记需求草稿和发「提需求」一样，要提出人确认"
        }
    }

    private func labeledEditor(_ title: String, _ prompt: ChatPrompt) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).foregroundStyle(.secondary)
                Spacer()
                resetButton(prompt)
            }
            editor(prompt)
        }
    }

    private func editor(_ prompt: ChatPrompt) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            TextEditor(text: Binding(get: { texts[prompt] ?? "" }, set: { texts[prompt] = $0 }))
                .font(prompt.isJSON ? .system(.callout, design: .monospaced) : .body)
                .frame(minHeight: 72)
                .scrollContentBackground(.hidden)
            if prompt.isJSON && !ChatPrompt.isJSONObject(texts[prompt] ?? "") {
                Text("不是有效的 JSON 对象，改好才能保存").font(.caption).foregroundStyle(.red)
            }
        }
    }

    private func resetButton(_ prompt: ChatPrompt) -> some View {
        let original = prompt.defaultText(name: chat.prompts.name)
        return Button("恢复默认") { texts[prompt] = original }
            .disabled(texts[prompt] == original)
    }

    /// The chats with context right now: where, how many rounds, and the turns themselves.
    private var rememberedSection: some View {
        let remembered = chat.memory.snapshot()
        return Section {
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
        } header: {
            HStack {
                Text("现在记着的")
                Spacer()
                if !remembered.isEmpty {
                    Button("全部清空") { chat.forgetAll() }
                }
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private static func minutes(_ value: Int) -> String {
        value < 60 ? "\(value) 分钟" : "\(value / 60) 小时"
    }
}
