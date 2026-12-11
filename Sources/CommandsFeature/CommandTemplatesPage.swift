import AppKit
import BellCore
import BellUI
import SwiftUI

extension CommandTemplate.Kind {
    var title: String { self == .terminal ? "终端命令" : "查询表达式" }
    var symbol: String { self == .terminal ? "terminal" : "line.3.horizontal.decrease" }
    var copyTitle: String { self == .terminal ? "复制命令" : "复制查询" }
}

/// 常用命令: terminal commands and queries with variables to fill in, for 通用 or one project.
public enum CommandsPage {
    public static let feature = FeaturePage(
        id: "commands", title: "常用命令", symbol: "terminal", note: "填好变量就能复制的终端命令和查询",
        maxWidth: BellLayout.workspaceWidth, searchable: true,
        storedProjects: { CommandTemplateStore.shared.templates.compactMap(\.project) }
    ) { context in
        VStack(spacing: 0) {
            ProjectScopeBar(project: context.project, projects: context.projects, select: context.selectProject)
            CommandTemplatesPage(project: context.project, searchFocusRequest: context.searchFocusRequest,
                                 importFromFile: context.openTransferSettings, selectProject: context.selectProject)
        }
    }
}

struct CommandTemplatesPage: View {
    let project: String?
    /// ⌘F on this page: moves focus to its search field.
    var searchFocusRequest = 0
    /// Settings › 导入与导出, offered while the page is empty.
    var importFromFile: (() -> Void)?
    /// Moves the page to the scope a template was saved to, so it never vanishes on saving.
    var selectProject: ((String?) -> Void)?
    var store = CommandTemplateStore.shared

    @State private var draft: CommandTemplate?
    @State private var query = ""
    @FocusState private var searchFocused: Bool

    private var scoped: [CommandTemplate] { store.templates.filter { $0.project == project } }

    private var sections: [(title: String, templates: [CommandTemplate])] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matching = term.isEmpty ? scoped : scoped.filter {
            $0.name.localizedStandardContains(term) || $0.source.localizedStandardContains(term)
        }
        let label = project.map { ($0 as NSString).lastPathComponent } ?? "通用"
        return matching.isEmpty ? [] : [(label, matching)]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // The search leads the bar, as on 密钥 and 快捷链接, rather than a row of its own.
            WorkspaceToolbar(columnWidth: BellLayout.workspaceWidth) {
                if !scoped.isEmpty { searchField }
            } trailing: {
                Button(action: newTemplate) {
                    Label("新建模板…", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
            }
            if sections.isEmpty && !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ContentUnavailableView("没有匹配的命令", systemImage: "magnifyingglass")
                    .workspaceEmptyState()
                    .pageColumn()
            } else if sections.isEmpty && store.error == nil {
                ContentUnavailableView {
                    Label(project == nil ? "还没有通用命令" : "该项目还没有常用命令", systemImage: "terminal")
                } description: {
                    Text(project == nil
                         ? "用 {{name}} 标出变量，填入值后就能复制命令或查询。"
                         : "新建模板会保存到这个项目。也可以在上方切回「通用」。")
                } actions: {
                    if let importFromFile {
                        Button("从文件导入…", action: importFromFile)
                    }
                }
                .workspaceEmptyState()
                .pageColumn()
            } else {
                // Fills the pane, so the room beside a wide window scrolls too.
                ScrollView {
                    VStack(alignment: .leading, spacing: BellLayout.sectionGap) {
                        if let error = store.error {
                            StoreProblemRow(message: error, file: store.file, unreadable: store.unreadable,
                                            reset: store.backUpAndReset)
                        }
                        ForEach(sections.indices, id: \.self) { index in
                            section(index)
                        }
                    }
                    .workspaceColumn()
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .sheet(item: $draft) { template in
            CommandTemplateEditor(store: store, template: template, project: project, saved: { saved in
                if saved != project { selectProject?(saved) }
            }) {
                draft = nil
            }
        }
    }

    /// The same field as 快捷链接's: searches the names and the template text.
    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("搜索命令", text: $query).textFieldStyle(.plain).focused($searchFocused)
            if !query.isEmpty {
                Button("清除搜索", systemImage: "xmark.circle.fill") {
                    query = ""
                    searchFocused = true
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
            }
        }
        .padding(7)
        .background(BellLayout.controlFill, in: RoundedRectangle(cornerRadius: BellLayout.controlRadius))
        .frame(maxWidth: 320)
        .onChange(of: searchFocusRequest) { _, _ in searchFocused = true }
    }

    private func section(_ index: Int) -> some View {
        let section = sections[index]
        return VStack(alignment: .leading, spacing: 8) {
            CardColumns {
                ForEach(section.templates) { template in
                    CommandTemplateRow(template: template, store: store) { draft = template }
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
    let store: CommandTemplateStore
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
        // What was filled in comes back after a visit to another page.
        .onAppear { values = store.typedValues[template.id] ?? [:] }
        .onChange(of: values) { _, values in store.typedValues[template.id] = values }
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
