import BellCore
import Foundation
import Observation

@MainActor
@Observable
public final class CommandTemplateStore {
    public static let shared = CommandTemplateStore()
    public private(set) var templates: [CommandTemplate] = []
    /// What was typed into each template's variables: kept while the app runs, so leaving
    /// the page and coming back finds it, and never written to the file.
    @ObservationIgnored var typedValues: [CommandTemplate.ID: [String: String]] = [:]
    private(set) var error: String?
    @ObservationIgnored let file: URL
    /// The saved file could not be read; nothing is written over it until it is reset.
    private(set) var unreadable = false

    init(
        file: URL = .applicationSupportDirectory.appending(path: "LUMO/Command Templates.json"),
        presets: URL? = Bundle.main.url(forResource: "CommandTemplates", withExtension: "json")
    ) {
        self.file = file
        do {
            templates = try read(file)
        } catch CocoaError.fileReadNoSuchFile {
            if let presets {
                do {
                    templates = try read(presets)
                    _ = write(templates)
                } catch {
                    self.error = "无法读取预置命令。"
                }
            }
        } catch {
            unreadable = true
            self.error = "无法读取已保存的命令模板。"
        }
    }

    func save(_ template: CommandTemplate) -> Bool {
        guard let template = template.validated else { return false }
        var updated = templates
        if let index = updated.firstIndex(where: { $0.id == template.id }) {
            updated[index] = template
        } else {
            updated.append(template)
        }
        return write(updated)
    }

    func remove(_ id: CommandTemplate.ID) -> Bool {
        write(templates.filter { $0.id != id })
    }

    /// Keeps the unreadable file beside it under a new name, then starts empty.
    func backUpAndReset() {
        guard unreadable else { return }
        guard StoreBackup.moveAside(file) else {
            error = "没能备份读不了的文件，请在访达中手动移走它"
            return
        }
        unreadable = false
        templates = []
        error = nil
    }

    public func importArchive(_ archive: TemplateArchive<CommandTemplate>, project: String?) throws -> TemplateImportResult {
        let merge = try archive.merge(with: templates, project: project)
        if merge.result.added > 0 && !write(merge.items) { throw TemplateArchiveError.cannotSave }
        return merge.result
    }

    private func read(_ url: URL) throws -> [CommandTemplate] {
        try JSONDecoder().decode([CommandTemplate].self, from: Data(contentsOf: url))
    }

    private func write(_ updated: [CommandTemplate]) -> Bool {
        guard !unreadable else { return false }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(updated).write(to: file, options: .atomic)
            templates = updated
            error = nil
            return true
        } catch {
            self.error = "无法保存命令模板。"
            return false
        }
    }
}
