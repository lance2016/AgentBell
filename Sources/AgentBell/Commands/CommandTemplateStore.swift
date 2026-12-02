import BellCore
import Foundation
import Observation

extension CommandTemplate: TemplateTransferItem {
    static let archiveKind = "agentbell.command-templates"

    func duplicates(_ other: Self) -> Bool {
        var comparable = other
        comparable.id = id
        return self == comparable
    }
}

@MainActor
@Observable
final class CommandTemplateStore {
    static let shared = CommandTemplateStore()
    private(set) var templates: [CommandTemplate] = []
    private(set) var error: String?
    @ObservationIgnored private let file: URL
    @ObservationIgnored private var unreadable = false

    init(
        file: URL = .applicationSupportDirectory.appending(path: "AgentBell/Command Templates.json"),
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

    func importArchive(_ archive: TemplateArchive<CommandTemplate>, project: String?) throws -> TemplateImportResult {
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
