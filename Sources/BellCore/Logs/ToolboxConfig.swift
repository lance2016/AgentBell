import Foundation

/// The toolbox's company-specific settings, kept out of the repository. They reach a Mac
/// by import (a file a teammate exported) or bundled in a local build
/// (`build-app.sh --local-toolbox FILE`), and are kept with the user's other AgentBell
/// data so updates from the public release still have them.
public struct ToolboxConfig: Codable, Equatable, Sendable {
    public struct WorkerLogs: Codable, Equatable, Sendable {
        public let environments: [WorkerLogPath.Environment]

        public init(environments: [WorkerLogPath.Environment]) {
            self.environments = environments
        }
    }

    public enum ImportError: LocalizedError, Equatable {
        case wrongKind, unsupportedVersion, noEnvironments, invalidEnvironment(Int), duplicateEnvironment(String)

        public var errorDescription: String? {
            switch self {
            case .wrongKind: "这个文件属于另一个工具，不是工具箱配置。"
            case .unsupportedVersion: "这个文件使用了当前版本无法读取的格式。"
            case .noEnvironments: "文件里没有任何环境。"
            case .invalidEnvironment(let index):
                "第 \(index) 个环境无效：名称只能用字母、数字、_ . -，控制台地址要是带 {path} 的网址。"
            case .duplicateEnvironment(let name): "环境「\(name)」出现了不止一次。"
            }
        }
    }

    public static let kind = "agentbell.toolbox"
    static let version = 1
    static let savedName = "Toolbox.json"
    /// The bundled file last applied, so an import is not undone by the same bundle at launch.
    static let bundledName = "Toolbox.bundled.json"
    static let resourceName = "Toolbox"

    public let workerLogs: WorkerLogs?

    public init(workerLogs: WorkerLogs?) {
        self.workerLogs = workerLogs
    }

    private enum CodingKeys: String, CodingKey { case kind, version, workerLogs }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        workerLogs = try container.decodeIfPresent(WorkerLogs.self, forKey: .workerLogs)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.kind, forKey: .kind)
        try container.encode(Self.version, forKey: .version)
        try container.encodeIfPresent(workerLogs, forKey: .workerLogs)
    }

    /// A file to import or bundle, checked whole. `kind` and `version` may be left out of
    /// a hand-written file; when present they must be this tool's.
    public static func decode(_ data: Data) throws -> Self {
        let header = try JSONDecoder().decode(Header.self, from: data)
        if let kind = header.kind, kind != Self.kind { throw ImportError.wrongKind }
        if let version = header.version, version != Self.version { throw ImportError.unsupportedVersion }
        let config = try JSONDecoder().decode(Self.self, from: data)
        guard let environments = config.workerLogs?.environments, !environments.isEmpty else {
            throw ImportError.noEnvironments
        }
        var names: Set<String> = []
        for (index, environment) in environments.enumerated() {
            guard isValidName(environment.name),
                  WorkerLogPath.consoleURL(directory: "logs/", environment: environment) != nil else {
                throw ImportError.invalidEnvironment(index + 1)
            }
            guard names.insert(environment.name).inserted else {
                throw ImportError.duplicateEnvironment(environment.name)
            }
        }
        return config
    }

    /// The file to hand to teammates; `decode` reads it back.
    public func exported() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    /// The kept settings. A bundled file different from the one applied last replaces them
    /// first; the same bundle again leaves an import in place.
    public static func load(bundle: Bundle = .main, directory: URL = defaultDirectory) -> Self? {
        if let resource = bundle.url(forResource: resourceName, withExtension: "json"),
           let data = try? Data(contentsOf: resource), (try? decode(data)) != nil,
           data != (try? Data(contentsOf: directory.appending(path: bundledName))) {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? data.write(to: directory.appending(path: savedName), options: .atomic)
            try? data.write(to: directory.appending(path: bundledName), options: .atomic)
        }
        return (try? Data(contentsOf: directory.appending(path: savedName))).flatMap { try? decode($0) }
    }

    /// Keeps `self` as the settings, replacing any before.
    public func save(directory: URL = defaultDirectory) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try exported().write(to: directory.appending(path: Self.savedName), options: .atomic)
    }

    public static let defaultDirectory = URL.applicationSupportDirectory.appending(path: "AgentBell")

    /// Environment names become a folder in the OSS key.
    private static func isValidName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".."
            && name.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "_.-".unicodeScalars.contains($0)) }
    }

    private struct Header: Decodable {
        let kind: String?
        let version: Int?
    }
}
