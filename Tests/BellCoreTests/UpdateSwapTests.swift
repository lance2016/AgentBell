import Foundation
import Testing
@testable import BellCore

struct UpdateSwapTests {
    private struct Fixture {
        let fm = FileManager.default
        let parent: URL
        let directory: URL
        let installed: URL
        let destination: URL
        let staged: URL
        let backup: URL
        let failed: URL
        let log: URL

        init(oldName: String = UpdateSwap.legacyApp, initiallyInstalled: Bool = true, brand: UpdateBrand? = nil) throws {
            parent = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            directory = parent.appendingPathComponent(UpdateSwap.directoryPrefix + UUID().uuidString)
            installed = parent.appendingPathComponent(oldName)
            destination = brand?.destination(for: installed) ?? UpdateSwap.destination(for: installed)
            staged = directory.appendingPathComponent(UpdateSwap.canonicalApp)
            backup = directory.appendingPathComponent("previous.app")
            failed = directory.appendingPathComponent("failed.app")
            log = directory.appendingPathComponent("install.log")
            try writeApp(staged, "new")
            if initiallyInstalled { try writeApp(installed, "old") }
        }

        func writeApp(_ url: URL, _ value: String) throws {
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
            try Data(value.utf8).write(to: url.appendingPathComponent("test-binary"))
        }

        func contents(of app: URL) -> String? {
            try? String(contentsOf: app.appendingPathComponent("test-binary"), encoding: .utf8)
        }

        func cleanUp() { try? fm.removeItem(at: parent) }
    }

