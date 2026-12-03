@testable import BellCore
import Foundation
import Testing

/// Bucket names here are made up: the real ones live only in the private toolbox file.
struct ToolboxConfigTests {
    static let json = """
    {"workerLogs": {"environments": [
      {"name": "dev", "console": "https://example.com/dev?path={path}", "developerFolder": true},
      {"name": "pre", "console": "https://example.com/pre?path={path}"}
    ]}}
    """

    func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func bundle(with json: String?) throws -> Bundle {
        let folder = try temporaryDirectory()
        if let json { try Data(json.utf8).write(to: folder.appending(path: "Toolbox.json")) }
        return try #require(Bundle(url: folder))
    }

    func config(_ names: String...) -> ToolboxConfig {
        ToolboxConfig(workerLogs: .init(environments: names.map {
            WorkerLogPath.Environment(name: $0, console: "https://example.com/\($0)?path={path}")
        }))
    }

    @Test func readsAHandWrittenFileInOrder() throws {
        let config = try ToolboxConfig.decode(Data(Self.json.utf8))
        #expect(config.workerLogs?.environments.map(\.name) == ["dev", "pre"])
        #expect(config.workerLogs?.environments.map(\.developerFolder) == [true, false])
    }

    @Test func exportsAFileThatImportsBack() throws {
        let original = try ToolboxConfig.decode(Data(Self.json.utf8))
        let data = try original.exported()
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("\"kind\" : \"agentbell.toolbox\""))
        #expect(try ToolboxConfig.decode(data) == original)
    }

    @Test(arguments: [
        (#"{"kind": "agentbell.quick-links", "version": 1, "entries": []}"#, ToolboxConfig.ImportError.wrongKind),
        (#"{"kind": "agentbell.toolbox", "version": 2}"#, .unsupportedVersion),
        (#"{"version": 1, "entries": []}"#, .noEnvironments),
        (#"{"workerLogs": {"environments": []}}"#, .noEnvironments),
        (#"{"workerLogs": {"environments": [{"name": "pre", "console": "https://example.com/"}]}}"#,
         .invalidEnvironment(1)),
        (#"{"workerLogs": {"environments": [{"name": "a", "console": "https://x/?p={path}"}, {"name": "a/b", "console": "https://x/?p={path}"}]}}"#,
         .invalidEnvironment(2)),
        (#"{"workerLogs": {"environments": [{"name": "a", "console": "https://x/?p={path}"}, {"name": "a", "console": "https://y/?p={path}"}]}}"#,
         .duplicateEnvironment("a")),
    ])
    func rejectsFilesItCannotUse(json: String, error: ToolboxConfig.ImportError) {
        #expect(throws: error) { try ToolboxConfig.decode(Data(json.utf8)) }
    }

    @Test func isAbsentWithoutAnyFile() throws {
        #expect(ToolboxConfig.load(bundle: try bundle(with: nil), directory: try temporaryDirectory()) == nil)
    }

    @Test func importsSurviveAPublicUpdate() throws {
        let support = try temporaryDirectory()
        try config("pre").save(directory: support)
        #expect(ToolboxConfig.load(bundle: try bundle(with: nil), directory: support) == config("pre"))
    }

    @Test func aBundledFileAppliesOnceSoImportsStay() throws {
        let support = try temporaryDirectory()
        let local = try bundle(with: Self.json)
        let bundled = try ToolboxConfig.decode(Data(Self.json.utf8))
        #expect(ToolboxConfig.load(bundle: local, directory: support) == bundled)

        try config("live").save(directory: support)
        #expect(ToolboxConfig.load(bundle: local, directory: support) == config("live"))

        let newer = try bundle(with: String(decoding: try config("test").exported(), as: UTF8.self))
        #expect(ToolboxConfig.load(bundle: newer, directory: support) == config("test"))
    }

    @Test func ignoresAnInvalidBundledFile() throws {
        let support = try temporaryDirectory()
        try config("pre").save(directory: support)
        #expect(ToolboxConfig.load(bundle: try bundle(with: "{}"), directory: support) == config("pre"))
    }
}
