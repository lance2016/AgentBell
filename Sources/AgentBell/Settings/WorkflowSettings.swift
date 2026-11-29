import AppKit
import SwiftUI

/// Settings › 工作流: the things Claude runs for you and writes up, one section each.
/// Every workflow has the same shape (its inputs, 默认模型, 保存位置, a template), so a new
/// one is one more section built from `FolderMenu` and `TemplateRow`, not one more tab.
struct WorkflowSettings: View {
    let store: SessionStore

    var body: some View {
        Form {
            TaskSettings(store: store)
            ReviewSettings(store: store)
            WeeklySettings()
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

/// A workflow's prompt template: one row on the page, edited in a sheet so the page
/// stays as short as its other rows.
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
            Text(text == defaultText ? "默认模板" : "已修改")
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
                Button("完成") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(16)
            .closesOnEscape(dismiss)
        }
        .frame(width: 480)
    }
}
