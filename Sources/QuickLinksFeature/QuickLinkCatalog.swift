import BellCore
import Foundation
import Observation

public struct QuickLinkCatalog: Codable, Equatable {
    enum Environment: String, CaseIterable, Identifiable {
        case dev, test, pre, prod

        var id: Self { self }

        var title: String {
            switch self {
            case .dev: "开发"
            case .test: "测试"
            case .pre: "预发布"
            case .prod: "正式"
            }
        }
    }

    struct Destination: Equatable {
        let url: URL
        /// nil means this entry doesn't change with the environment picker.
        let environment: Environment?
    }

    struct Entry: Codable, Equatable, Identifiable {
        let name: String
        let description: String?
        let symbol: String
        let urls: [String: String]

        var id: String { name }

        func url(in environment: Environment) -> URL? {
            destination(in: environment)?.url
        }

        func destination(in environment: Environment) -> Destination? {
            if let scoped = urls[environment.rawValue] {
                return QuickLink.Destination(address: scoped).url.map { Destination(url: $0, environment: environment) }
            }
            return urls["general"].flatMap { QuickLink.Destination(address: $0).url }
                .map { Destination(url: $0, environment: nil) }
        }

        func matches(_ query: String, url: URL) -> Bool {
            query.isEmpty || [name, description ?? "", url.host ?? ""].contains {
                $0.localizedStandardContains(query)
            }
        }
    }

    public struct Group: Codable, Equatable {
        let title: String
        let entries: [Entry]
    }

    public let title: String
    let portal: String
    public let groups: [Group]

    var portalURL: URL? { QuickLink.Destination(address: portal).url }

    /// A local build can seed the catalog. Keep a copy with the user's other
    /// AgentBell data so it stays available after a normal app update.
    static func load(bundle: Bundle = .main, directory: URL = .applicationSupportDirectory.appending(path: "AgentBell")) -> Self? {
        let file = directory.appending(path: "Quick Link Catalog.json")
        let saved = try? Data(contentsOf: file)
        let decoder = JSONDecoder()
        if let resource = bundle.url(forResource: "QuickLinkCatalog", withExtension: "json"),
           let data = try? Data(contentsOf: resource),
           let catalog = try? decoder.decode(Self.self, from: data) {
            if data != saved {
                try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try? data.write(to: file, options: .atomic)
            }
            return catalog
        }
        return saved.flatMap { try? decoder.decode(Self.self, from: $0) }
    }
}

/// Transport catalogs separately from personal links, keeping the directory's full structure.
public struct QuickLinkCatalogArchive: Codable {
    static let kind = "agentbell.quick-link-catalog"
    static let version = 1

    let kind: String
    let version: Int
    public let catalog: QuickLinkCatalog

    public init(catalog: QuickLinkCatalog) {
        kind = Self.kind
        version = Self.version
        self.catalog = catalog
    }

    public static func readIfCatalog(_ data: Data) throws -> Self? {
        struct Header: Decodable {
            let kind: String
            let version: Int?
        }
        let decoder = JSONDecoder()
        guard let header = try? decoder.decode(Header.self, from: data), header.kind == Self.kind else { return nil }
        guard header.version == Self.version else { throw TemplateArchiveError.unsupportedVersion }
        let archive = try decoder.decode(Self.self, from: data)
        guard !archive.catalog.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              archive.catalog.groups.contains(where: { group in
                  group.entries.contains { entry in
                      QuickLinkCatalog.Environment.allCases.contains { entry.url(in: $0) != nil }
                  }
              })
        else { throw TemplateArchiveError.wrongKind }
        return archive
    }
}

extension QuickLinkCatalog {
    public var entryCount: Int { groups.reduce(0) { $0 + $1.entries.count } }
}

/// Shared catalogs are an explicit local override. The built-in copy remains intact
/// and a new app bundle cannot overwrite a catalog installed by the user.
@MainActor @Observable
public final class QuickLinkCatalogStore {
    public private(set) var catalog: QuickLinkCatalog?
    private let directory: URL

    init(bundle: Bundle = .main, directory: URL = .applicationSupportDirectory.appending(path: "AgentBell")) {
        self.directory = directory
        let builtIn = QuickLinkCatalog.load(bundle: bundle, directory: directory)
        let imported = (try? Data(contentsOf: directory.appending(path: "Imported Quick Link Catalog.json")))
            .flatMap { try? QuickLinkCatalogArchive.readIfCatalog($0) }
        catalog = imported?.catalog ?? builtIn
    }

    public func install(_ archive: QuickLinkCatalogArchive) throws {
        let data = try ArchiveJSON.data(for: archive)
        guard try QuickLinkCatalogArchive.readIfCatalog(data) != nil else { throw TemplateArchiveError.wrongKind }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: directory.appending(path: "Imported Quick Link Catalog.json"), options: .atomic)
        catalog = archive.catalog
    }
}
