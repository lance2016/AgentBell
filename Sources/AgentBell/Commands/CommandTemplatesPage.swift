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
        WorkspacePage { width in
            VStack(alignment: .leading, spacing: 0) {
                WorkspaceToolbar(horizontalInset: 0) {
                    EmptyView()
                } trailing: {
                    Button(action: newTemplate) {
                        Label("新建模板…", systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                }
                if sections.isEmpty && store.error == nil {
                    ContentUnavailableView("还没有常用命令", systemImage: "terminal",
                                           description: Text("用 {{name}} 标出变量，填入值后就能复制命令或查询。"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: BellLayout.sectionGap) {
                            if let error = store.error {
                                InlineError(error)
                            }
                            ForEach(sections.indices, id: \.self) { index in
                                section(index, width: width)
                            }
                        }
                        .padding(.vertical, BellLayout.inset)
                    }
                }
            }
        }
        .sheet(item: $draft) { template in
            CommandTemplateEditor(store: store, template: template, project: project) {
                draft = nil
            }
        }
    }

    private func section(_ index: Int, width: CGFloat) -> some View {
        let section = sections[index]
        let count = width >= BellLayout.splitToolWidth && section.templates.count > 1 ? 2 : 1
        let columns = Array(repeating: GridItem(.flexible(), spacing: BellLayout.sectionGap, alignment: .top), count: count)
        return VStack(alignment: .leading, spacing: 8) {
            if project != nil {
                WorkspaceSectionTitle(title: section.title)
            }
            LazyVGrid(columns: columns, alignment: .leading, spacing: BellLayout.sectionGap) {
                ForEach(section.templates) { template in
                    CommandTemplateRow(template: template) { draft = template }
                }
            }
        }
    }

    private func newTemplate() {
        var template = CommandTemplate()
        template.project = project
        draft = template
    }
}

private struct CommandTemplateRow: View {
    let template: CommandTemplate
    let edit: () -> Void

    @State private var values: [String: String] = [:]
    @State private var copyTime: Date?

    private var output: String? { template.fill(values) }

    /// The variables still standing between the template and a command to copy.
    private var missing: [String] {
        template.variableNames.compactMap { key in
            let variable = template.variables[key, default: .init()]
            let value = (values[key] ?? variable.defaultValue).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !variable.accepts(value) else { return nil }
            return variable.label.isEmpty ? key : variable.label
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    Label(template.name, systemImage: template.kind.symbol)
                        .font(.groupName)
                        .fixedSize()
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 4)
                    rowActions
                }
                VStack(alignment: .leading, spacing: 8) {
                    WorkspaceSectionTitle(title: template.name, symbol: template.kind.symbol)
                    HStack {
                        Spacer(minLength: 0)
                        rowActions
                    }
                }
            }
            if !template.variableNames.isEmpty {
                // One column of names, right-aligned, so the fields start on one line.
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 8) {
                    ForEach(template.variableNames, id: \.self) { key in
                        variableRows(key)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                if output == nil, !missing.isEmpty {
                    Text("填好「\(missing.joined(separator: "」「"))」后可以复制")
                        .font(.rowMeta)
                        .foregroundStyle(.secondary)
                }
                Text(verbatim: output ?? template.source)
                    .font(.toolCode)
                    .foregroundStyle(output == nil ? .secondary : .primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .padding(9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(BellLayout.insetFill, in: RoundedRectangle(cornerRadius: BellLayout.controlRadius))
            }
        }
        .toolCard()
        .contextMenu { Button("编辑模板…", action: edit) }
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

    private var rowActions: some View {
        HStack(spacing: 4) {
            Button(action: copy) {
                Label(copyTime == nil ? template.kind.copyTitle : "已复制",
                      systemImage: copyTime == nil ? "doc.on.doc" : "checkmark")
            }
            .buttonStyle(.bordered)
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
        .fixedSize()
    }

    @ViewBuilder private func variableRows(_ key: String) -> some View {
        let variable = template.variables[key, default: .init()]
        let label = variable.label.isEmpty ? key : variable.label
        let binding = Binding(
            get: { values[key] ?? variable.defaultValue },
            set: { values[key] = $0; copyTime = nil }
        )
        let value = binding.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        GridRow {
            Text(label)
                .font(.rowDetail)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(maxWidth: 110, alignment: .trailing)
                .gridColumnAlignment(.trailing)
                .help(label)
            TextField(label, text: binding, prompt: Text(variable.hint.isEmpty ? "填写变量" : variable.hint))
                .labelsHidden()
                .font(.toolCode)
                .textFieldStyle(.roundedBorder)
                .onSubmit(copy)
        }
        if !value.isEmpty && !variable.accepts(value) {
            GridRow {
                Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                InlineError(variable.hint.isEmpty ? "输入不符合模板的校验规则" : variable.hint)
            }
        }
    }

    private func copy() {
        guard let output else { return }
        NSPasteboard.general.clearContents()
        if NSPasteboard.general.setString(output, forType: .string) { copyTime = .now }
    }
}
