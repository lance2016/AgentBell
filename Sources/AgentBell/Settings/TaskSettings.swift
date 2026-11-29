import AppKit
import BellCore
import SwiftUI

/// Settings › 工作流 › 开发任务.
struct TaskSettings: View {
    let store: SessionStore

    @AppStorage(TaskPreference.folder) private var folder = ""

    var body: some View {
        Section("开发任务") {
            LabeledContent {
                FolderMenu(
                    folder: TaskPreference.root,
                    reveal: { NSWorkspace.shared.open(store.tasks.root) },
                    choose: { if let path = chooseFolder() { move(to: path) } },
                    reset: folder.isEmpty ? nil : { move(to: "") }
                )
            } label: {
                Text("保存位置")
                Text((TaskPreference.root.path as NSString).abbreviatingWithTildeInPath)
                    .textSelection(.enabled)
                    .help("每个任务保存为一个文件夹，内含 task.md，可以直接编辑。更改位置时，已有任务会一起移过去。")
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