    @Test func migratesLegacyNameOnlyAfterConfirmedStartup() throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        let result = UpdateSwap.apply(staged: f.staged, installed: f.installed, destination: f.destination,
                                      directory: f.directory, launch: { app, ready in
            #expect(app == f.destination)
            #expect(ready.deletingLastPathComponent().path == f.directory.path)
            #expect(f.contents(of: f.backup) == "old")
            #expect(f.contents(of: f.destination) == "new")
            return .ready
        }, reopen: { _ in Issue.record("should not reopen the old app") })
        #expect(result == .installed)
        #expect(f.contents(of: f.installed) == nil)
        #expect(f.contents(of: f.destination) == "new")
        #expect(!f.fm.fileExists(atPath: f.directory.path))
    }

    @Test func adoptsSignedBrandDestinationFromCompatibilityWrapper() throws {
        let brand = try #require(UpdateBrand(info: [
            UpdateBrand.basenameKey: "New Workbench.app",
            UpdateBrand.previousNamesKey: ["CodeMarten.app", "AgentBell.app"]
        ]))
        let f = try Fixture(oldName: "CodeMarten.app", brand: brand)
        defer { f.cleanUp() }
        let result = UpdateSwap.apply(staged: f.staged, installed: f.installed, destination: f.destination,
                                      directory: f.directory, launch: { app, _ in
            #expect(app.lastPathComponent == "New Workbench.app")
            #expect(f.contents(of: f.backup) == "old")
            return .ready
        }, reopen: { _ in Issue.record("should not reopen old app") })
        #expect(result == .installed)
        #expect(f.contents(of: f.installed) == nil)
        #expect(f.contents(of: f.destination) == "new")
    }

    @Test func danglingDestinationSymlinkIsNeverOverwritten() throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        try f.fm.createSymbolicLink(at: f.destination, withDestinationURL: f.parent.appendingPathComponent("missing"))
        #expect(UpdateSwap.destinationConflicts(f.destination, replacing: f.installed))
        let result = UpdateSwap.apply(staged: f.staged, installed: f.installed, destination: f.destination,
                                      directory: f.directory, launch: { _, _ in
            Issue.record("should not launch"); return .ready
        }, reopen: { _ in })
        #expect(result == .preserved)
        #expect(f.contents(of: f.installed) == "old")
        #expect((try? f.fm.destinationOfSymbolicLink(atPath: f.destination.path)) != nil)
    }

    @Test func caseOnlyRenameIsSupported() throws {
        let brand = try #require(UpdateBrand(info: [
            UpdateBrand.basenameKey: "CODEMARTEN.app", UpdateBrand.previousNamesKey: ["CodeMarten.app"]
        ]))
        let f = try Fixture(oldName: "CodeMarten.app", brand: brand)
        defer { f.cleanUp() }
        #expect(!UpdateSwap.destinationConflicts(f.destination, replacing: f.installed))
        #expect(UpdateSwap.apply(staged: f.staged, installed: f.installed, destination: f.destination,
                                 directory: f.directory, launch: { _, _ in .ready }, reopen: { _ in }) == .installed)
        #expect(try f.fm.contentsOfDirectory(atPath: f.parent.path) == ["CODEMARTEN.app"])
    }

    @Test func normalAndCustomNamesRemainInPlace() throws {
        for name in [UpdateSwap.canonicalApp, "My Local Developer App.app"] {
            let f = try Fixture(oldName: name)
            defer { f.cleanUp() }
            let result = UpdateSwap.apply(staged: f.staged, installed: f.installed, destination: f.destination,
                                          directory: f.directory, launch: { _, _ in .ready }, reopen: { _ in })
            #expect(result == .installed)
            #expect(f.destination == f.installed)
            #expect(f.contents(of: f.installed) == "new")
        }
    }

    @Test func launchExitRestoresOldLegacyBasename() throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        let result = UpdateSwap.apply(staged: f.staged, installed: f.installed, destination: f.destination,
                                      directory: f.directory, launch: { _, _ in .exited(9) }, reopen: { app in
            #expect(app == f.installed)
            #expect(f.contents(of: app) == "old")
        })
        #expect(result == .rolledBack)
        #expect(f.contents(of: f.installed) == "old")
        #expect(f.contents(of: f.destination) == nil)
        #expect(f.contents(of: f.failed) == "new")
        #expect(f.fm.fileExists(atPath: f.log.path))
    }

    @Test func launchProcessFailureRestoresSameBasename() throws {
        let f = try Fixture(oldName: UpdateSwap.canonicalApp)
        defer { f.cleanUp() }
        let result = UpdateSwap.apply(staged: f.staged, installed: f.installed, destination: f.destination,
                                      directory: f.directory, launch: { _, _ in throw CocoaError(.executableNotLoadable) },
                                      reopen: { _ in })
        #expect(result == .rolledBack)
        #expect(f.contents(of: f.installed) == "old")
        #expect(f.contents(of: f.failed) == "new")
        #expect(f.fm.fileExists(atPath: f.log.path))
    }

    @Test func launchTimeoutKeepsOldBackupAndDoesNotMovePossiblyRunningApp() throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        let result = UpdateSwap.apply(staged: f.staged, installed: f.installed, destination: f.destination,
                                      directory: f.directory, launch: { _, _ in .unconfirmed }, reopen: { _ in
            Issue.record("do not reopen old copy while new copy may be running")
        })
        #expect(result == .preserved)
        #expect(f.contents(of: f.backup) == "old")
        #expect(f.contents(of: f.destination) == "new")
        #expect(f.fm.fileExists(atPath: f.log.path))
    }

    @Test func blockedRestorePreservesOnlyOldBackup() throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        let result = UpdateSwap.apply(staged: f.staged, installed: f.installed, destination: f.destination,
                                      directory: f.directory, launch: { _, _ in
            try f.writeApp(f.installed, "unrelated")
            return .exited(1)
        }, reopen: { _ in Issue.record("do not open an unrelated app") })
        #expect(result == .preserved)
        #expect(f.contents(of: f.backup) == "old")
        #expect(f.contents(of: f.installed) == "unrelated")
        #expect(f.contents(of: f.failed) == "new")
        #expect(f.fm.fileExists(atPath: f.log.path))
    }

    @Test func failedPlacementKeepsAnUnrelatedDestinationIntact() throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        let result = UpdateSwap.apply(staged: f.staged, installed: f.installed, destination: f.destination,
                                      directory: f.directory, move: { from, to in
            if from == f.staged {
                // Race: another app appears after the user's old one was already backed up.
                try f.writeApp(to, "other")
            }
            try UpdateSwap.moveExclusively(from, to)
        }, launch: { _, _ in Issue.record("never launch an unrelated app"); return .ready }, reopen: { _ in })
        #expect(result == .rolledBack)
        #expect(f.contents(of: f.installed) == "old")
        #expect(f.contents(of: f.destination) == "other")
        #expect(f.contents(of: f.staged) == "new")
        #expect(f.fm.fileExists(atPath: f.log.path))
    }

    @Test func onlyExplicitFreshInstallAcceptsMissingInstalledApp() throws {
        for allowMissingInstalled in [false, true] {
            let f = try Fixture(initiallyInstalled: false)
            defer { f.cleanUp() }
            let result = UpdateSwap.apply(staged: f.staged, installed: f.installed, destination: f.destination,
                                          directory: f.directory, allowMissingInstalled: allowMissingInstalled,
                                          launch: { _, _ in .ready }, reopen: { _ in })
            #expect(result == (allowMissingInstalled ? .installed : .preserved))
            #expect(f.contents(of: f.destination) == (allowMissingInstalled ? "new" : nil))
        }
    }

    // MARK: Other copies beside the app

    @Test func otherCopiesAreRemovedOnlyAfterTheNewAppStarts() throws {
        let brand = try #require(UpdateBrand(info: [
            UpdateBrand.basenameKey: "New Workbench.app",
            UpdateBrand.previousNamesKey: ["AgentBell.app", "CodeMarten.app"]
        ]))
        let f = try Fixture(oldName: "CodeMarten.app", brand: brand)
        defer { f.cleanUp() }
        // A copy already under the new name, and one under the oldest name.
        let agentBell = f.parent.appendingPathComponent("AgentBell.app")
        try f.writeApp(f.destination, "manual")
        try f.writeApp(agentBell, "older")
        let result = UpdateSwap.apply(staged: f.staged, installed: f.installed, destination: f.destination,
                                      directory: f.directory, duplicates: [f.destination, agentBell],
                                      launch: { _, _ in
            #expect(f.contents(of: f.destination) == "new")
            #expect(f.contents(of: agentBell) == nil)
            return .ready
        }, reopen: { _ in Issue.record("should not reopen") })
        #expect(result == .installed)
        #expect(try f.fm.contentsOfDirectory(atPath: f.parent.path) == ["New Workbench.app"])
        #expect(f.contents(of: f.destination) == "new")
    }

    @Test func otherCopiesComeBackWhenTheNewAppFails() throws {
        let brand = try #require(UpdateBrand(info: [
            UpdateBrand.basenameKey: "New Workbench.app", UpdateBrand.previousNamesKey: ["CodeMarten.app"]
        ]))
        let f = try Fixture(oldName: "CodeMarten.app", brand: brand)
        defer { f.cleanUp() }
        try f.writeApp(f.destination, "manual")
        let result = UpdateSwap.apply(staged: f.staged, installed: f.installed, destination: f.destination,
                                      directory: f.directory, duplicates: [f.destination],
                                      launch: { _, _ in .exited(1) }, reopen: { app in
            #expect(app == f.installed)
        })
        #expect(result == .rolledBack)
        #expect(f.contents(of: f.installed) == "old")
        #expect(f.contents(of: f.destination) == "manual")
        #expect(f.contents(of: f.failed) == "new")
    }

    @Test func aCopyThatCannotBeSetAsideStopsBeforeAnythingMoves() throws {
        let f = try Fixture(oldName: UpdateSwap.canonicalApp)
        defer { f.cleanUp() }
        let other = f.parent.appendingPathComponent(UpdateSwap.legacyApp)
        try f.writeApp(other, "older")
        let result = UpdateSwap.apply(staged: f.staged, installed: f.installed, destination: f.destination,
                                      directory: f.directory, duplicates: [other], move: { from, to in
            if from == other { throw CocoaError(.fileWriteNoPermission) }
            try UpdateSwap.moveExclusively(from, to)
        }, launch: { _, _ in Issue.record("should not launch"); return .ready }, reopen: { _ in })
        #expect(result == .preserved)
        #expect(f.contents(of: f.installed) == "old")
        #expect(f.contents(of: other) == "older")
        #expect(f.fm.fileExists(atPath: f.log.path))
    }
}
