import AppKit
import BellCore
import SwiftUI

extension CommandTemplate.Kind {
    var title: String { self == .terminal ? "终端命令" : "查询表达式" }
    var symbol: String { self == .terminal ? "terminal" : "line.3.horizontal.decrease" }
    var copyTitle: String { self == .terminal ? "复制命令" : "复制查询" }
}

struct CommandTemplatesPage: View {
    let project: String?
    var store = CommandTemplateStore.shared

    @State private var draft: CommandTemplate?

    private var sections: [(title: String, templates: [CommandTemplate])] {
        var sections = [("通用", store.templates.filter { $0.project == nil })]
        if let project {
            sections.insert(((project as NSString).lastPathComponent, store.templates.filter { $0.project == project }), at: 0)
        }
        return sections.filter { !$0.1.isEmpty }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Spacer()
                    TemplateTransferMenu(filename: "AgentBell 常用命令", visibleItems: sections.flatMap(\.templates)) {
                        try store.importArchive($0, project: project)
                    }
                    Button {
                        var template = CommandTemplate()
                        template.project = project
                        draft = template
                    } label: {
                        Label("新建模板", systemImage: "plus")
                    }
                    .buttonStyle(.bordered)
                }
                if let error = store.error {
                    Text(error).font(.rowDetail).foregroundStyle(.red)
                }
                if sections.isEmpty {
                    Text("添加常用的终端命令或查询表达式")
                        .font(.rowDetail)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 110)
                }
                ForEach(sections.indices, id: \.self) { index in
                    let section = sections[index]
                    if project != nil {
                        Text(section.title)
                            .font(.rowMeta.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .accessibilityAddTraits(.isHeader)
                    }
                    ForEach(section.templates) { template in
                        CommandTemplateRow(template: template) { draft = template }
                    }
                }
            }
            .padding(BellLayout.inset)
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity)
        }
        .sheet(item: $draft) { template in
            CommandTemplateEditor(store: store, template: template, project: project) {
                draft = nil
            }
        }
    }
}

private struct CommandTemplateRow: View {
    let template: CommandTemplate
    let edit: () -> Void

    @State private var values: [String: String] = [:]
    @State private var copyTime: Date?

    private var output: String? { template.fill(values) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: template.kind.symbol)
                    .foregroundStyle(.secondary)
                    .frame(width: 16)
                    .accessibilityHidden(true)
                Text(template.name)
                    .font(.rowTitle)
                    .lineLimit(2)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                Button(action: copy) {
                    Label(copyTime == nil ? template.kind.copyTitle : "已复制",
                          systemImage: copyTime == nil ? "doc.on.doc" : "checkmark")
                        .fixedSize()
                }
                .buttonStyle(.bordered)
                .tint(.accentColor)
                .disabled(output == nil)
                Button(action: edit) {
                    Image(systemName: "pencil")
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
                .foregroundStyle(.secondary)
                .help("编辑模板")
                .accessibilityLabel("编辑\(template.name)")
            }
            ForEach(template.variableNames, id: \.self) { key in
                variableField(key)
            }
            Text(verbatim: output ?? template.source)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(output == nil ? .secondary : .primary)
                .lineLimit(4)
                .fixedSize(horizontal: false, vertical: true)
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(BellLayout.insetFill, in: RoundedRectangle(cornerRadius: BellLayout.controlRadius))
        }
        .padding(12)
        .modifier(SessionGroupSurface())
        .onChange(of: template) {
            values = [:]
            copyTime = nil
        }
        .task(id: copyTime) {
            guard copyTime != nil else { return }
            do {
                try await Task.sleep(for: .seconds(1.5))
                copyTime = nil
            } catch {}
        }
    }

    private func variableField(_ key: String) -> some View {
        let variable = template.variables[key, default: .init()]
        let label = variable.label.isEmpty ? key : variable.label
        let binding = Binding(
            get: { values[key] ?? variable.defaultValue },
            set: { values[key] = $0; copyTime = nil }
        )
        let value = binding.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(label)
                    .font(.rowDetail)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: 110, alignment: .leading)
                    .fixedSize(horizontal: true, vertical: false)
                    .lineLimit(1)
                    .help(label)
                TextField(label, text: binding, prompt: Text(variable.hint.isEmpty ? "填写变量" : variable.hint))
                    .labelsHidden()
                    .font(.system(size: 12, design: .monospaced))
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(copy)
            }
            if !value.isEmpty && !variable.accepts(value) {
                Text(variable.hint.isEmpty ? "输入不符合模板的校验规则" : variable.hint)
                    .font(.rowMeta)
                    .foregroundStyle(.red)
            }
        }
    }

    private func copy() {
        guard let output else { return }
        NSPasteboard.general.clearContents()
        if NSPasteboard.general.setString(output, forType: .string) { copyTime = .now }
    }
}
