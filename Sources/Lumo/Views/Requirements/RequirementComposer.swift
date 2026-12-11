import BellCore
import BellUI
import SwiftUI

/// What was typed in the 新建需求 sheets, kept when a sheet is closed without adding it,
/// as the task form keeps its draft, and cleared once it is added.
struct RequirementDrafts {
    var manual = Manual()
    var paste = Paste()

    struct Manual {
        var title = ""
        var parts = RequirementBody()
        var reporter = ""
        var priority = DevTask.Priority.p2
        var kind = Requirement.Kind.feature
    }

    struct Paste {
        var text = ""
        var reporter = ""
        var useModel = true
    }
}

/// A 新建需求 sheet: its title, a body that scrolls once taller than the sheet may be, and
/// the buttons under it, always in sight. Narrowed to stay inside the menu bar panel.
private struct RequirementSheetFrame<Content: View, Buttons: View>: View {
    let title: String
    let width: CGFloat
    @ViewBuilder let content: Content
    @ViewBuilder let buttons: Buttons

    @State private var contentHeight: CGFloat = 0
    @State private var parentSize: CGSize?

    /// Room the title and the buttons take around the body.
    private var chromeHeight: CGFloat { 100 }

    var body: some View {
        VStack(spacing: 0) {
            Text(title).font(.headline).padding(.top, 16).padding(.bottom, 4)
            ScrollView {
                content
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(contentHeight, SheetHeight.limit(parent: parentSize?.height) - chromeHeight))
            Divider()
            HStack(spacing: 8) { buttons }
                .padding(16)
        }
        .frame(width: SheetHeight.width(width, parent: parentSize?.width))
        .background(SheetParentSize { parentSize = $0 })
    }
}

/// The sheets' add button: ⌘↩, so Return stays a new line in their boxes.
private struct SubmitButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title)
                KeyCap(keys: "⌘↩")
            }
        }
        .buttonStyle(.borderedProminent)
        .keyboardShortcut(.return, modifiers: .command)
    }
}

/// 手动填写: a requirement typed in, its parts and who asked.
struct ManualRequirementSheet: View {
    @Binding var draft: RequirementDrafts.Manual
    let save: (RequirementDraft, RequirementPerson?) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        RequirementSheetFrame(title: "新建需求", width: 520) {
            Form {
                Section {
                    TextField("标题", text: $draft.title, prompt: Text("一句话说清要什么"))
                    Picker("类型", selection: $draft.kind) {
                        ForEach([Requirement.Kind.feature, .bug], id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    TextField("提出人", text: $draft.reporter, prompt: Text("谁提的，可以不填"))
                    Picker("优先级", selection: $draft.priority) {
                        ForEach(DevTask.Priority.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                }
                Section {
                    ForEach(RequirementBody.Field.allCases, id: \.self) { field in
                        TextField(field.rawValue, text: Binding(get: { draft.parts[field] }, set: { draft.parts[field] = $0 }),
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
        } buttons: {
            Spacer()
            Button("取消", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
                .help("Esc，写了的内容会留着")
            SubmitButton(title: "添加") {
                let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty else { return }
                let name = draft.reporter.trimmingCharacters(in: .whitespaces)
                save(RequirementDraft(title: title, body: draft.parts, priority: draft.priority, kind: draft.kind),
                     name.isEmpty ? nil : RequirementPerson(name: name))
                draft = RequirementDrafts.Manual()
                dismiss()
            }
            .disabled(draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }
}

/// 粘贴一段文字: a chat log, an email, a list of asks. The model may split it into several
/// requirements; without it, or when it fails, the text goes in as one, kept as it was.
struct PasteRequirementSheet: View {
    let chat: FeishuChat
    @Binding var draft: RequirementDrafts.Paste
    /// The drafts, the pasted text, who asked, and whether the model tidied them.
    let save: ([RequirementDraft], String, RequirementPerson?, Bool) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var working = false
    @State private var failure: String?

    var body: some View {
        RequirementSheetFrame(title: "粘贴文字导入需求", width: 560) {
            VStack(spacing: 0) {
                pasteBox
                Form {
                    TextField("提出人", text: $draft.reporter, prompt: Text("谁提的，可以不填"))
                    // Shown off while there is no model, so it never looks on and greyed out.
                    Toggle(isOn: Binding(get: { draft.useModel && chat.isConfigured }, set: { draft.useModel = $0 })) {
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
            }
            .padding(.top, 8)
        } buttons: {
            if working {
                ProgressView().controlSize(.small)
                Text("正在整理…").font(.rowDetail).foregroundStyle(.secondary)
            }
            Spacer()
            // While the model tidies, the import still lands after a dismiss: closing then
            // would keep the draft and invite a second import of the same text.
            Button("取消", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
                .help("Esc，写了的内容会留着")
                .disabled(working)
            SubmitButton(title: "导入") {
                guard !working, !trimmed.isEmpty else { return }
                Task { await importText() }
            }
            .disabled(working || trimmed.isEmpty)
        }
        .interactiveDismissDisabled(working)
    }

    private var trimmed: String { draft.text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var pasteBox: some View {
        TextEditor(text: $draft.text)
            .font(.body)
            .scrollContentBackground(.hidden)
            .padding(8)
            .frame(height: 220)
            .background(BellLayout.insetFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(alignment: .topLeading) {
                if draft.text.isEmpty {
                    Text("粘贴聊天记录、邮件或一段需求说明")
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 8)
                        .allowsHitTesting(false)
                }
            }
            .padding(.horizontal, 16)
    }

    private func importText() async {
        let trimmed = trimmed
        let name = draft.reporter.trimmingCharacters(in: .whitespaces)
        let person = name.isEmpty ? nil : RequirementPerson(name: name)
        guard draft.useModel, chat.isConfigured else {
            save([.untidied(trimmed)], trimmed, person, false)
            draft = RequirementDrafts.Paste()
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
        draft = RequirementDrafts.Paste()
        dismiss()
    }
}
