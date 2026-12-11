import AppKit
import BellCore
import BellUI
import CommandsFeature
import QuickLinksFeature
import SwiftUI
import ToolboxFeature
import UniformTypeIdentifiers

extension ToolSettingsArchive {
    /// What 导出 writes for one scope: the kinds picked and not empty. The session log
    /// settings are general, so a project's export never carries them.
    static func selection(links: [QuickLink], commands: [CommandTemplate], toolbox: ToolboxConfig?,
                          project: String?, includeLinks: Bool, includeCommands: Bool,
                          includeToolbox: Bool) -> ToolSettingsArchive {
        let scopedLinks = links.filter { $0.project == project }
        let scopedCommands = commands.filter { $0.project == project }
        return ToolSettingsArchive(
            links: includeLinks && !scopedLinks.isEmpty ? TemplateArchive(items: scopedLinks) : nil,
            commands: includeCommands && !scopedCommands.isEmpty ? TemplateArchive(items: scopedCommands) : nil,
            toolbox: includeToolbox && project == nil ? toolbox : nil
        )
    }
}

/// Settings › 导入与导出: the one place tool settings go to and come from files. It used
/// to be a menu on every tool page, which read as if each page had its own.
struct ToolSettingsTransferPane: View {
    @Environment(\.presentOpenPanel) private var openPanel
    @Environment(\.presentSavePanel) private var savePanel
    @State private var exportScope: String?
    @State private var includeLinks = true
    @State private var includeCommands = true
    @State private var includeToolbox = true
    @State private var importScope: String?
    /// The scope a tool page asked to import into, offered even while it holds nothing.
    @State private var requestedScope: String?
    @State private var message: String?
    @State private var pendingImport: ImportRequest?

    private static let maximumSize = 64 * 1024 * 1024

    private enum ImportRequest {
        case tools(ToolSettingsArchive, project: String?, replacesToolbox: Bool)
        case team(QuickLinkCatalogArchive, replacesCatalog: Bool)

        var title: String {
            switch self {
            case .tools(_, _, let replaces): replaces ? "导入并替换日志配置？" : "导入工具配置？"
            case .team(_, let replaces): replaces ? "替换团队目录？" : "导入团队目录？"
            }
        }

        /// Overwrites what is there now, not only adds to it.
        var replaces: Bool {
            switch self {
            case .tools(_, _, let replaces), .team(_, let replaces): replaces
            }
        }
    }

    private let links = QuickLinksWindow.shared.store
    private let team = QuickLinksWindow.shared.catalogStore
    private let commands = CommandTemplateStore.shared
    private let toolbox = ToolboxConfigStore.shared
    private let request = TransferImportRequest.shared

    /// The projects that hold links or commands, by folder name.
    private var projects: [String] {
        Set(links.links.compactMap(\.project) + commands.templates.compactMap(\.project) + [requestedScope].compactMap { $0 })
            .sorted { scopeName($0).localizedStandardCompare(scopeName($1)) == .orderedAscending }
    }

    private var linkCount: Int { links.links.filter { $0.project == exportScope }.count }
    private var commandCount: Int { commands.templates.filter { $0.project == exportScope }.count }

    private var exportArchive: ToolSettingsArchive {
        .selection(links: links.links, commands: commands.templates, toolbox: toolbox.config,
                   project: exportScope, includeLinks: includeLinks, includeCommands: includeCommands,
                   includeToolbox: includeToolbox)
    }

