import AppKit
import BellCore
import BellUI
import SwiftUI

/// Settings › 工作流 › 开发任务.
struct TaskSettings: View {
    let store: SessionStore

    @AppStorage(TaskPreference.folder) private var folder = ""
    @AppStorage(SummaryPreference.template) private var template = TaskSummary.defaultTemplate
    @AppStorage(SummaryPreference.model) private var model = ReviewModel.recommended
    @AppStorage(MergeRequestPreference.defaultReviewers) private var defaultReviewers = ""
    @ViewState private var confirmingReset = false

    var body: some View {
        Section("开发任务") {
            LabeledContent("模型") {
                Picker("模型", selection: $model) {
                    ForEach(ReviewModel.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
            .id(WorkflowSettingsDestination.tasks)
            TemplateRow(
                title: "小结模板", text: $template, defaultText: TaskSummary.defaultTemplate,
                variables: "没有变量。任务的下一步、说明、已记录的问题和每个会话的提问与回答会附在模板后面。「开发中遇到的问题」一节会单独拿出来，确认后记成问题。"
            )
            LabeledContent {
                TextField("默认评审人", text: $defaultReviewers, prompt: Text("GitLab 用户名，多个用逗号隔开"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 220)
            } label: {
                Text("默认评审人")
                Text("提交 MR 时预先填上。留空时用这个项目上次填的评审人")
            }
            LabeledContent {
                FolderMenu(
                    folder: TaskPreference.root,
                    reveal: { NSWorkspace.shared.open(store.tasks.root) },
                    choose: { if let path = chooseFolder() { move(to: path) } },
                    reset: folder.isEmpty ? nil : { confirmingReset = true },
                    resetTitle: "移回默认位置…"
                )
            } label: {
                Text("保存位置")
                FolderPath(folder: TaskPreference.root,
                           note: "每个任务保存为一个文件夹，内含 task.md，可以直接编辑。更改位置时，已有任务会一起移过去。")
            }
            .confirmationDialog("把开发任务移回默认位置？", isPresented: $confirmingReset) {
                Button("移回") { move(to: "") }
            } message: {
                Text("已有任务会一起移到 \((TaskArchive.defaultRoot.path as NSString).abbreviatingWithTildeInPath)。")
            }
        }
    }

    /// Empty for the default folder.
    private func move(to path: String) {
        let target = path.isEmpty ? TaskArchive.defaultRoot : URL(fileURLWithPath: path, isDirectory: true)
        do {
            try store.tasks.relocate(to: target)
            folder = path
        } catch {
            let alert = NSAlert()
            alert.messageText = "没能把任务移到新位置"
            alert.informativeText = "\(error.localizedDescription)\n\n保存位置没有更改。已经移过去的任务文件夹在 \((target.path as NSString).abbreviatingWithTildeInPath)。"
            alert.runModal()
        }
    }

    private func chooseFolder() -> String? {
        let panel = NSOpenPanel()
        panel.title = "选择开发任务的保存位置"
        panel.message = "已有任务会一起移过去。"
        panel.prompt = "选择"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = TaskPreference.root
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return url.path
    }
}
