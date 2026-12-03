import Foundation

struct QuickLinkCatalog: Decodable {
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

    struct Entry: Decodable, Identifiable {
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

    struct Group: Decodable {
        let title: String
        let entries: [Entry]
    }

    let title: String
    let portal: String
    let groups: [Group]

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
