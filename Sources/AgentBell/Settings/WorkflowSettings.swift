import AppKit
import SwiftUI

/// Settings › 工作流: the things Claude runs for you and writes up, one section each.
/// Every workflow has the same shape, in the same order: its inputs, 模型, its templates, then
/// 保存位置 last, since it is set once. A new one is one more section built from `FolderMenu`,
/// `FolderPath` and `TemplateRow`, not one more tab.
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

@MainActor
@Observable
final class WorkflowSettingsNavigation {
    var destination: WorkflowSettingsDestination = .tasks
}

struct WorkflowSettings: View {
    let store: SessionStore
    @Bindable var navigation: WorkflowSettingsNavigation

    var body: some View {
        VStack(spacing: 0) {
            Picker("工作流设置", selection: $navigation.destination) {
                ForEach(WorkflowSettingsDestination.allCases) { destination in
                    Text(destination.title).tag(destination)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            Divider()
            Form {
                switch navigation.destination {
                case .tasks: TaskSettings(store: store)
                case .review: ReviewSettings(store: store)
                case .weekly: WeeklySettings()
                }
            }
            .id(navigation.destination)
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

    var body: some View {
        Menu(folder.lastPathComponent) {
            Button("在访达中显示", action: reveal)
            if let choose {
                Button("选择其他文件夹…", action: choose)
            }
            if let reset {
                Divider()
                Button("恢复默认", action: reset)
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

/// Changes apply as you type, like every other setting; 完成 only closes the sheet.
private struct TemplateEditor: View {
    let title: String
    @Binding var text: String
    let defaultText: String
    let variables: String

    @Environment(\.dismiss) private var dismiss
    @ViewState private var confirmingReset = false

    var body: some View {
        VStack(spacing: 0) {
            Text(title).font(.title2.weight(.semibold)).padding(.top, 16)
            Form {
                Section {
                    TextEditor(text: $text)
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
                Button("恢复默认…") { confirmingReset = true }
                    .disabled(text == defaultText)
                    .confirmationDialog("恢复默认\(title)？", isPresented: $confirmingReset) {
                        Button("恢复默认", role: .destructive) { text = defaultText }
                    } message: {
                        Text("你对模板的修改会被替换，无法撤销。")
                    }
                Spacer()
                // ⌘↩, not ↩: Return starts a line in the template above.
                Button("完成") { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: .command)
                    .help("完成（⌘↩）")
            }
            .padding(16)
            .closesOnEscape(dismiss)
        }
        // No wider than the settings window at its narrowest, or the sheet hangs off it.
        .frame(width: SettingsWindowController.minContentWidth)
    }
}
