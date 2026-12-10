import AppKit
import BellCore
import BellUI
import SwiftUI

enum ReviewPreference {
    static let repository = "review.repository"
    static let baseBranch = "review.baseBranch"
    static let template = "review.promptTemplate"
    static let requireCurrentTarget = "review.requireCurrentTarget"
    static let model = "review.model"
    /// Where reports are saved; empty for `ReviewArchive.defaultRoot`.
    static let reportsFolder = "review.reportsFolder"
    private static let additionalRepositories = "review.additionalRepositories"

    static var reportsRoot: URL {
        let path = UserDefaults.standard.string(forKey: reportsFolder) ?? ""
        return path.isEmpty ? ReviewArchive.defaultRoot : URL(fileURLWithPath: path, isDirectory: true)
    }

    @MainActor static func chooseReportsFolder() -> String? {
        let panel = NSOpenPanel()
        panel.title = "选择审查报告的保存位置"
        panel.message = "已有报告留在原文件夹，审查列表只显示新位置里的报告。"
        panel.prompt = "选择"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = reportsRoot
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return url.path
    }

    /// Opens the folder, made first so Finder has something to show.
    @MainActor static func revealReportsFolder() {
        try? FileManager.default.createDirectory(at: reportsRoot, withIntermediateDirectories: true)
        NSWorkspace.shared.open(reportsRoot)
    }

    @MainActor static func projects(in store: SessionStore) -> [String] {
        let sessions = PanelLayout.projects(live: store.liveSessions, recent: store.tracker.recent,
                                           pinned: store.pinnedProjects)
        let extra = UserDefaults.standard.stringArray(forKey: additionalRepositories) ?? []
        let tasks = store.tasks.tasks.flatMap { $0.workspaces.map(\.projectRoot) }
        var seen: Set<String> = []
        return (store.pinnedProjects + sessions.map(\.id) + tasks + extra).filter {
            seen.insert($0).inserted && canReview($0)
        }
    }

    /// A Git repository of the user's own, not a checkout a review made.
    static func canReview(_ path: String) -> Bool {
        !ReviewRunner.isReviewCheckout(path)
            && FileManager.default.fileExists(atPath: (path as NSString).appendingPathComponent(".git"))
    }

    @MainActor static func chooseRepository() -> String? {
        let panel = NSOpenPanel()
        panel.title = "选择本地 Git 仓库"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        let root = ProjectInfo.lookup(cwd: url.resolvingSymlinksInPath().path).root
        guard FileManager.default.fileExists(atPath: (root as NSString).appendingPathComponent(".git")) else {
            let alert = NSAlert()
            alert.messageText = "请选择一个 Git 仓库"
            alert.runModal()
            return nil
        }
        return root
    }

    static func remember(_ path: String) {
        let previous = UserDefaults.standard.stringArray(forKey: additionalRepositories) ?? []
        guard !previous.contains(path) else { return }
        UserDefaults.standard.set(previous + [path], forKey: additionalRepositories)
    }

    /// `typed` as a branch name to compare against, trimmed; nil when empty or not a name
    /// Git accepts for a branch.
    static func validBranch(_ typed: String) -> String? {
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        let forbidden = CharacterSet(charactersIn: " ~^:?*[\\").union(.whitespacesAndNewlines).union(.controlCharacters)
        guard !name.isEmpty, !name.hasPrefix("-"), !name.hasPrefix("/"), !name.hasSuffix("/"),
              !name.hasSuffix("."), !name.hasSuffix(".lock"), !name.contains(".."), !name.contains("//"),
              !name.contains("@{"), name != "@",
              name.rangeOfCharacter(from: forbidden) == nil else { return nil }
        return name
    }

    static func displayName(_ path: String) -> String { (path as NSString).lastPathComponent }

    /// A project's name in a menu, or its path when another project has the same name.
    static func menuTitle(_ path: String, among all: [String]) -> String {
        let name = displayName(path)
        let duplicated = all.contains { $0 != path && displayName($0) == name }
        return duplicated ? (path as NSString).abbreviatingWithTildeInPath : name
    }
}

