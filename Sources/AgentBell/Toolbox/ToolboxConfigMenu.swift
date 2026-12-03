import BellCore
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// The toolbox settings in use: read once at launch, replaced by an import.
@MainActor @Observable
final class ToolboxConfigStore {
    static let shared = ToolboxConfigStore()

    private(set) var config = ToolboxConfig.load()

    var environments: [WorkerLogPath.Environment] { config?.workerLogs?.environments ?? [] }

    /// Replaces the settings with the file's; the message says what changed.
    func importFile(_ data: Data) throws -> String {
        let imported = try ToolboxConfig.decode(data)
        try imported.save()
        let replaced = config != nil
        config = imported
        let names = imported.workerLogs?.environments.map(\.name).joined(separator: "、") ?? ""
        return (replaced ? "已替换原来的配置" : "已导入配置") + "，环境：\(names)"
    }
}

/// Import and export of the toolbox settings, so a teammate's file is all a fresh install
/// needs. Without settings it is a single import button.
struct ToolboxConfigMenu: View {
    private let store = ToolboxConfigStore.shared
    @State private var importing = false
    @State private var exporting = false
    @State private var document: TemplateArchiveDocument?
    @State private var message: String?

    var body: some View {
        Group {
            if store.config == nil {
                Button("导入配置…", systemImage: "square.and.arrow.down") { importing = true }
                    .buttonStyle(.bordered)
                    .help("导入同事导出的工具箱配置（JSON）")
            } else {
                Menu {
                    Button("从 JSON 导入…", systemImage: "square.and.arrow.down") { importing = true }
                    Button("导出配置…", systemImage: "square.and.arrow.up", action: export)
                } label: {
                    Label("导入／导出", systemImage: "arrow.up.arrow.down")
                }
                .help("导出配置发给同事，或导入一份替换现在的")
            }
        }
        .fixedSize()
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json], onCompletion: load)
        .fileExporter(isPresented: $exporting, document: document, contentType: .json,
                      defaultFilename: "AgentBell 工具箱配置") { result in
            if case .failure = result { message = "无法导出文件，请确认目标位置可写。" }
        }
        .alert("工具箱配置", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("好", role: .cancel) { message = nil }
        } message: {
            Text(message ?? "")
        }
    }

    private func load(_ result: Result<URL, any Error>) {
        do {
            let url = try result.get()
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            let limit = TemplateArchiveDocument.maximumSize
            let data = try file.read(upToCount: limit + 1) ?? Data()
            guard data.count <= limit else { throw TemplateArchiveError.tooLarge }
            message = try store.importFile(data)
        } catch let error as LocalizedError where error.errorDescription != nil {
            message = error.errorDescription
        } catch is DecodingError {
            message = "无法识别文件内容，请选择 AgentBell 导出的工具箱配置。"
        } catch {
            message = "无法读取或保存文件，请确认文件可访问。"
        }
    }

    private func export() {
        do {
            guard let config = store.config else { return }
            document = TemplateArchiveDocument(data: try config.exported())
            exporting = true
        } catch {
            message = "无法生成导出文件。"
        }
    }
}