    var body: some View {
        Form {
            Section { SettingsPaneHeader(.transfer) }
            Section {
                scopePicker("范围", selection: $exportScope)
                Toggle(isOn: $includeLinks) {
                    Text("快捷链接")
                    Text(count(linkCount, empty: "这个范围里没有个人链接"))
                }
                .disabled(linkCount == 0)
                Toggle(isOn: $includeCommands) {
                    Text("常用命令")
                    Text(count(commandCount, empty: "这个范围里没有命令"))
                }
                .disabled(commandCount == 0)
                Toggle(isOn: $includeToolbox) {
                    Text("会话日志配置")
                    Text(exportScope != nil ? "只在「通用」范围导出" : toolbox.config == nil ? "还没有配置" : "工具箱里查日志用的环境")
                }
                .disabled(exportScope != nil || toolbox.config == nil)
                LabeledContent {
                    Button("导出…") { exportTools() }
                        .disabled(exportArchive.isEmpty)
                } label: {
                    Text("导出所选")
                    Text(exportArchive.isEmpty ? "先勾选至少一项有内容的类型" : "存成一个 JSON 文件")
                }
            } header: {
                Text("导出")
            } footer: {
                Text("文件里不带本机的项目路径，可以直接发给同事")
            }

            Section {
                scopePicker("导入到", selection: $importScope)
                LabeledContent {
                    Button("选择文件…") { chooseImport(into: importScope) }
                } label: {
                    Text("从文件导入")
                    Text("链接和命令合并到所选范围，重复的会跳过。会话日志配置总是用于通用")
                }
            } header: {
                Text("导入")
            } footer: {
                Text("也能导入同事发来的团队快捷链接目录。导入前会先列出文件里有什么")
            }

            if let catalog = team.catalog, catalog.entryCount > 0 {
                Section {
                    LabeledContent {
                        Button("导出…") { exportTeam(catalog) }
                    } label: {
                        Text(catalog.title)
                        Text("\(catalog.groups.count) 组、\(catalog.entryCount) 条链接")
                    }
                } header: {
                    Text("团队快捷链接目录")
                } footer: {
                    Text("目录里有内部地址，只发给有权限的同事")
                }
            }

            Section {
                Label {
                    Text("密钥不在这里导入导出。到工作台的「密钥」页操作，导出前需要验证身份")
                } icon: {
                    Image(systemName: "key")
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }
        }
        // A tool page's 从文件导入…, whether the pane was open already or opens for it.
        .task(id: request.pending?.id) {
            guard let pending = request.take() else { return }
            requestedScope = pending.scope
            importScope = pending.scope
            chooseImport(into: pending.scope)
        }
        .onChange(of: projects) { _, projects in
            if let scope = exportScope, !projects.contains(scope) { exportScope = nil }
            if let scope = importScope, !projects.contains(scope) { importScope = nil }
        }
        .alert(pendingImport?.title ?? "导入工具配置？", isPresented: Binding(
            get: { pendingImport != nil },
            set: { if !$0 { pendingImport = nil } }
        ), presenting: pendingImport) { request in
            // Replacing is not the default: Return cancels it.
            if request.replaces {
                Button("替换", role: .destructive) { apply(request) }
                Button("取消", role: .cancel) {}
                    .keyboardShortcut(.defaultAction)
            } else {
                Button("导入") { apply(request) }
                Button("取消", role: .cancel) {}
            }
        } message: { request in
            Text(preview(request))
        }
        .alert("导入与导出", isPresented: Binding(
            get: { message != nil },
            set: { if !$0 { message = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(message ?? "")
        }
    }

    private func scopePicker(_ title: String, selection: Binding<String?>) -> some View {
        Picker(title, selection: selection) {
            Text("通用").tag(String?.none)
            ForEach(projects, id: \.self) { root in
                Text("项目 · \(scopeName(root))").tag(Optional(root))
            }
        }
    }

    private func count(_ count: Int, empty: String) -> String {
        count == 0 ? empty : "\(count) 条"
    }

    private func scopeName(_ project: String?) -> String {
        project.map { ($0 as NSString).lastPathComponent } ?? "通用"
    }

    // MARK: - Import

    private func chooseImport(into scope: String?) {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.json]
        picker.canChooseDirectories = false
        picker.allowsMultipleSelection = false
        picker.prompt = "导入"
        openPanel(picker) { urls in
            if let url = urls.first { load(url, project: scope) }
        }
    }

    private func load(_ url: URL, project: String?) {
        do {
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            let limit = Self.maximumSize
            let data = try file.read(upToCount: limit + 1) ?? Data()
            guard data.count <= limit else { throw TemplateArchiveError.tooLarge }
            if let archive = try QuickLinkCatalogArchive.readIfCatalog(data) {
                pendingImport = .team(archive, replacesCatalog: team.catalog.map { $0 != archive.catalog } ?? false)
                return
            }
            let archive = try ToolSettingsArchive.read(data)
            let replaces = archive.toolbox.map { incoming in
                toolbox.config.map { $0 != incoming } ?? false
            } ?? false
            pendingImport = .tools(archive, project: project, replacesToolbox: replaces)
        } catch let error as LocalizedError where error.errorDescription != nil {
            message = error.errorDescription
        } catch is DecodingError {
            message = "无法识别文件内容，请选择 \(AppBrand.displayName) 导出的 JSON。"
        } catch {
            message = "无法读取文件，请确认文件可访问。"
        }
    }

    private func preview(_ request: ImportRequest) -> String {
        switch request {
        case let .team(archive, replaces):
            let catalog = archive.catalog
            let impact = replaces ? "将替换当前显示的团队目录。" : "将显示在「快捷链接」的团队目录中。"
            return "「\(catalog.title)」：\(catalog.groups.count) 组，\(catalog.entryCount) 条链接。\(impact)个人链接不受影响。"
        case let .tools(archive, project, replacesToolbox):
            var lines: [String] = []
            if let links = archive.links { lines.append("快捷链接 \(links.count) 条") }
            if let commands = archive.commands { lines.append("常用命令 \(commands.count) 条") }
            let target = project.map { "项目「\(scopeName($0))」" } ?? "通用"
            var description = lines.isEmpty ? [] : [lines.joined(separator: "、") + "将合并到\(target)，重复条目会跳过。"]
            if archive.toolbox != nil {
                description.append(replacesToolbox ? "会话日志配置是通用设置，将替换现有配置。" : "会话日志配置会应用到通用工具箱。")
            }
            return description.joined(separator: "\n\n")
        }
    }

    private func apply(_ request: ImportRequest) {
        switch request {
        case let .team(archive, _):
            do {
                try team.install(archive)
                message = "已导入团队目录，共 \(archive.catalog.entryCount) 条链接。"
            } catch {
                message = "无法保存团队目录，现有目录未修改。"
            }
        case let .tools(archive, project, _):
            var results: [String] = []
            var section = "快捷链接"
            do {
                if let incoming = archive.links {
                    let result = try links.importArchive(incoming, project: project)
                    results.append("快捷链接  \(result.message)")
                }
                section = "常用命令"
                if let incoming = archive.commands {
                    let result = try commands.importArchive(incoming, project: project)
                    results.append("常用命令  \(result.message)")
                }
                section = "会话日志"
                if let incoming = archive.toolbox {
                    let result = try incoming == toolbox.config ? "已使用这份配置" : toolbox.importConfig(incoming)
                    results.append("会话日志  \(result)")
                }
            } catch let error as LocalizedError where error.errorDescription != nil {
                results.append("\(section)导入失败。\(error.localizedDescription)")
            } catch {
                results.append("\(section)导入失败。无法保存配置。")
            }
            message = results.joined(separator: "\n\n")
        }
    }

    // MARK: - Export

    private func exportTools() {
        let scope = exportScope.map { "项目「\(scopeName($0))」" } ?? "通用"
        export(exportArchive, as: "\(AppBrand.displayName) \(scope)工具配置")
    }

    private func exportTeam(_ catalog: QuickLinkCatalog) {
        export(QuickLinkCatalogArchive(catalog: catalog), as: "\(AppBrand.displayName) 团队快捷链接",
               detail: "将导出 \(catalog.groups.count) 组、\(catalog.entryCount) 条团队链接，包含内部地址。请仅分享给有权限的团队成员。")
    }

    private func export(_ value: some Encodable, as filename: String, detail: String? = nil) {
        do {
            let data = try ArchiveJSON.data(for: value)
            guard data.count <= Self.maximumSize else { throw TemplateArchiveError.tooLarge }
            let picker = NSSavePanel()
            picker.allowedContentTypes = [.json]
            picker.nameFieldStringValue = "\(filename).json"
            picker.canCreateDirectories = true
            if let detail { picker.message = detail }
            savePanel(picker) { url in
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                do {
                    try data.write(to: url, options: .atomic)
                    // Shown in Finder, as the exported log is.
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } catch {
                    message = "无法导出文件，请确认目标位置可写。"
                }
            }
        } catch let error as TemplateArchiveError {
            message = error.localizedDescription
        } catch {
            message = "无法生成导出文件。"
        }
    }
}
