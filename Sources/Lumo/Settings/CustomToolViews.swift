import BellCore
import BellUI
import SwiftUI

/// One custom tool: what it is called, when it is used, what Claude is told, what Claude
/// may do, who may ask for it and how its answer looks.
struct CustomToolEditor: View {
    enum Mode: Identifiable {
        case add(CustomTool)
        case edit(CustomTool)

        var id: String { tool.id }

        var tool: CustomTool {
            switch self {
            case .add(let tool), .edit(let tool): tool
            }
        }

        var isNew: Bool {
            if case .add = self { return true }
            return false
        }
    }

    let feishu: FeishuChannel
    let mode: Mode

    @Environment(\.dismiss) private var dismiss
    @State private var tool: CustomTool
    @State private var confirmingDelete = false

    init(feishu: FeishuChannel, mode: Mode) {
        self.feishu = feishu
        self.mode = mode
        _tool = State(initialValue: mode.tool)
    }

    private var touched: Bool { tool != mode.tool || !mode.isNew }

    var body: some View {
        let problem = tool.problem(among: feishu.tools.tools)
        SettingsSheet(title: mode.isNew ? "添加自定义工具" : "编辑自定义工具", scrolls: true) {
            Section {
                TextField("名称", text: $tool.title, prompt: Text("比如 查线上日志"))
                TextField("什么时候用", text: $tool.trigger, prompt: Text("比如 问到线上某轮对话为什么没回答时"), axis: .vertical)
                    .lineLimit(1...3)
                TextField("关键词", text: $tool.keyword, prompt: Text("可以不填"))
            } footer: {
                SheetNote("「什么时候用」是给闲聊模型看的，它靠这句话决定要不要用这个工具，写得越具体越不容易选错。"
                    + "填了关键词，发「关键词 要做的事」就直接开始，不经过模型，闲聊没开也能用")
            }
            Section {
                TextEditor(text: $tool.instruction)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .frame(height: 96)
                Picker("在哪个项目里", selection: $tool.project) {
                    Text("不需要项目").tag("")
                    ForEach(projectNames, id: \.self) { Text($0).tag($0) }
                }
                Picker("模型", selection: $tool.model) {
                    ForEach(ClaudeModel.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            } header: {
                Text("给 Claude 的指令")
            } footer: {
                SheetNote("每次请求，Claude Code 在这台 Mac 上运行一次：先看到这段指令，再看到对方的要求。可以写「用 xxx skill 处理」，"
                    + "也可以写清楚回答的格式。选了项目，Claude 读的是 origin 上最新代码的一份临时检出，不碰你的工作目录；"
                    + "要改代码请用「开发」")
            }
            Section {
                Picker("Claude 能做什么", selection: $tool.access) {
                    ForEach(CustomTool.Access.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker("谁能用", selection: audience) {
                    ForEach(CustomTool.Audience.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .disabled(tool.access == .commands)
                if tool.effectiveAudience == .members {
                    LabeledContent("现在勾选的成员", value: AbilityHolders.list(AbilityHolders.names(of: tool, in: feishu)))
                    Toggle(isOn: $tool.reviewed) {
                        Text("成员问的，答案先给管理员确认")
                        Text("管理员点了才回复对方。关掉就直接回复：Claude 读到的项目代码和 skill 内容可能原样出现在答案里")
                    }
                }
            } header: {
                Text("权限")
            } footer: {
                SheetNote(tool.access.note + (tool.access == .commands ? "；模型替你选中它时，会先发确认卡片，点「执行」才开始" : "")
                    + (tool.effectiveAudience == .members ? "。给谁用，在成员的编辑页里勾选" : ""))
            }
            Section {
                TextField("卡片标题", text: $tool.cardTitle, prompt: Text("可以不填"))
                TextField("收到时说", text: $tool.acknowledgement, prompt: Text(CustomTool(title: tool.title).takenNote))
                FeishuCardPreview(card: tool.answerCard("**结论**\n这里是 Claude 的回答，格式由上面的指令决定。"))
                    .padding(.vertical, 2)
            } header: {
                Text("回复")
            } footer: {
                SheetNote("卡片的样子是固定的：标题、Claude 的回答、一行说明。回答怎么组织，写在给 Claude 的指令里")
            }
            Section {
                Toggle("启用", isOn: $tool.isEnabled)
            }
            if touched, let problem {
                Section { InlineError(problem) }
            }
        } buttons: {
            if !mode.isNew {
                Button("删除…", role: .destructive) { confirmingDelete = true }
            }
            Spacer()
            Button("取消", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button(mode.isNew ? "添加" : "保存") {
                feishu.tools.save(tool)
                dismiss()
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(problem != nil)
        }
        .frame(height: 640)
        .confirmationDialog("删除「\(mode.tool.title)」？", isPresented: $confirmingDelete) {
            Button("删除", role: .destructive) {
                feishu.tools.remove(mode.tool.id)
                dismiss()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("删除后没人能再用它，给成员勾的权限也一起去掉")
        }
    }

    /// The stored choice, shown as admins-only while the tool runs commands.
    private var audience: Binding<CustomTool.Audience> {
        Binding(get: { tool.effectiveAudience }, set: { tool.audience = $0 })
    }

    /// The projects of 问项目, and the tool's own when it has since been removed there.
    private var projectNames: [String] {
        let names = feishu.questions.projects.map(\.name)
        return tool.project.isEmpty || names.contains(tool.project) ? names : names + [tool.project]
    }
}

/// The skills in the user's own Claude folder: picking one starts a tool from it.
struct SkillPicker: View {
    let pick: (LocalSkill) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var skills: [LocalSkill] = []
    @State private var search = ""
    @State private var loaded = false

    private var shown: [LocalSkill] {
        let word = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !word.isEmpty else { return skills }
        return skills.filter { $0.name.lowercased().contains(word) || $0.description.lowercased().contains(word) }
    }

    var body: some View {
        SettingsSheet(title: "从本机 skill 添加", scrolls: true) {
            Section {
                TextField("搜索", text: $search, prompt: Text("名字或说明里的词"))
            }
            Section {
                if loaded, shown.isEmpty {
                    Text(skills.isEmpty ? "~/.claude/skills 里还没有 skill" : "没有找到").foregroundStyle(.secondary)
                }
                ForEach(shown) { skill in
                    Button {
                        dismiss()
                        pick(skill)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(skill.name)
                            Text(skill.description.isEmpty ? "没有说明" : skill.description)
                                .font(.rowDetail)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            } footer: {
                SheetNote("读的是 ~/.claude/skills 里每个 skill 的名字和说明。选一个后还要确认什么时候用、谁能用，再保存")
            }
        } buttons: {
            Spacer()
            Button("取消", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
        .frame(height: 560)
        .task {
            skills = CustomTools.localSkills()
            loaded = true
        }
    }
}
