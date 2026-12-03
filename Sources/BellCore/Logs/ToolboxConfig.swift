import Foundation

/// The toolbox's company-specific settings, kept out of the repository. A local build
/// bundles them (`build-app.sh --local-toolbox FILE`); a copy is kept with the user's other
/// AgentBell data so later updates from the public release still have them.
public struct ToolboxConfig: Decodable, Equatable, Sendable {
    public struct WorkerLogs: Decodable, Equatable, Sendable {
        public let environments: [WorkerLogPath.Environment]
    }

    /// Absent, or with no environments, the log finder is not shown.
    public let workerLogs: WorkerLogs?

    static let resourceName = "Toolbox"
    static let savedName = "Toolbox.json"

    /// The bundled file, saved over the kept copy when it differs; otherwise the kept copy.
    public static func load(bundle: Bundle = .main,
                            directory: URL = .applicationSupportDirectory.appending(path: "AgentBell")) -> Self? {
        let file = directory.appending(path: savedName)
        let saved = try? Data(contentsOf: file)
        let decoder = JSONDecoder()
        if let resource = bundle.url(forResource: resourceName, withExtension: "json"),
           let data = try? Data(contentsOf: resource),
           let config = try? decoder.decode(Self.self, from: data) {
            if data != saved {
                try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try? data.write(to: file, options: .atomic)
            }
            return config
        }
        return saved.flatMap { try? decoder.decode(Self.self, from: $0) }
    }
}
