import BellCore
import BellUI
import SwiftUI

/// 手动填写: a requirement typed in, its parts and who asked.
struct ManualRequirementSheet: View {
    let save: (RequirementDraft, RequirementPerson?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var parts = RequirementBody()
    @State private var reporter = ""
    @State private var priority = DevTask.Priority.p2
    @State private var kind = Requirement.Kind.feature

    var body: some View {
        VStack(spacing: 0) {
            Text("新建需求").font(.headline).padding(.top, 16)
            Form {
                Section {
                    TextField("标题", text: $title, prompt: Text("一句话说清要什么"))
                    Picker("类型", selection: $kind) {
                        ForEach([Requirement.Kind.feature, .bug], id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    TextField("提出人", text: $reporter, prompt: Text("谁提的，可以不填"))
                    Picker("优先级", selection: $priority) {
                        ForEach(DevTask.Priority.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                }
                Section {
                    ForEach(RequirementBody.Field.allCases, id: \.self) { field in
                        TextField(field.rawValue, text: Binding(get: { parts[field] }, set: { parts[field] = $0 }),
                                  axis: .vertical)
                            .lineLimit(2...6)
                    }
                } footer: {
                    Text("都可以先空着，之后在详情里补")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)
            Divider()
            HStack {
                Spacer()
                Button("取消", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("添加") {
                    let name = reporter.trimmingCharacters(in: .whitespaces)
                    save(RequirementDraft(title: title.trimmingCharacters(in: .whitespacesAndNewlines), body: parts,
                                          priority: priority, kind: kind),
                         name.isEmpty ? nil : RequirementPerson(name: name))
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(16)
        }
        .frame(width: 520)
    }
}

/// 粘贴一段文字: a chat log, an email, a list of asks. The model may split it into several
/// requirements; without it, or when it fails, the text goes in as one, kept as it was.
struct PasteRequirementSheet: View {
    let chat: FeishuChat
    /// The drafts, the pasted text, who asked, and whether the model tidied them.
    let save: ([RequirementDraft], String, RequirementPerson?, Bool) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var reporter = ""
    @State private var useModel = true
    @State private var working = false
    @State private var failure: String?

    var body: some View {
        VStack(spacing: 0) {
            Text("粘贴文字导入需求").font(.headline).padding(.top, 16).padding(.bottom, 12)
            TextEditor(text: $text)
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(8)
                .frame(height: 220)
                .background(BellLayout.insetFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(alignment: .topLeading) {
                    if text.isEmpty {
                        Text("粘贴聊天记录、邮件或一段需求说明")
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 13)
                            .padding(.vertical, 8)
                            .allowsHitTesting(false)
                    }
                }
                .padding(.horizontal, 16)
            Form {
                TextField("提出人", text: $reporter, prompt: Text("谁提的，可以不填"))
                // Shown off while there is no model, so it never looks on and greyed out.
                Toggle(isOn: Binding(get: { useModel && chat.isConfigured }, set: { useModel = $0 })) {
                    Text("用模型整理")
                    Text(chat.isConfigured ? "分成背景、期望、验收标准；一段文字里有几条就拆成几条。原文会保留在来源里"
                                           : "在「设置 › 飞书机器人 › 闲聊」里配置模型接口后可用")
                }
                .disabled(!chat.isConfigured)
                if let failure {
                    InlineError(failure)
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)
            Divider()
            HStack {
                if working {
                    ProgressView().controlSize(.small)
                    Text("正在整理…").font(.rowDetail).foregroundStyle(.secondary)
                }
                Spacer()
                Button("取消", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("导入") { Task { await importText() } }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(working || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(16)
        }
        .frame(width: 560)
    }

    private func importText() async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = reporter.trimmingCharacters(in: .whitespaces)
        let person = name.isEmpty ? nil : RequirementPerson(name: name)
        guard useModel, chat.isConfigured else {
            save([.untidied(trimmed)], trimmed, person, false)
            dismiss()
            return
        }
        working = true
        failure = nil
        let result = await RequirementTidier.tidy(trimmed, many: true, chat: chat)
        working = false
        if let reason = result.failure {
            // Kept open: the user decides between trying again and importing as it is.
            failure = "没能整理：\(reason)。关掉「用模型整理」可以按原文导入"
            return
        }
        save(result.drafts, trimmed, person, true)
        dismiss()
    }
}

/// 让 Claude 整理: a few words, often with Feishu links. A Claude session in the project
/// picked reads them and the documents, writes the requirement up and talks the plan over.
struct IntakeRequirementSheet: View {
    let projects: [ProjectEntry]
    let start: (_ words: String, _ kind: Requirement.Kind, _ project: String?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var words = ""
    @State private var kind = Requirement.Kind.feature
    /// A project's id, or nil for a folder picked after.
    @State private var project: String?

    private var trimmed: String { words.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(spacing: 0) {
            Text("让 Claude 整理需求").font(.headline).padding(.top, 16).padding(.bottom, 12)
            TextEditor(text: $words)
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(8)
                .frame(height: 160)
                .background(BellLayout.insetFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(alignment: .topLeading) {
                    if words.isEmpty {
                        Text("几句话说要什么，可以贴飞书文档链接")
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 13)
                            .padding(.vertical, 8)
                            .allowsHitTesting(false)
                    }
                }
                .padding(.horizontal, 16)
            Form {
                Section {
                    Picker("类型", selection: $kind) {
                        ForEach([Requirement.Kind.feature, .bug], id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Picker("在哪个项目里", selection: $project) {
                        ForEach(projects.prefix(10)) { Text($0.name).tag(String?.some($0.id)) }
                        Text("选择文件夹…").tag(String?.none)
                    }
                } footer: {
                    Text(footer)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)
            Divider()
            HStack {
                Spacer()
                Button("取消", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("开始整理") {
                    start(trimmed, kind, project)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(trimmed.isEmpty)
            }
            .padding(16)
        }
        .frame(width: 560)
        .onAppear { project = projects.first?.id }
    }

    private var footer: String {
        let what = kind == .bug ? "排查原因" : "技术方案"
        var text = "会在终端开一个 Claude 会话：读你写的话，整理成需求，再和你讨论\(what)，你说可以了才写进「方案」。原话留在来源里"
        if !FeishuDocument.documentURLs(in: words).isEmpty {
            text += "。飞书文档用 lark-cli 读，原文也存进来源；没装或没登录的，先在终端运行 lark-cli auth login"
        }
        return text
    }
}
