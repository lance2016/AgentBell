import BellCore
import Foundation

/// A portable bundle of the same configurations that older versions exported individually.
struct ToolSettingsArchive: Encodable {
    static let kind = "agentbell.tools"
    static let version = 1

    private let kind = Self.kind
    private let version = Self.version
    var links: TemplateArchive<QuickLink>?
    var commands: TemplateArchive<CommandTemplate>?
    var toolbox: ToolboxConfig?

    var isEmpty: Bool { links == nil && commands == nil && toolbox == nil }

    static func read(_ data: Data) throws -> Self {
        let header = try JSONDecoder().decode(Header.self, from: data)
        switch header.kind {
        case Self.kind:
            guard header.version == Self.version else { throw TemplateArchiveError.unsupportedVersion }
            guard let fields = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw TemplateArchiveError.wrongKind
            }
            let archive = try ToolSettingsArchive(
                links: field("links", in: fields).map(TemplateArchive<QuickLink>.decode),
                commands: field("commands", in: fields).map(TemplateArchive<CommandTemplate>.decode),
                toolbox: field("toolbox", in: fields).map(ToolboxConfig.decode)
            )
            guard !archive.isEmpty else { throw TemplateArchiveError.wrongKind }
            try archive.links?.validateItems()
            try archive.commands?.validateItems()
            return archive
        case QuickLink.archiveKind:
            return try ToolSettingsArchive(links: TemplateArchive<QuickLink>.decode(data))
        case CommandTemplate.archiveKind:
            return try ToolSettingsArchive(commands: TemplateArchive<CommandTemplate>.decode(data))
        case ToolboxConfig.kind, nil:
            return try ToolSettingsArchive(toolbox: ToolboxConfig.decode(data))
        default:
            throw TemplateArchiveError.wrongKind
        }
    }

    static func jsonData(for value: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    private static func field(_ key: String, in fields: [String: Any]) throws -> Data? {
        try fields[key].map { try JSONSerialization.data(withJSONObject: $0, options: .fragmentsAllowed) }
    }

    private struct Header: Decodable {
        let kind: String?
        let version: Int?
    }
}
