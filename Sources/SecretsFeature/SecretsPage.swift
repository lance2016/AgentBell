import AppKit
import BellUI
import KeyVaultCore
import KeyVaultStore
import SwiftUI

/// 密钥: API keys and other secrets, behind Touch ID. The vault locks whenever the panel
/// goes away, and the panel stays up while the Touch ID prompt has the focus.
public enum SecretsPage {
    public static let feature = FeaturePage(
        id: "secrets", title: "密钥", symbol: "key", note: "API key 等密钥，验证指纹后查看",
        panelDidHide: { KeyVault.shared.lock() },
        holdsPanel: { KeyVault.shared.isAuthenticating }
    ) { context in
        SecretsView(vault: KeyVault.shared, visit: context.visit)
    }
}

/// The one vault: a single Keychain item that only this app's signature reads silently.
@MainActor
enum KeyVault {
    static let shared = VaultSession(
        service: "\(Bundle.main.bundleIdentifier ?? "lumo").key-vault",
        label: "\(AppBrand.displayName) · 密钥库"
    )
}

/// API keys and other secrets. Opening the page asks for Touch ID or the login password;
/// leaving it locks the vault again.
struct SecretsView: View {
    let vault: VaultSession
    /// Bumped when the panel comes back on this page: the view stays, `onAppear` does not run.
    let visit: Int

    @Environment(\.presentOpenPanel) private var presentOpenPanel
    @Environment(\.presentSavePanel) private var presentSavePanel
    @State private var query = ""
    @State private var revealed: Set<UUID> = []
    @State private var editing: SecretEntry?
    @State private var importing: SecretImportRequest?
    @State private var archiveToOpen: SecretArchiveRequest?
    @State private var exporting = false
    @State private var pendingExport: SecretExportFile?
    @State private var deleting: SecretEntry?
    @State private var status: String?
    @State private var problem: String?

