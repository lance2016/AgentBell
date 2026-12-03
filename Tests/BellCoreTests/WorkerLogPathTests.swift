@testable import BellCore
import Foundation
import Testing

/// Bucket names here are made up: the real ones live only in the private toolbox file.
struct WorkerLogPathTests {
    let beijing = TimeZone(identifier: "Asia/Shanghai")!
    let pre = WorkerLogPath.Environment(
        name: "pre", console: "https://oss.console.aliyun.com/bucket/oss-cn-beijing/example-test/object?path={path}")
    let live = WorkerLogPath.Environment(
        name: "live", console: "https://oss.console.aliyun.com/bucket/oss-cn-beijing/example-prod/object?path={path}")
    let dev = WorkerLogPath.Environment(name: "dev", console: "https://example.com/?path={path}", developerFolder: true)

    func date(_ text: String) -> Date {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        formatter.timeZone = beijing
        return formatter.date(from: text)!
    }

    @Test func buildsTheFolderAndItsConsolePage() throws {
        let directory = try #require(WorkerLogPath.directory(
            room: " 53516160-6dxsa53YwgLc3Nw9LG1EJl\n", environment: pre,
            date: date("2026-12-02 16:07"), developer: "", timeZone: beijing))
        #expect(directory == "logs/pre/20261202/worker/jobs/53516160/53516160-6dxsa53YwgLc3Nw9LG1EJl/")
        #expect(WorkerLogPath.consoleURL(directory: directory, environment: pre)?.absoluteString ==
            "https://oss.console.aliyun.com/bucket/oss-cn-beijing/example-test/object?path=logs%2Fpre%2F20261202%2Fworker%2Fjobs%2F53516160%2F53516160-6dxsa53YwgLc3Nw9LG1EJl%2F")
    }

    @Test func eachEnvironmentUsesItsOwnConsole() throws {
        let directory = try #require(WorkerLogPath.directory(
            room: "53482508-6HzsKN0odBgmmx9XgZdNIP", environment: live,
            date: date("2026-09-10 00:30"), developer: "", timeZone: beijing))
        #expect(WorkerLogPath.consoleURL(directory: directory, environment: live)?.absoluteString ==
            "https://oss.console.aliyun.com/bucket/oss-cn-beijing/example-prod/object?path=logs%2Flive%2F20260910%2Fworker%2Fjobs%2F53482508%2F53482508-6HzsKN0odBgmmx9XgZdNIP%2F")
    }

    @Test func rejectsConsoleAddressesWithoutAPathOrScheme() {
        for console in ["https://example.com/object", "ftp://example.com/?path={path}", "{path}"] {
            let environment = WorkerLogPath.Environment(name: "pre", console: console)
            #expect(WorkerLogPath.consoleURL(directory: "logs/pre/", environment: environment) == nil)
        }
    }

    @Test func addsTheDeveloperFolderWhereConfigured() {
        let day = date("2026-12-02 10:00")
        #expect(WorkerLogPath.directory(room: "1-a", environment: dev, date: day, developer: "lance",
                                        timeZone: beijing) == "logs/dev/lance/20261202/worker/jobs/1/1-a/")
        #expect(WorkerLogPath.directory(room: "1-a", environment: dev, date: day, developer: " ",
                                        timeZone: beijing) == "logs/dev/python/20261202/worker/jobs/1/1-a/")
        #expect(WorkerLogPath.directory(room: "1-a", environment: pre, date: day, developer: "lance",
                                        timeZone: beijing) == "logs/pre/20261202/worker/jobs/1/1-a/")
    }

    @Test func escapesIdentitiesLikeTheWorker() {
        #expect(WorkerLogPath.safeIdent("任务甲") == "~4efb~52a1~7532")
        #expect(WorkerLogPath.safeIdent("a~2f b") == "a~7e2f~20b")
        #expect(WorkerLogPath.safeIdent("..") == "~2e~2e")
        #expect(WorkerLogPath.safeIdent("a.b_c-9") == "a.b_c-9")
        #expect(WorkerLogPath.developerSegment("a/b") == "a_b")
        #expect(WorkerLogPath.developerSegment("..") == "_..")
    }

    @Test func rejectsRoomsWithoutAUser() {
        let day = date("2026-12-02 10:00")
        for room in ["", "6dxsa53YwgLc3Nw9LG1EJl", "-abc", "53516160-"] {
            #expect(WorkerLogPath.directory(room: room, environment: pre, date: day, developer: "") == nil)
        }
    }
}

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

    @Test func decodesEnvironmentsInOrder() throws {
        let config = try JSONDecoder().decode(ToolboxConfig.self, from: Data(Self.json.utf8))
        #expect(config.workerLogs?.environments.map(\.name) == ["dev", "pre"])
        #expect(config.workerLogs?.environments.map(\.developerFolder) == [true, false])
    }

    @Test func keepsTheBundledFileForLaterUpdates() throws {
        let bundleFolder = try temporaryDirectory()
        let support = try temporaryDirectory()
        try Data(Self.json.utf8).write(to: bundleFolder.appending(path: "Toolbox.json"))
        let bundled = try #require(Bundle(url: bundleFolder))

        let first = ToolboxConfig.load(bundle: bundled, directory: support)
        #expect(first?.workerLogs?.environments.count == 2)
        #expect(FileManager.default.fileExists(atPath: support.appending(path: "Toolbox.json").path))

        let emptyBundle = try #require(Bundle(url: try temporaryDirectory()))
        #expect(ToolboxConfig.load(bundle: emptyBundle, directory: support) == first)
    }

    @Test func isAbsentWithoutAnyFile() throws {
        let emptyBundle = try #require(Bundle(url: try temporaryDirectory()))
        #expect(ToolboxConfig.load(bundle: emptyBundle, directory: try temporaryDirectory()) == nil)
    }
}
