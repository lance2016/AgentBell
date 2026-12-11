import BellCore
import BellUI
import SwiftUI

/// Everything the bot can do, in one list: the built-in features and the owner's own
/// tools, each with who may use it. A built-in row shows how it is asked for and the
/// cards it answers with; a custom tool opens its editor.
struct AbilitiesSection: View {
    let feishu: FeishuChannel

    @State private var showing: RemoteCapability?
    @State private var editing: CustomToolEditor.Mode?
    @State private var pickingSkill = false

    var body: some View {
        Section {
            ForEach(RemoteCapability.allCases, id: \.self) { capability in
                AbilityRow(title: capability.title, detail: AbilityHolders.summary(of: capability, in: feishu), state: nil) {
                    showing = capability
                }
            }
            ForEach(feishu.tools.tools) { tool in
                AbilityRow(title: tool.title, detail: Self.detail(of: tool, in: feishu), state: tool.isEnabled ? "自定义" : "已关闭") {
                    editing = .edit(tool)
                }
            }
            HStack {
                Spacer()
                Button("从本机 skill 添加…") { pickingSkill = true }
                Button("添加自定义工具…") { editing = .add(CustomTool()) }
            }
            .disabled(feishu.tools.tools.count >= CustomTool.limit)
        } header: {
            Text("能力和权限")
        } footer: {
            Text("自定义工具只存在这台 Mac 上，用你自己的 Claude Code 和 skill；最多 \(CustomTool.limit) 个。谁能用在每个成员的编辑页里勾选")
        }
        .sheet(item: $showing) { AbilitySheet(feishu: feishu, capability: $0) }
        .sheet(item: $editing) { CustomToolEditor(feishu: feishu, mode: $0) }
        .sheet(isPresented: $pickingSkill) {
            SkillPicker { skill in editing = .add(skill.tool) }
        }
    }

    static func detail(of tool: CustomTool, in feishu: FeishuChannel) -> String {
        let trigger = tool.keyword.isEmpty ? "闲聊时说" : "「\(tool.keyword)」或闲聊时说"
        return "\(trigger) · \(tool.access.title) · \(AbilityHolders.summary(of: tool, in: feishu))"
    }
}

extension RemoteCapability: Identifiable {
    public var id: String { rawValue }
}

/// Who may use an ability, as one short line and as names.
@MainActor
enum AbilityHolders {
    static func names(of capability: RemoteCapability, in feishu: FeishuChannel) -> [String] {
        guard RemoteCapability.grantable.contains(capability) else { return [] }
        return feishu.people.filter { !$0.isAdmin && $0.capabilities.contains(capability) }.map(name)
    }

    static func names(of tool: CustomTool, in feishu: FeishuChannel) -> [String] {
        guard tool.effectiveAudience == .members else { return [] }
        return feishu.members(ticked: tool.id).map(name)
    }

    static func summary(of capability: RemoteCapability, in feishu: FeishuChannel) -> String {
        guard RemoteCapability.grantable.contains(capability) else { return "仅管理员" }
        return summary(names(of: capability, in: feishu).count)
    }

    static func summary(of tool: CustomTool, in feishu: FeishuChannel) -> String {
        guard tool.effectiveAudience == .members else { return "仅管理员" }
        return summary(names(of: tool, in: feishu).count)
    }

    private static func summary(_ members: Int) -> String {
        members == 0 ? "管理员" : "管理员和 \(members) 位成员"
    }

    /// The first few names, then how many more.
    static func list(_ names: [String], limit: Int = 8) -> String {
        guard !names.isEmpty else { return "还没有给成员开" }
        let shown = names.prefix(limit).joined(separator: "、")
        return names.count > limit ? "\(shown) 等 \(names.count) 人" : shown
    }

    private static func name(_ person: FeishuChannel.Person) -> String {
        person.name.isEmpty ? "…\(person.id.suffix(6))" : person.name
    }
}

private struct AbilityRow: View {
    let title: String
    let detail: String
    let state: String?
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    Text(detail)
                        .font(.rowDetail)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 8)
                if let state {
                    Text(state).font(.rowDetail).foregroundStyle(.secondary)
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

/// One built-in feature: how it is asked for, who has it, and the cards it answers with.
/// Read only: its permission is ticked per member, its prompts live under 闲聊.
private struct AbilitySheet: View {
    let feishu: FeishuChannel
    let capability: RemoteCapability

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SettingsSheet(title: capability.title, scrolls: true) {
            Section {
                Text(FeishuCardPreview.markdown(RemoteReport.helpText(for: [capability])))
                    .fixedSize(horizontal: false, vertical: true)
            } header: {
                Text("怎么用")
            } footer: {
                SheetNote(capability.note)
            }
            Section("谁能用") {
                if RemoteCapability.grantable.contains(capability) {
                    LabeledContent("管理员", value: "都能用")
                    LabeledContent("成员", value: AbilityHolders.list(AbilityHolders.names(of: capability, in: feishu)))
                } else {
                    LabeledContent("管理员", value: "只有管理员，只在私聊里")
                }
            }
            Section {
                ForEach(AbilitySamples.cards(for: capability), id: \.label) { sample in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(sample.label).font(.rowDetail).foregroundStyle(.secondary)
                        FeishuCardPreview(card: sample.card)
                    }
                    .padding(.vertical, 2)
                }
            } header: {
                Text("机器人回的卡片")
            } footer: {
                SheetNote("用示例内容画的，大致是飞书里的样子。卡片的文字和样式是固定的；发给模型的提示词在「闲聊 › 提示词和工具」里改")
            }
        } buttons: {
            Spacer()
            Button("完成") { dismiss() }
                .keyboardShortcut(.defaultAction)
        }
        .frame(height: 600)
    }
}

