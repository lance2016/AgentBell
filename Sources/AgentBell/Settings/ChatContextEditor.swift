import BellCore
import SwiftUI

/// Everything small talk puts in front of the model, in the order it is sent: the persona
/// (editable), the fixed rules, the tools the asker may use, the chat's recent turns and
/// the message.
/// Also how much each chat remembers, what it remembers now, and the prompt used for
/// tidying requirements, which is shown but not edited: its answer has to stay JSON.
struct ChatContextEditor: View {
    let chat: FeishuChat

    @Environment(\.dismiss) private var dismiss
    @State private var persona: String
    @State private var rounds: Int
    @State private var idleMinutes: Int
    @State private var opened: Set<String> = []

    init(chat: FeishuChat) {
        self.chat = chat
        _persona = State(initialValue: chat.persona.isEmpty ? Self.defaultPersona : chat.persona)
        _rounds = State(initialValue: chat.rounds)
        _idleMinutes = State(initialValue: chat.idleMinutes)
    }

    private static var defaultPersona: String { RemoteChat.defaultPersona(name: AppBrand.displayName) }

    var body: some View {
        VStack(spacing: 0) {
            Text("闲聊的人设和上下文").font(.headline).padding(.top, 16)
            Form {
                Section {
                    TextEditor(text: $persona)
                        .font(.body)
                        .frame(minHeight: 72)
                        .scrollContentBackground(.hidden)
                } header: {
                    HStack {
                        Text("人设")
                        Spacer()
                        Button("恢复默认") { persona = Self.defaultPersona }
                            .disabled(persona == Self.defaultPersona)
                    }
                } footer: {
                    note("机器人是谁、怎么说话。每次请求都放在最前面，作为 system 消息的开头")
                }
                Section {
                    Text(RemoteChat.rules(tools: RemoteChatTool.allCases))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                } header: {
                    Text("固定说明")
                } footer: {
                    note("接在人设后面，不能改：它说明机器人能做什么、不能做什么，免得模型答应做不到的事。这里是工具全开时的样子，没有某个工具的人收不到对应那一句；有工具时还会附上当前时间")
                }
                Section {
                    ForEach(RemoteChatTool.allCases, id: \.self) { tool in
                        LabeledContent(tool.title) { Text("需要「\(tool.capability.title)」权限").foregroundStyle(.secondary) }
                    }
                } header: {
                    Text("工具")
                } footer: {
                    note("模型只拿到提问人有权限的工具，自己决定要不要调用：读聊天记录只能读提问所在的这个群或私聊，时间范围由模型按问题定，一次最多 \(ChatHistory.maxLimit) 条；记需求草稿和发「提需求」一样，要提出人确认。看不到这台 Mac 上的会话、代码和文件")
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
                    note("每次请求依次发送：人设和固定说明，这个聊天最近几轮问答，然后是这条消息。每个私聊、每个群各记各的，只存在内存里，重启就没了")
                }
                rememberedSection
                Section {
                    DisclosureGroup("整理需求时的提示词") {
                        Text(RequirementDraft.systemPrompt(many: true))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } footer: {
                    note("飞书里提需求、需求页粘贴文字时用。不带人设和聊天记录，要求模型只回 JSON，所以不能改")
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Spacer()
                Button("取消", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("保存") {
                    chat.saveContext(persona: persona, rounds: rounds, idleMinutes: idleMinutes)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(width: SettingsWindowController.minContentWidth, height: 620)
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