    private var matching: [SecretEntry] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let sorted = vault.entries.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        guard !term.isEmpty else { return sorted }
        return sorted.filter { entry in
            [entry.name, entry.envName, entry.note, SecretProvider.find(entry.provider)?.name ?? ""]
                .contains { $0.localizedStandardContains(term) }
                || entry.tags.contains { $0.localizedStandardContains(term) }
        }
    }

    var body: some View {
        Group {
            if vault.state == .unlocked {
                unlocked
            } else {
                locked
            }
        }
        .onAppear(perform: askOnArrival)
        .onChange(of: visit) { _, _ in askOnArrival() }
        // Another page, or the panel closing: the keys do not wait in memory for a return.
        .onDisappear { vault.lock() }
        .onChange(of: vault.state) { _, state in
            guard state != .unlocked else { return }
            // Locked by the timer, the screen or the panel closing: nothing stays on screen.
            // The editor goes too, with what was typed in it; the locked page says why.
            if editing != nil { status = "已自动上锁，正在编辑的密钥没有保存" }
            revealed = []
            editing = nil
            importing = nil
            archiveToOpen = nil
            exporting = false
            deleting = nil
            query = ""
        }
        .sheet(item: $editing) { entry in
            SecretEditor(vault: vault, entry: entry) { editing = nil }
        }
        .sheet(item: $importing) { request in
            SecretImportSheet(vault: vault, request: request) { result in
                importing = nil
                if let result { show(result) }
            }
        }
        .sheet(item: $archiveToOpen) { request in
            SecretArchivePasswordSheet(vault: vault, request: request) { opened in
                archiveToOpen = nil
                if let opened { importing = opened }
            }
        }
        .sheet(isPresented: $exporting, onDismiss: savePendingExport) {
            SecretExportSheet(vault: vault) { file in
                pendingExport = file
                exporting = false
            }
        }
        .alert("删除「\(deleting?.name ?? "")」？", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        )) {
            Button("删除", role: .destructive) { if let deleting { remove(deleting) } }
            Button("取消", role: .cancel) {}
        } message: {
            Text("删除后无法恢复。如果还要用，先导出一份加密备份。")
        }
    }

    // MARK: - Locked

    /// Asking (the system prompt is up), or waiting after a cancel or a failure with a way
    /// to ask again.
    private var locked: some View {
        VStack(spacing: 12) {
            Image(systemName: vault.isAuthenticating ? "touchid" : "lock")
                .font(.system(size: 28, weight: .regular))
                .foregroundStyle(.secondary)
                .frame(height: 36)
                .accessibilityHidden(true)
            Text(vault.isAuthenticating ? "正在验证身份" : "密钥已上锁")
                .font(.panelHeader)
            // The system prompt only says "the password for <full name>", which people
            // mistake for their Apple Account's.
            Text(vault.isAuthenticating
                 ? "请输入登录这台 Mac 时用的密码，不是 Apple 账户密码"
                 : "用触控 ID 或这台 Mac 的登录密码验证后查看")
                .font(.rowDetail)
                .foregroundStyle(.secondary)
            if !vault.isAuthenticating {
                Button("验证并查看", action: unlock)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .padding(.top, 4)
            }
            if let problem { InlineError(problem) }
            if let status { Text(status).font(.rowDetail).foregroundStyle(.secondary) }
            Text("离开此页、空闲 5 分钟或锁屏后自动上锁")
                .font(.rowMeta)
                .foregroundStyle(.tertiary)
                .padding(.top, 8)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 360)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
    }

    /// Arriving on the page is the request to see the keys, so the prompt comes by itself,
    /// once per arrival: after a cancel the page waits for the button.
    private func askOnArrival() {
        guard vault.state == .locked, !vault.isAuthenticating else { return }
        unlock()
    }

    private func unlock() {
        problem = nil
        status = nil
        Task {
            do {
                try await vault.unlock()
            } catch AuthFailure.canceled {
                status = "已取消验证"
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    // MARK: - Unlocked

    private var unlocked: some View {
        VStack(alignment: .leading, spacing: 0) {
            WorkspaceToolbar(columnWidth: BellLayout.toolboxWidth) {
                if !vault.entries.isEmpty { searchField }
            } trailing: {
                Button("上锁", systemImage: "lock") { vault.lock() }
                    .buttonStyle(.borderless)
                    .help("立即上锁，清空已显示的密钥")
                // The keys' own: never part of Settings › 导入与导出, which writes plain JSON.
                Menu {
                    Button("从配置文件导入…", systemImage: "square.and.arrow.down", action: chooseImportFile)
                    Button("导出…", systemImage: "square.and.arrow.up") { vault.touch(); exporting = true }
                        .disabled(vault.entries.isEmpty)
                } label: {
                    Label("导入／导出", systemImage: "arrow.up.arrow.down")
                }
                .fixedSize()
                .disabled(vault.isAuthenticating)
                .help("从 .env、JSON 等文件导入，或导出加密备份")
                Button(action: newEntry) {
                    Label("新建…", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
            }
            if let problem { InlineError(problem).pageColumn(maxWidth: BellLayout.toolboxWidth).padding(.top, 8) }
            if let status {
                Text(status).font(.rowDetail).foregroundStyle(.secondary)
                    .pageColumn(maxWidth: BellLayout.toolboxWidth).padding(.top, 8)
            }
            if vault.entries.isEmpty {
                ContentUnavailableView {
                    Label("还没有密钥", systemImage: "key")
                } description: {
                    Text("新建一个，或者从 .env、JSON、TOML 等配置文件里导入")
                } actions: {
                    Button("从配置文件导入…", action: chooseImportFile)
                }
                .workspaceEmptyState()
                .pageColumn(maxWidth: BellLayout.toolboxWidth)
            } else if matching.isEmpty {
                ContentUnavailableView.search(text: query)
                    .workspaceEmptyState()
                    .pageColumn(maxWidth: BellLayout.toolboxWidth)
            } else {
                // Fills the pane, so the room beside a wide window scrolls too.
                ScrollView {
                    CardColumns {
                        ForEach(matching) { entry in
                            SecretRow(entry: entry, revealed: revealed.contains(entry.id),
                                      toggleReveal: { toggleReveal(entry) },
                                      copy: { copy($0, label: $1) },
                                      edit: { vault.touch(); editing = entry },
                                      delete: { vault.touch(); deleting = entry })
                        }
                    }
                    .workspaceColumn(maxWidth: BellLayout.toolboxWidth)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField("搜索", text: $query).textFieldStyle(.plain)
            if !query.isEmpty {
                Button("清除搜索", systemImage: "xmark.circle.fill") { query = "" }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
            }
        }
        .padding(8)
        .background(BellLayout.controlFill, in: RoundedRectangle(cornerRadius: BellLayout.controlRadius))
        .frame(maxWidth: 320)
        .help("按名称、变量名、提供方或标签搜索")
        .onChange(of: query) { _, _ in vault.touch() }
    }

    // MARK: - Actions

    private func newEntry() {
        vault.touch()
        editing = SecretEntry(name: "", envName: "", value: "")
    }

    private func toggleReveal(_ entry: SecretEntry) {
        vault.touch()
        if revealed.contains(entry.id) { revealed.remove(entry.id) } else { revealed.insert(entry.id) }
    }

    private func copy(_ text: String, label: String) {
        vault.touch()
        SecretClipboard.copy(text)
        let message = "已复制\(label)，60 秒后从剪贴板清除"
        show(message)
        // A passing note: gone after a moment, unless something else was said since.
        Task {
            try? await Task.sleep(for: .seconds(4))
            if status == message { status = nil }
        }
    }

    private func remove(_ entry: SecretEntry) {
        do {
            try vault.remove([entry.id])
            show("已删除「\(entry.name)」")
        } catch {
            problem = error.localizedDescription
        }
    }

    private func show(_ message: String) {
        problem = nil
        status = message
    }

    private func chooseImportFile() {
        guard vault.state == .unlocked else { return }
        vault.touch()
        let picker = NSOpenPanel()
        picker.title = "选择要导入的配置文件"
        picker.prompt = "读取"
        picker.message = "支持 .env、shell 配置、JSON、TOML、YAML，以及导出的 .\(VaultArchive.fileExtension) 加密备份"
        picker.canChooseFiles = true
        picker.canChooseDirectories = false
        picker.allowsMultipleSelection = false
        // .env and ~/.zshrc are hidden files.
        picker.showsHiddenFiles = true
        presentOpenPanel(picker) { urls in
            if let url = urls.first { read(url) }
        }
    }

    private func read(_ url: URL) {
        vault.touch()
        problem = nil
        status = nil
        do {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= 1_000_000 else { problem = "文件超过 1 MB，不像配置文件"; return }
            let data = try Data(contentsOf: url)
            if VaultArchive.isArchive(data) {
                archiveToOpen = SecretArchiveRequest(fileName: url.lastPathComponent, data: data)
                return
            }
            let request = SecretImportRequest(fileName: url.lastPathComponent,
                                              candidates: SecretImportParser.parse(String(decoding: data, as: UTF8.self)),
                                              vault: vault)
            if request.rows.isEmpty {
                status = "「\(url.lastPathComponent)」里没有找到像密钥的内容"
            } else {
                importing = request
            }
        } catch {
            problem = "无法读取「\(url.lastPathComponent)」：\(error.localizedDescription)"
        }
    }

    private func savePendingExport() {
        guard let file = pendingExport else { return }
        pendingExport = nil
        let picker = NSSavePanel()
        picker.nameFieldStringValue = file.name
        picker.canCreateDirectories = true
        picker.message = file.isPlainText
            ? "明文文件不受钥匙串保护，用完请删除，不要提交到代码仓库"
            : "导入时需要输入刚才设置的密码"
        presentSavePanel(picker) { url in
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            do {
                try file.data.write(to: url, options: .atomic)
                // Only the owner may read it, as ssh keys are kept.
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
                show("已导出到「\(url.lastPathComponent)」")
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch {
                problem = "无法写入文件，请确认目标位置可写"
            }
        }
    }
}

private struct SecretRow: View {
    let entry: SecretEntry
    let revealed: Bool
    let toggleReveal: () -> Void
    let copy: (_ text: String, _ label: String) -> Void
    let edit: () -> Void
    let delete: () -> Void

    private var detail: String {
        ([SecretProvider.find(entry.provider)?.name, entry.envName].compactMap { $0 }).joined(separator: " · ")
    }

    private var meta: String {
        ([entry.baseURL].compactMap { $0 } + entry.tags.map { "#\($0)" } + [entry.note])
            .filter { !$0.isEmpty }
            .joined(separator: "  ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.name).font(.rowTitle).lineLimit(1)
                    Text(detail).font(.rowMeta).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                Menu {
                    Button("复制 export 命令", systemImage: "terminal") {
                        copy(DotenvExport.exportLine(for: entry), " export 命令")
                    }
                    Button("复制变量名", systemImage: "textformat") { copy(entry.envName, "变量名") }
                    Divider()
                    Button("编辑…", systemImage: "pencil", action: edit)
                    Button("删除…", systemImage: "trash", role: .destructive, action: delete)
                } label: {
                    Image(systemName: "ellipsis")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("「\(entry.name)」的更多操作")
            }
            HStack(spacing: 4) {
                // The key's own shape is what the card shows: prefix, then the last four.
                Text(revealed ? entry.value : entry.masked)
                    .font(.toolCode)
                    .lineLimit(revealed ? nil : 1)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(BellLayout.insetFill, in: RoundedRectangle(cornerRadius: BellLayout.controlRadius))
                    .accessibilityLabel(revealed ? "值：\(entry.value)" : "值已隐藏")
                Button(revealed ? "隐藏" : "显示", systemImage: revealed ? "eye.slash" : "eye", action: toggleReveal)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .frame(width: BellLayout.inlineControlSize, height: BellLayout.inlineControlSize)
                    .help(revealed ? "隐藏" : "显示明文")
                Button("复制", systemImage: "doc.on.doc") { copy(entry.value, "「\(entry.name)」") }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .frame(width: BellLayout.inlineControlSize, height: BellLayout.inlineControlSize)
                    .help("复制值")
            }
            if !meta.isEmpty {
                Text(meta).font(.rowMeta).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .toolCard()
    }
}
