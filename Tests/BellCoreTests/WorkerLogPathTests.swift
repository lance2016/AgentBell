@testable import BellCore
import Foundation
import Testing

/// Bucket names here are made up: the real ones live only in the private toolbox file.
struct WorkerLogPathTests {
    let pre = WorkerLogPath.Environment(
        name: "pre", console: "https://oss.console.aliyun.com/bucket/oss-cn-beijing/example-test/object?path={path}")
    let live = WorkerLogPath.Environment(
        name: "live", console: "https://oss.console.aliyun.com/bucket/oss-cn-beijing/example-prod/object?path={path}")
    let room = WorkerLogPath.Room("53516160-6dxsa53YwgLc3Nw9LG1EJl")!

    func calendar(_ zone: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    @Test func workerHasAFolderPerRoom() throws {
        let directory = WorkerLogPath.directory(service: .worker, room: room, environment: pre, day: "20261202")
        #expect(directory == "logs/pre/20261202/worker/jobs/53516160/53516160-6dxsa53YwgLc3Nw9LG1EJl/")
        #expect(WorkerLogPath.consoleURL(directory: directory, environment: pre)?.absoluteString ==
            "https://oss.console.aliyun.com/bucket/oss-cn-beijing/example-test/object?path=logs%2Fpre%2F20261202%2Fworker%2Fjobs%2F53516160%2F53516160-6dxsa53YwgLc3Nw9LG1EJl%2F")
    }

    @Test func apiAndSchedulerLogToTheirGlobalFolder() {
        #expect(WorkerLogPath.directory(service: .api, room: room, environment: live, day: "20260910")
            == "logs/live/20260910/api/global/")
        #expect(WorkerLogPath.directory(service: .scheduler, room: room, environment: pre, day: "20261202")
            == "logs/pre/20261202/scheduler/global/")
    }

    @Test func eachEnvironmentUsesItsOwnConsole() throws {
        let directory = WorkerLogPath.directory(service: .worker, room: room, environment: live, day: "20260910")
        #expect(WorkerLogPath.consoleURL(directory: directory, environment: live)?.absoluteString.hasPrefix(
            "https://oss.console.aliyun.com/bucket/oss-cn-beijing/example-prod/object?path=logs%2Flive%2F20260910%2Fworker%2F") == true)
    }

    @Test func rejectsConsoleAddressesWithoutAPathOrScheme() {
        for console in ["https://example.com/object", "ftp://example.com/?path={path}", "{path}"] {
            let environment = WorkerLogPath.Environment(name: "pre", console: console)
            #expect(WorkerLogPath.consoleURL(directory: "logs/pre/", environment: environment) == nil)
        }
    }

    @Test func readsRoomsAsTheApiNamesThem() {
        #expect(WorkerLogPath.Room(" 53516160-6dxsa53YwgLc3Nw9LG1EJl\n")?.device == "53516160")
        #expect(WorkerLogPath.Room("1234567-0aBcDeFgHiJkLmNoPqRsTu")?.device == "1234567")
        for text in ["", "53516160-", "6dxsa53YwgLc3Nw9LG1EJl", "-6dxsa53YwgLc3Nw9LG1EJl",
                     "5351616a-6dxsa53YwgLc3Nw9LG1EJl", "53516160-6dxsa53YwgLc3Nw9LG1EJ",
                     "53516160-6dxsa53YwgLc3Nw9LG1EJlx", "53516160-6dxsa53YwgLc3Nw9LG1EJ_",
                     "53516160_6dxsa53YwgLc3Nw9LG1EJl", "assistant-room-53516160-1733212345678901",
                     "53516160-6dxsa53YwgLc3Nw9LG1EJl/"] {
            #expect(WorkerLogPath.Room(text) == nil, "\(text)")
        }
    }

    @Test func datesFoldersInChinaTimeWhereverTheReaderIs() {
        let losAngeles = calendar("America/Los_Angeles")
        // 2026-12-02 18:00 in Los Angeles is already 12-03 10:00 in Beijing.
        let evening = losAngeles.date(from: DateComponents(year: 2026, month: 12, day: 2, hour: 18))!
        let today = WorkerLogPath.todayInChina(now: evening, calendar: losAngeles)
        #expect(WorkerLogPath.day(today, in: losAngeles) == "20261203")

        let beijing = calendar("Asia/Shanghai")
        let morning = beijing.date(from: DateComponents(year: 2026, month: 12, day: 2, hour: 0, minute: 30))!
        #expect(WorkerLogPath.day(WorkerLogPath.todayInChina(now: morning, calendar: beijing), in: beijing) == "20261202")
    }
}
