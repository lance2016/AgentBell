import Foundation

/// Something a tool page saves that travels in an exported file: quick links, commands.
public protocol TemplateTransferItem: Codable, Identifiable where ID == UUID {
    static var archiveKind: String { get }
    var id: UUID { get set }
    var project: String? { get set }
    var validated: Self? { get }
    func duplicates(_ other: Self) -> Bool
}

public struct TemplateImportResult {
    public let added: Int
    public let skipped: Int
    public let projectItemsMovedToGeneral: Int

    public var message: String {
        var lines = ["已导入 \(added) 条"]
        if skipped > 0 { lines.append("跳过 \(skipped) 条重复内容") }
        if projectItemsMovedToGeneral > 0 {
            lines.append("\(projectItemsMovedToGeneral) 条项目内容已放到通用")
        }
        return lines.joined(separator: "\n")
    }
}

public enum TemplateArchiveError: LocalizedError {
    case wrongKind, unsupportedVersion, invalidItem(Int), cannotSave, tooLarge

    public var errorDescription: String? {
        switch self {
        case .wrongKind: "无法识别这个工具配置文件。"
        case .unsupportedVersion: "这个文件使用了当前版本无法读取的格式。"
        case .invalidItem(let index): "第 \(index) 条内容无效，请检查文件后重试。"
        case .cannotSave: "无法保存导入内容。"
        case .tooLarge: "文件超过 64 MB。"
        }
    }
}

public struct TemplateArchive<Item: TemplateTransferItem>: Codable {
    private struct Entry: Codable {
        let projectScoped: Bool
        let item: Item
    }

    private let version: Int
    private let kind: String
    private let entries: [Entry]

    public init(items: [Item]) {
        version = 1
        kind = Item.archiveKind
        entries = items.map { item in
            var portable = item
            portable.project = nil
            return Entry(projectScoped: item.project != nil, item: portable)
        }
    }

    public static func decode(_ data: Data) throws -> Self {
        let decoder = JSONDecoder()
        let header = try decoder.decode(TemplateArchiveHeader.self, from: data)
        guard header.kind == Item.archiveKind else { throw TemplateArchiveError.wrongKind }
        guard header.version == 1 else { throw TemplateArchiveError.unsupportedVersion }
        return try decoder.decode(Self.self, from: data)
    }

    public var count: Int { entries.count }

    public func validateItems() throws {
        for (index, entry) in entries.enumerated() where entry.item.validated == nil {
            throw TemplateArchiveError.invalidItem(index + 1)
        }
    }

    public func merge(with existing: [Item], project: String?) throws -> (items: [Item], result: TemplateImportResult) {
        var updated = existing
        var ids = Set(existing.map(\.id))
        var skipped = 0
        var moved = 0
        for (index, entry) in entries.enumerated() {
            var item = entry.item
            // The import UI previews the destination; a portable archive must never
            // restore another computer's path or silently bypass the selected scope.
            item.project = project
            guard var valid = item.validated else { throw TemplateArchiveError.invalidItem(index + 1) }
            if updated.contains(where: { $0.duplicates(valid) }) {
                skipped += 1
                continue
            }
            while !ids.insert(valid.id).inserted { valid.id = UUID() }
            updated.append(valid)
            if entry.projectScoped && project == nil { moved += 1 }
        }
        return (updated, TemplateImportResult(added: updated.count - existing.count, skipped: skipped,
                                             projectItemsMovedToGeneral: moved))
    }
}

private struct TemplateArchiveHeader: Decodable {
    let version: Int
    let kind: String
}

/// How every tool settings file is written: indented, keys sorted and slashes left plain,
/// so a file reads and compares well.
public enum ArchiveJSON {
    public static func data(for value: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }
}

extension CommandTemplate: TemplateTransferItem {
    public static let archiveKind = "agentbell.command-templates"

    public func duplicates(_ other: Self) -> Bool {
        var comparable = other
        comparable.id = id
        return self == comparable
    }
}
