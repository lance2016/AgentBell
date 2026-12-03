import BellCore
import SwiftUI
import UniformTypeIdentifiers

struct ToolSettingsTransferMenu: View {
    let project: String?
    let compact: Bool

    @State private var importing = false
    @State private var exporting = false
    @State private var document: ToolSettingsDocument?
    @State private var filename = ""
    @State private var message: String?
    @State private var pendingReplacement: ToolSettingsArchive?

    private let links = QuickLinksWindow.shared.store
    private let commands = CommandTemplateStore.shared
    private let toolbox = ToolboxConfigStore.shared

    var body: some View {
        Menu {
            Button("从 JSON 导入…", systemImage: "square.and.arrow.down") { importing = true }
            Divider()
            let archive = exportArchive
            Button("导出整套工具配置…", systemImage: "square.and.arrow.up") {
                export(archive, as: "\(AppBrand.displayName) 工具配置")
            }
            .disabled(archive.isEmpty)
            Menu("按类别导出") {
                Button("快捷链接…") {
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
        .help(project == nil ? "导入／导出通用工具配置" : "导入／导出通用和当前项目的工具配置")
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json], onCompletion: load)
        .fileExporter(isPresented: $exporting, document: document, contentType: .json,
                      defaultFilename: filename) { result in
            if case .failure = result { message = "无法导出文件，请确认目标位置可写。" }
        }
        .alert("替换会话日志配置？", isPresented: Binding(
            get: { pendingReplacement != nil },
            set: { if !$0 { pendingReplacement = nil } }
        ), presenting: pendingReplacement) { archive in
            Button("替换并导入") { apply(archive) }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("文件中的会话日志环境会替换当前配置。快捷链接和常用命令会合并，重复条目会跳过。")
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
        let visibleLinks = links.links.filter { $0.project == nil || $0.project == project }
        let visibleCommands = commands.templates.filter { $0.project == nil || $0.project == project }
        return ToolSettingsArchive(
            links: visibleLinks.isEmpty ? nil : TemplateArchive(items: visibleLinks),
            commands: visibleCommands.isEmpty ? nil : TemplateArchive(items: visibleCommands),
            toolbox: toolbox.config
        )
    }

    private func load(_ result: Result<URL, any Error>) {
        do {
            let url = try result.get()
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            let limit = ToolSettingsDocument.maximumSize
            let data = try file.read(upToCount: limit + 1) ?? Data()
            guard data.count <= limit else { throw TemplateArchiveError.tooLarge }
            let archive = try ToolSettingsArchive.read(data)
            if let incoming = archive.toolbox, let existing = toolbox.config, incoming != existing {
                pendingReplacement = archive
            } else {
                apply(archive)
            }
        } catch let error as LocalizedError where error.errorDescription != nil {
            message = error.errorDescription
        } catch is DecodingError {
            message = "无法识别文件内容，请选择 \(AppBrand.displayName) 导出的 JSON。"
        } catch {
            message = "无法读取文件，请确认文件可访问。"
        }
    }

    private func apply(_ archive: ToolSettingsArchive) {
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
