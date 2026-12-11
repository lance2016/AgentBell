import AppKit
import BellUI
import SwiftUI

/// Settings › 工作流: the proxy their background runs share, then the things Claude runs for
/// you and writes up, one section each, all on one page. Every workflow has the same shape,
/// in the same order: its inputs, 模型, its templates, then 保存位置 last, since it is set
/// once. A new one is one more section built from `FolderMenu`, `FolderPath` and
/// `TemplateRow`, not one more tab.
enum WorkflowSettingsDestination: String, CaseIterable, Identifiable {
    case tasks, review, weekly

    var id: Self { self }

    var title: String {
        switch self {
        case .tasks: "开发任务"
        case .review: "代码审查"
        case .weekly: "周报和月报"
        }
    }
}

/// The section a link from elsewhere asks for; the page scrolls to it once, then forgets it.
@MainActor
@Observable
final class WorkflowSettingsNavigation {
    var destination: WorkflowSettingsDestination?
}

struct WorkflowSettings: View {
    let store: SessionStore
    @Bindable var navigation: WorkflowSettingsNavigation

    var body: some View {
        ScrollViewReader { proxy in
            Form {
                Section { SettingsPaneHeader(.workflows) }
                BackgroundProxySettings(store: store)
                // Each section's first row carries its id, for the scroll.
                TaskSettings(store: store)
                ReviewSettings(store: store)
                WeeklySettings()
            }
            .onChange(of: navigation.destination, initial: true) { _, destination in
                guard let destination else { return }
                // After the page has laid out, or there is nothing to scroll to yet.
                Task { @MainActor in
                    proxy.scrollTo(destination, anchor: .top)
                    navigation.destination = nil
                }
            }
        }
    }
}

/// Where a workflow saves its output: the folder's name, and what can be done with it.
/// Commands, so a pull-down menu (HIG), the way Safari shows its download folder.
struct FolderMenu: View {
    let folder: URL
    let reveal: () -> Void
    var choose: (() -> Void)?
    var reset: (() -> Void)?
    var resetTitle = "恢复默认"

    var body: some View {
        Menu(folder.lastPathComponent) {
            Button("在访达中显示", action: reveal)
            if let choose {
                Button("选择其他文件夹…", action: choose)
            }
            if let reset {
                Divider()
                Button(resetTitle, action: reset)
            }
        }
        .fixedSize()
    }
}

/// The folder's path under 保存位置: one line, shortened in the middle so rows keep one
/// height; the whole path is in the tooltip.
struct FolderPath: View {
    let folder: URL
    let note: String

    var body: some View {
        let path = (folder.path as NSString).abbreviatingWithTildeInPath
        Text(path)
            .lineLimit(1)
            .truncationMode(.middle)
            .textSelection(.enabled)
            .help("\(path)\n\n\(note)")
    }
}

/// A workflow's prompt template: one row on the page, edited in a sheet so the page
/// stays as short as its other rows. Only a changed template says so; the default needs no note.
struct TemplateRow: View {
    let title: String
    @Binding var text: String
    let defaultText: String
    let variables: String

    @ViewState private var editing = false

    var body: some View {
        LabeledContent {
            Button("编辑…") { editing = true }
        } label: {
            Text(title)
            if text != defaultText {
                Text("已修改")
            }
        }
        .sheet(isPresented: $editing) {
            TemplateEditor(title: title, text: $text, defaultText: defaultText, variables: variables)
        }
    }
}

/// Edits a draft, as the command template editor does: 保存 keeps it, 取消 or Esc drops it.
private struct TemplateEditor: View {
    let title: String
    @Binding var text: String
    let defaultText: String
    let variables: String

    @Environment(\.dismiss) private var dismiss
    @ViewState private var draft: String

    init(title: String, text: Binding<String>, defaultText: String, variables: String) {
        self.title = title
        _text = text
        self.defaultText = defaultText
        self.variables = variables
        _draft = ViewState(initialValue: text.wrappedValue)
    }

    var body: some View {
        VStack(spacing: 0) {
            Text(title).font(.headline).padding(.top, 16)
            Form {
                Section {
                    TextEditor(text: $draft)
                        .font(.system(.callout, design: .monospaced))
                        .frame(height: 280)
                        .scrollDisabled(false)
                        .accessibilityLabel(title)
                    Text(variables)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)
            Divider()
            HStack {
                // Only fills the draft: 取消 still keeps the saved template.
                Button("恢复默认") { draft = defaultText }
                    .disabled(draft == defaultText)
                Spacer()
                Button("取消", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                // ⌘↩, not ↩: Return starts a line in the template above.
                Button("保存") {
                    text = draft
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
                .help("保存（⌘↩）")
            }
            .padding(16)
        }
        // No wider than the settings window at its narrowest, or the sheet hangs off it.
        .frame(width: SettingsWindowController.minContentWidth)
    }
}
