import BellCore
import SwiftUI

struct CommandTemplateEditor: View {
    let store: CommandTemplateStore
    let project: String?
    let close: () -> Void

    @State private var draft: CommandTemplate
    @State private var confirmingDelete = false
    @FocusState private var nameFocused: Bool

    init(store: CommandTemplateStore, template: CommandTemplate, project: String?, close: @escaping () -> Void) {
        self.store = store
        self.project = project
        self.close = close
        _draft = State(initialValue: template)
    }

    private var isEditing: Bool { store.templates.contains { $0.id == draft.id } }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("名称", text: $draft.name, prompt: Text("例如 Phoenix 根链路查询"))
                        .focused($nameFocused)
                    Picker("类型", selection: $draft.kind) {
                        ForEach(CommandTemplate.Kind.allCases, id: \.self) { kind in Text(kind.title).tag(kind) }
                    }
                    let projects = Set([project, draft.project].compactMap { $0 }).sorted()
                    if !projects.isEmpty {
                        Picker("显示范围", selection: $draft.project) {
                            Text("通用").tag(nil as String?)
                            ForEach(projects, id: \.self) { root in
                                Text((root as NSString).lastPathComponent).tag(Optional(root))
                            }
                        }
                    }
                }
                Section("模板正文") {
                    TextEditor(text: $draft.source)
                        .font(.system(size: 12, design: .monospaced))
                        .frame(minHeight: 76)
                        .accessibilityLabel("模板正文")
                    Text(draft.kind == .terminal
                         ? "用 {{name}} 添加变量。变量会作为一个参数填入，无需额外加引号。"
                         : "用 {{name}} 添加变量。查询需要的引号可以写在模板里。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(draft.variableNames, id: \.self) { key in
                    let variable = Binding(
                        get: { draft.variables[key, default: .init()] },
                        set: { draft.variables[key] = $0 }
                    )
                    Section(key) {
                        TextField("显示名称", text: variable.label, prompt: Text(key))
                        TextField("输入提示", text: variable.hint)
                        TextField("默认值", text: variable.defaultValue)
                        TextField("校验规则", text: variable.pattern, prompt: Text("可选，匹配整个输入的正则"))
                            .font(.system(size: 12, design: .monospaced))
                    }
                }
                if !draft.source.isEmpty && !draft.name.isEmpty && draft.validated == nil {
                    Text("检查变量的正则格式，以及默认值是否符合校验规则。")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                if isEditing {
                    Button("删除…", role: .destructive) { confirmingDelete = true }
                }
                if let error = store.error {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
                Spacer()
                Button("取消", role: .cancel, action: close).keyboardShortcut(.cancelAction)
                // ⌘↩, not ↩: the template's body is several lines.
                Button("保存") { if store.save(draft) { close() } }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: .command)
                    .help("保存（⌘↩）")
                    .disabled(draft.validated == nil)
            }
            .padding(12)
        }
        .frame(width: 460, height: 460)
        .onAppear { nameFocused = true }
        .alert("删除「\(draft.name)」？", isPresented: $confirmingDelete) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) { if store.remove(draft.id) { close() } }
        }
    }
}