/// Settings › 工作流 › 代码审查.
struct ReviewSettings: View {
    let store: SessionStore

    @AppStorage(ReviewPreference.repository) private var repository = ""
    @AppStorage(ReviewPreference.baseBranch) private var baseBranch = "main"
    @AppStorage(ReviewPreference.template) private var template = ReviewRunner.defaultTemplate
    @AppStorage(ReviewPreference.requireCurrentTarget) private var requireCurrentTarget = true
    @AppStorage(ReviewPreference.model) private var model = ClaudeModel.recommended
    @AppStorage(ReviewPreference.reportsFolder) private var reportsFolder = ""
    /// Saved only once it is a branch name; until then the last good one stays in use.
    @ViewState private var typedBranch = UserDefaults.standard.string(forKey: ReviewPreference.baseBranch) ?? "main"

    private var projects: [String] {
        let existing = ReviewPreference.projects(in: store)
        return repository.isEmpty || existing.contains(repository) ? existing : [repository] + existing
    }

    var body: some View {
        Section("代码审查") {
            LabeledContent {
                Picker("默认仓库", selection: repositorySelection) {
                    Text("自动选择").tag("")
                    let all = projects
                    ForEach(all, id: \.self) { path in
                        Text(ReviewPreference.menuTitle(path, among: all)).tag(path)
                    }
                    Divider()
                    Text("选择文件夹…").tag(Self.chooseFolderTag)
                }
                .labelsHidden()
                .fixedSize()
            } label: {
                Text("默认仓库")
                if repository.isEmpty {
                    Text("自动选择时，按 MR 链接匹配已有项目")
                } else {
                    Text((repository as NSString).abbreviatingWithTildeInPath)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .id(WorkflowSettingsDestination.review)
            LabeledContent {
                TextField("目标分支", text: $typedBranch)
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 160)
                    .onChange(of: typedBranch) { _, typed in
                        if let branch = ReviewPreference.validBranch(typed) { baseBranch = branch }
                    }
            } label: {
                Text("目标分支")
                Text("只填分支名时，和这个分支比较")
            }
            if ReviewPreference.validBranch(typedBranch) == nil {
                InlineError(typedBranch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            ? "目标分支不能留空，仍用 \(baseBranch) 比较"
                            : "不是有效的分支名，仍用 \(baseBranch) 比较")
            }
            Toggle("要求源分支基于最新目标分支", isOn: $requireCurrentTarget)
            LabeledContent("模型") {
                Picker("模型", selection: $model) {
                    ForEach(ClaudeModel.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
            TemplateRow(
                title: "审查模板", text: $template, defaultText: ReviewRunner.defaultTemplate,
                variables: "可用变量：{{source_branch}}、{{target_branch}}、{{head_sha}}、{{target_sha}}、{{mr_url}}、{{focus}}"
            )
            LabeledContent {
                FolderMenu(
                    folder: ReviewPreference.reportsRoot,
                    reveal: ReviewPreference.revealReportsFolder,
                    choose: {
                        if let path = ReviewPreference.chooseReportsFolder() { reportsFolder = path }
                    },
                    reset: reportsFolder.isEmpty ? nil : { reportsFolder = "" }
                )
            } label: {
                Text("保存位置")
                FolderPath(folder: ReviewPreference.reportsRoot,
                           note: "每次审查保存为一个文件夹，内含 report.md。更改位置后，已有报告仍留在原文件夹。")
                Text("更改后，已有报告留在原文件夹，审查列表里不再显示")
            }
        }
    }

    /// Same menu item and tag as the new-review form's repository menu.
    private static let chooseFolderTag = "\u{0}choose"

    private var repositorySelection: Binding<String> {
        Binding(get: { repository }, set: { picked in
            guard picked == Self.chooseFolderTag else { repository = picked; return }
            // The open panel runs after the menu has closed.
            Task { @MainActor in
                guard let path = ReviewPreference.chooseRepository() else { return }
                ReviewPreference.remember(path)
                repository = path
            }
        })
    }
}
