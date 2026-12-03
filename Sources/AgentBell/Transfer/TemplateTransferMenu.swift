import SwiftUI
import UniformTypeIdentifiers

struct TemplateTransferMenu<Item: TemplateTransferItem>: View {
    let filename: String
    let visibleItems: [Item]
    let importItems: (TemplateArchive<Item>) throws -> TemplateImportResult

    @State private var importing = false
    @State private var exporting = false
    @State private var document: TemplateArchiveDocument?
    @State private var message: String?

    var body: some View {
        Menu {
            Button("从 JSON 导入…", systemImage: "square.and.arrow.down") { importing = true }
            Button("导出当前列表…", systemImage: "square.and.arrow.up", action: export)
                .disabled(visibleItems.isEmpty)
        } label: {
            Label("导入／导出", systemImage: "arrow.up.arrow.down")
        }
        .fixedSize()
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json], onCompletion: load)
        .fileExporter(isPresented: $exporting, document: document, contentType: .json,
                      defaultFilename: filename) { result in
            if case .failure = result { message = "无法导出文件，请确认目标位置可写。" }
        }
        .alert("导入／导出", isPresented: Binding(
            get: { message != nil },
            set: { if !$0 { message = nil } }
        )) {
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
            message = try importItems(TemplateArchive<Item>.decode(data)).message
        } catch let error as TemplateArchiveError {
            message = error.localizedDescription
        } catch is DecodingError {
            message = "无法识别文件内容，请选择 AgentBell 导出的 JSON。"
        } catch {
            message = "无法读取文件，请确认文件可访问。"
        }
    }

    private func export() {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            let data = try encoder.encode(TemplateArchive(items: visibleItems))
            guard data.count <= TemplateArchiveDocument.maximumSize else {
                message = "当前列表超过 64 MB，无法导出。"
                return
            }
            document = TemplateArchiveDocument(data: data)
            exporting = true
        } catch {
            message = "无法生成导出文件。"
        }
    }
}

/// A JSON file to save, shared with the toolbox settings' export.
struct TemplateArchiveDocument: FileDocument {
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