/// The cards a feature answers with, filled with made-up content.
@MainActor
enum AbilitySamples {
    private static let project = QuestionProject(name: "robot", path: "/tmp/robot", note: "示例项目")
    private static let answer = ProjectQuestion.Answer(text: "支持。\n\n**原因**\n上传在 `Upload.swift:42` 按分片续传，断线后从最后一片接着传。",
                                                       commit: "0123456789abcdef")
    private static let origin = ProjectQuestion.Origin(asker: "小王", place: "群聊「产品群」", inGroup: true,
                                                       question: .init(text: "上传支持断点续传吗？"))

    static func cards(for capability: RemoteCapability) -> [(label: String, card: FeishuCard)] {
        let denied = (label: "没有权限的人问到时", card: RemoteReport.deniedCard(capability))
        switch capability {
        case .sessions:
            let jobs = [JobLine(id: "a", title: "问项目 · robot", asker: "小王", place: "群聊「产品群」", state: .running,
                                since: Date().addingTimeInterval(-180))]
            return [("发「任务」", JobCards.list(jobs)), denied]
        case .review:
            return [("审查不了时", RemoteReview.refused("这条消息里没有 GitLab MR 链接。")), denied]
        case .chat:
            return [("模型的回答", RemoteChat.card("可以的。\n\n**怎么做**\n直接把要问的话发给我就行。")),
                    ("模型没答上来时", RemoteChat.failureCard("模型接口超时")), denied]
        case .chatHistory, .documents, .calendar:
            return [("模型读完后的回答", RemoteChat.card("今天主要讨论了三件事：\n1. 发版时间定在周四\n2. 登录页的文案\n3. 谁来跟进测试")), denied]
        case .projectQuestions:
            let source = ProjectQuestion.source(project, commit: answer.commit)
            return [("收到问题", FeishuCard(title: "", tone: .grey, blocks: [ProjectQuestion.acceptedNote(project)])),
                    ("群里问的，先发给管理员确认", JobCards.review(id: "sample", title: "问项目 · robot", origin: origin.job,
                                                         answer: answer.text, note: source)),
                    ("确认后，回复提问的人", JobCards.answer(answer.text, note: source)),
                    ("没分析出来，告诉提问的人", JobCards.failedNote),
                    ("没分析出来，告诉管理员", JobCards.failed("Claude Code 分析超过 10 分钟，没有写完。", title: "问项目 · robot",
                                                         origin: origin.job, askerTold: true)),
                    denied]
        case .requirements:
            return [("点「提需求」按钮", RequirementCards.blankForm), denied]
        }
    }
}

/// A Feishu card drawn roughly the way Feishu shows it: header, text, footnote, buttons.
/// For previews in Settings; nothing on it can be clicked.
struct FeishuCardPreview: View {
    let card: FeishuCard

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !card.title.isEmpty {
                Text(card.title)
                    .font(.system(size: 13, weight: .semibold))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(tint.opacity(0.16))
            }
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(card.blocks.enumerated()), id: \.offset) { _, block in
                    Text(Self.markdown(block))
                        .font(.system(size: 12.5))
                        .fixedSize(horizontal: false, vertical: true)
                }
                if card.form != nil {
                    Text("（这里是可以填写的表单）").font(.rowDetail).foregroundStyle(.tertiary)
                }
                if let note = card.note {
                    Text(note).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if !card.buttons.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(Array(card.buttons.enumerated()), id: \.offset) { _, button in
                            Text(button.text)
                                .font(.system(size: 12))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .foregroundStyle(button.style == .primary ? Color.white : button.style == .danger ? Color.bellRed : Color.primary)
                                .background(button.style == .primary ? Color.accentColor : Color.clear, in: RoundedRectangle(cornerRadius: 5))
                                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.quaternary))
                        }
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color(nsColor: .textBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary))
        .accessibilityElement(children: .combine)
    }

    private var tint: Color {
        switch card.tone {
        case .blue: .blue
        case .green: .green
        case .orange: .orange
        case .red: .red
        case .grey: .gray
        }
    }

    /// Feishu's markdown subset as SwiftUI shows it: inline marks kept, quote lines and
    /// Feishu's own colour tags reduced to their text.
    static func markdown(_ text: String) -> AttributedString {
        let plain = text.replacingOccurrences(of: #"</?font[^>]*>"#, with: "", options: .regularExpression)
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.hasPrefix("> ") ? "│ " + $0.dropFirst(2) : String($0) }
            .joined(separator: "\n")
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: plain, options: options)) ?? AttributedString(plain)
    }
}
