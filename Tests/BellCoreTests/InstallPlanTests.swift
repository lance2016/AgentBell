import Foundation
import Testing
@testable import BellCore

struct InstallPlanTests {
    private let folder = URL(fileURLWithPath: "/Applications")
    private let brand = UpdateBrand(info: [
        UpdateBrand.basenameKey: "麦麦.app", UpdateBrand.previousNamesKey: ["AgentBell.app", "CodeMarten.app"]
    ])

    private func app(_ name: String) -> URL { folder.appendingPathComponent(name, isDirectory: true) }

    private func plan(replacing installed: String?, _ entries: [String: InstallPlan.Entry]) throws -> InstallPlan {
        try InstallPlan.resolve(replacing: installed.map(app), in: folder, brand: brand,
                                entry: { entries[$0.lastPathComponent] ?? .missing },
                                sameItem: { $0.standardizedFileURL == $1.standardizedFileURL })
    }

    @Test func anUpdateRenamesAnOldNameAndSetsAsideTheOtherCopies() throws {
        let plan = try plan(replacing: "CodeMarten.app",
                            ["CodeMarten.app": .ours, "麦麦.app": .ours, "AgentBell.app": .ours])
        #expect(plan.installed == app("CodeMarten.app"))
        #expect(plan.destination == app("麦麦.app"))
        #expect(plan.duplicates == [app("麦麦.app"), app("AgentBell.app")])
    }

    @Test func aCustomNameIsKept() throws {
        let plan = try plan(replacing: "My Bell.app", ["My Bell.app": .ours, "CodeMarten.app": .ours])
        #expect(plan.destination == app("My Bell.app"))
        #expect(plan.duplicates == [app("CodeMarten.app")])
    }

    @Test func anInstallReplacesTheCurrentNameFirstThenAnOlderOne() throws {
        #expect(try plan(replacing: nil, [:]) == InstallPlan(installed: nil, destination: app("麦麦.app"), duplicates: []))
        let current = try plan(replacing: nil, ["麦麦.app": .ours, "CodeMarten.app": .ours])
        #expect(current.installed == app("麦麦.app"))
        #expect(current.duplicates == [app("CodeMarten.app")])
        let older = try plan(replacing: nil, ["AgentBell.app": .foreign, "CodeMarten.app": .ours])
        #expect(older.installed == app("CodeMarten.app"))
        #expect(older.destination == app("麦麦.app"))
        #expect(older.duplicates.isEmpty)
    }

    @Test func anotherAppAtTheDestinationIsNeverReplaced() {
        #expect(throws: InstallPlan.Conflict(name: "麦麦.app")) {
            try plan(replacing: "CodeMarten.app", ["CodeMarten.app": .ours, "麦麦.app": .foreign])
        }
        #expect(throws: InstallPlan.Conflict(name: "麦麦.app")) {
            try plan(replacing: nil, ["麦麦.app": .foreign])
        }
    }

    @Test func readsTheFolderAsItIs() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        func bundle(_ name: String, id: String) throws {
            let contents = root.appendingPathComponent(name).appendingPathComponent("Contents")
            try fm.createDirectory(at: contents, withIntermediateDirectories: true)
            try (["CFBundleIdentifier": id] as NSDictionary).write(to: contents.appendingPathComponent("Info.plist"))
        }
        try bundle("CodeMarten.app", id: "com.example.bell")
        try bundle("AgentBell.app", id: "com.example.other")
        try fm.createSymbolicLink(at: root.appendingPathComponent("麦麦.app"),
                                  withDestinationURL: root.appendingPathComponent("CodeMarten.app"))
        let entry = InstallPlan.entry(bundleID: "com.example.bell")
        #expect(entry(root.appendingPathComponent("CodeMarten.app")) == .ours)
        #expect(entry(root.appendingPathComponent("AgentBell.app")) == .foreign)
        #expect(entry(root.appendingPathComponent("麦麦.app")) == .foreign)
        #expect(entry(root.appendingPathComponent("Missing.app")) == .missing)
        #expect(InstallPlan.sameItem(root.appendingPathComponent("CodeMarten.app"),
                                     root.appendingPathComponent("CodeMarten.app")))
        #expect(!InstallPlan.sameItem(root.appendingPathComponent("CodeMarten.app"),
                                      root.appendingPathComponent("麦麦.app")))
    }
}
