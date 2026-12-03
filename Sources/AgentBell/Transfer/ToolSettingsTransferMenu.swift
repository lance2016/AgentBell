import AppKit
import BellCore
import SwiftUI
import UniformTypeIdentifiers

struct ToolSettingsTransferMenu: View {
    let project: String?
    let compact: Bool

    @Environment(\.presentTaskOpenPanel) private var openPanel
    @Environment(\.presentToolSavePanel) private var savePanel
    @State private var exporting = false
    @State private var document: ToolSettingsDocument?
    @State private var filename = ""
    @State private var message: String?
    private enum ImportRequest {
        case tools(ToolSettingsArchive, project: String?, replacesToolbox: Bool)
        case team(QuickLinkCatalogArchive, replacesCatalog: Bool)

        var confirmTitle: String {
            switch self {
            case .tools(_, _, let replaces): replaces ? "导入并替换日志配置" : "确认导入"
            case .team(_, let replaces): replaces ? "替换团队目录" : "导入团队目录"
            }
        }
    }
    @State private var pendingImport: ImportRequest?

    private let links = QuickLinksWindow.shared.store
    private let team = QuickLinksWindow.shared.catalogStore
    private let commands = CommandTemplateStore.shared
    private let toolbox = ToolboxConfigStore.shared

    var body: some View {
        Menu {
            Button("从 JSON 导入…", systemImage: "square.and.arrow.down") {
                chooseImport()
            }
            if let catalog = team.catalog, catalog.entryCount > 0 {
                Button("导出团队快捷链接目录…", systemImage: "person.2") {
                    exportTeam(catalog)
                }
            }
            Divider()
            let archive = exportArchive
            Button("导出\(scopeName(project))配置…", systemImage: "square.and.arrow.up") {
                export(archive, as: "\(AppBrand.displayName) \(scopeName(project))工具配置")
            }
            .disabled(archive.isEmpty)
            Menu("按类别导出") {
                Button("个人快捷链接…") {
                    if let links = archive.links { export(links, as: "\(AppBrand.displayName) 快捷链接") }
                }
                .disabled(archive.links == nil)
                Button("常用命令…") {
                    if let commands = archive.commands { export(commands, as: "\(AppBrand.displayName) 常用命令") }
                }
                .disabled(archive.commands == nil)
                Button("会话日志配置…") {
                    if let toolbox = archive.toolbox { export(toolbox, as: "\(AppBrand.displayName) 工具箱配置") }
                }
                .disabled(archive.toolbox == nil)
            }
            .disabled(archive.isEmpty)
        } label: {
            if compact {
                Image(systemName: "arrow.up.arrow.down")
            } else {
                Label("导入／导出", systemImage: "arrow.up.arrow.down")
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .accessibilityLabel("导入／导出")
        .help("导入／导出：\(scopeName(project))")
        .fileExporter(isPresented: $exporting, document: document, contentType: .json,
                      defaultFilename: filename) { result in
            if case .failure = result { message = "无法导出文件，请确认目标位置可写。" }
        }
        .alert("确认导入", isPresented: Binding(
            get: { pendingImport != nil },
            set: { if !$0 { pendingImport = nil } }
        ), presenting: pendingImport) { request in
            Button(request.confirmTitle) { apply(request) }
            Button("取消", role: .cancel) {}
        } message: { request in
            Text(preview(request))
        }
        .alert("导入／导出", isPresented: Binding(
            get: { message != nil },
            set: { if !$0 { message = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(message ?? "")
        }
    }

    private var exportArchive: ToolSettingsArchive {
        let visibleLinks = links.links.filter { $0.project == project }
        let visibleCommands = commands.templates.filter { $0.project == project }
        return ToolSettingsArchive(
            links: visibleLinks.isEmpty ? nil : TemplateArchive(items: visibleLinks),
            commands: visibleCommands.isEmpty ? nil : TemplateArchive(items: visibleCommands),
            toolbox: project == nil ? toolbox.config : nil
        )
    }

    private func chooseImport() {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.json]
        picker.canChooseDirectories = false
        picker.allowsMultipleSelection = false
        picker.prompt = "导入"
        let scope = project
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
            let limit = ToolSettingsDocument.maximumSize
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

    private func scopeName(_ project: String?) -> String {
        project.map { "项目「\(($0 as NSString).lastPathComponent)」" } ?? "通用"
    }

    private func preview(_ request: ImportRequest) -> String {
        guard case let .tools(archive, project, replacesToolbox) = request else {
            if case let .team(archive, replaces) = request {
                let catalog = archive.catalog
                let impact = replaces ? "将替换当前显示的团队目录。" : "将显示在「快捷链接」的团队目录中。"
                return "「\(catalog.title)」：\(catalog.groups.count) 组，\(catalog.entryCount) 条链接。\(impact)个人链接不受影响。"
            }
            return ""
        }
        var lines: [String] = []
        if let links = archive.links { lines.append("快捷链接 \(links.count) 条") }
        if let commands = archive.commands { lines.append("常用命令 \(commands.count) 条") }
        var description = lines.isEmpty ? [] : [lines.joined(separator: "、") + "将合并到\(scopeName(project))，重复条目会跳过。"]
        if archive.toolbox != nil {
            description.append(replacesToolbox ? "会话日志配置是通用设置，将替换现有配置。" : "会话日志配置会应用到通用工具箱。")
        }
        return description.joined(separator: "\n\n")
    }

    private func apply(_ request: ImportRequest) {
        guard case let .tools(archive, project, _) = request else {
            if case let .team(archive, _) = request {
                do {
                    try team.install(archive)
                    message = "已导入团队目录，共 \(archive.catalog.entryCount) 条链接。"
                } catch {
                    message = "无法保存团队目录，现有目录未修改。"
                }
            }
            return
        }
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

    private func exportTeam(_ catalog: QuickLinkCatalog) {
        do {
            let data = try ToolSettingsArchive.jsonData(for: QuickLinkCatalogArchive(catalog: catalog))
            guard data.count <= ToolSettingsDocument.maximumSize else { throw TemplateArchiveError.tooLarge }
            let picker = NSSavePanel()
            picker.allowedContentTypes = [.json]
            picker.nameFieldStringValue = "CodeMarten 团队快捷链接.json"
            picker.canCreateDirectories = true
            picker.message = "将导出 \(catalog.groups.count) 组、\(catalog.entryCount) 条团队链接，包含内部地址。请仅分享给有权限的团队成员。不会包含个人链接。"
            savePanel(picker) { url in
                do {
                    try data.write(to: url, options: .atomic)
                    message = "已导出 \(catalog.entryCount) 条团队链接。"
                } catch {
                    message = "无法导出团队目录，请确认目标位置可写。"
                }
            }
        } catch {
            message = error.localizedDescription
        }
    }

    private func export(_ value: some Encodable, as filename: String) {
        do {
            let data = try ToolSettingsArchive.jsonData(for: value)
            guard data.count <= ToolSettingsDocument.maximumSize else { throw TemplateArchiveError.tooLarge }
            document = ToolSettingsDocument(data: data)
            self.filename = filename
            exporting = true
        } catch let error as TemplateArchiveError {
            message = error.localizedDescription
        } catch {
            message = "无法生成导出文件。"
        }
    }
}

private struct ToolSettingsDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.json]
    static let maximumSize = 64 * 1024 * 1024
    let data: Data

    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let content = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        data = content
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

extension EnvironmentValues {
    @Entry var presentToolSavePanel: @MainActor (NSSavePanel, @escaping @MainActor (URL) -> Void) -> Void = { panel, complete in
        panel.begin { response in
            if response == .OK, let url = panel.url { complete(url) }
        }
    }
}
