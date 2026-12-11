import Foundation
import Testing
@testable import BellCore

struct InstallPlanTests {
    private let folder = URL(fileURLWithPath: "/Applications")

    private func app(_ name: String) -> URL { folder.appendingPathComponent(name, isDirectory: true) }

    private func plan(replacing installed: String?, _ entries: [String: InstallPlan.Entry]) throws -> InstallPlan {
        try InstallPlan.resolve(replacing: installed.map(app), in: folder, appName: "LUMO.app",
                                entry: { entries[$0.lastPathComponent] ?? .missing },
                                sameItem: { $0.standardizedFileURL == $1.standardizedFileURL })
    }

    @Test func anUpdateKeepsTheInstalledName() throws {
        let plan = try plan(replacing: "LUMO.app", ["LUMO.app": .ours])
        #expect(plan == InstallPlan(installed: app("LUMO.app"), destination: app("LUMO.app"), duplicates: []))
    }

    @Test func aCustomNameIsKeptAndTheCopyUnderTheAppNameSetAside() throws {
        let plan = try plan(replacing: "My Lumo.app", ["My Lumo.app": .ours, "LUMO.app": .ours])
        #expect(plan.destination == app("My Lumo.app"))
        #expect(plan.duplicates == [app("LUMO.app")])
    }

    @Test func anInstallReplacesTheCopyUnderTheAppName() throws {
        #expect(try plan(replacing: nil, [:]) == InstallPlan(installed: nil, destination: app("LUMO.app"), duplicates: []))
        let current = try plan(replacing: nil, ["LUMO.app": .ours, "My Lumo.app": .ours])
        #expect(current.installed == app("LUMO.app"))
        #expect(current.duplicates.isEmpty)
    }

    @Test func anotherAppAtTheDestinationIsNeverReplaced() {
        #expect(throws: InstallPlan.Conflict(name: "LUMO.app")) {
            try plan(replacing: nil, ["LUMO.app": .foreign])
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
        try bundle("LUMO.app", id: "com.example.lumo")
        try bundle("Other.app", id: "com.example.other")
        try fm.createSymbolicLink(at: root.appendingPathComponent("Link.app"),
                                  withDestinationURL: root.appendingPathComponent("LUMO.app"))
        let entry = InstallPlan.entry(bundleID: "com.example.lumo")
        #expect(entry(root.appendingPathComponent("LUMO.app")) == .ours)
        #expect(entry(root.appendingPathComponent("Other.app")) == .foreign)
        #expect(entry(root.appendingPathComponent("Link.app")) == .foreign)
        #expect(entry(root.appendingPathComponent("Missing.app")) == .missing)
        #expect(InstallPlan.sameItem(root.appendingPathComponent("LUMO.app"),
                                     root.appendingPathComponent("LUMO.app")))
        #expect(!InstallPlan.sameItem(root.appendingPathComponent("LUMO.app"),
                                      root.appendingPathComponent("Link.app")))
    }
}
