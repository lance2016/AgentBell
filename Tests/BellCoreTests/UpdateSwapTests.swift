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

        init(name: String = "LUMO.app", renamedTo: String? = nil, initiallyInstalled: Bool = true) throws {
            parent = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            directory = parent.appendingPathComponent(UpdateSwap.directoryPrefix + UUID().uuidString)
            installed = parent.appendingPathComponent(name)
            destination = parent.appendingPathComponent(renamedTo ?? name)
            staged = directory.appendingPathComponent("LUMO.app")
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

    @Test func replacesTheAppOnlyAfterConfirmedStartup() throws {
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
        #expect(f.contents(of: f.destination) == "new")
        #expect(!f.fm.fileExists(atPath: f.directory.path))
    }

    @Test func installsUnderAnotherNameWhenAsked() throws {
        let f = try Fixture(name: "My Lumo.app", renamedTo: "LUMO.app")
        defer { f.cleanUp() }
        let result = UpdateSwap.apply(staged: f.staged, installed: f.installed, destination: f.destination,
                                      directory: f.directory, launch: { app, _ in
            #expect(app.lastPathComponent == "LUMO.app")
            #expect(f.contents(of: f.backup) == "old")
            return .ready
        }, reopen: { _ in Issue.record("should not reopen old app") })
        #expect(result == .installed)
        #expect(f.contents(of: f.installed) == nil)
        #expect(f.contents(of: f.destination) == "new")
    }

    @Test func danglingDestinationSymlinkIsNeverOverwritten() throws {
        let f = try Fixture(name: "My Lumo.app", renamedTo: "LUMO.app")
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
        let f = try Fixture(name: "Lumo.app", renamedTo: "LUMO.app")
        defer { f.cleanUp() }
        #expect(!UpdateSwap.destinationConflicts(f.destination, replacing: f.installed))
        #expect(UpdateSwap.apply(staged: f.staged, installed: f.installed, destination: f.destination,
                                 directory: f.directory, launch: { _, _ in .ready }, reopen: { _ in }) == .installed)
        #expect(try f.fm.contentsOfDirectory(atPath: f.parent.path) == ["LUMO.app"])
    }

    @Test func normalAndCustomNamesRemainInPlace() throws {
        for name in ["LUMO.app", "My Local Developer App.app"] {
            let f = try Fixture(name: name)
            defer { f.cleanUp() }
            let result = UpdateSwap.apply(staged: f.staged, installed: f.installed, destination: f.destination,
                                          directory: f.directory, launch: { _, _ in .ready }, reopen: { _ in })
            #expect(result == .installed)
            #expect(f.destination == f.installed)
            #expect(f.contents(of: f.installed) == "new")
        }
    }

    @Test func launchExitRestoresTheOldApp() throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        let result = UpdateSwap.apply(staged: f.staged, installed: f.installed, destination: f.destination,
                                      directory: f.directory, launch: { _, _ in .exited(9) }, reopen: { app in
            #expect(app == f.installed)
            #expect(f.contents(of: app) == "old")
        })
        #expect(result == .rolledBack)
        #expect(f.contents(of: f.installed) == "old")
        #expect(f.contents(of: f.failed) == "new")
        #expect(f.fm.fileExists(atPath: f.log.path))
    }

    @Test func launchProcessFailureRestoresSameBasename() throws {
        let f = try Fixture()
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
        let f = try Fixture(name: "My Lumo.app", renamedTo: "LUMO.app")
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
        let f = try Fixture(name: "My Lumo.app", renamedTo: "LUMO.app")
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
        let f = try Fixture(name: "My Lumo.app", renamedTo: "LUMO.app")
        defer { f.cleanUp() }
        // A copy already under the app's own name, and one more under a name of the user's.
        let another = f.parent.appendingPathComponent("Lumo Copy.app")
        try f.writeApp(f.destination, "manual")
        try f.writeApp(another, "older")
        let result = UpdateSwap.apply(staged: f.staged, installed: f.installed, destination: f.destination,
                                      directory: f.directory, duplicates: [f.destination, another],
                                      launch: { _, _ in
            #expect(f.contents(of: f.destination) == "new")
            #expect(f.contents(of: another) == nil)
            return .ready
        }, reopen: { _ in Issue.record("should not reopen") })
        #expect(result == .installed)
        #expect(try f.fm.contentsOfDirectory(atPath: f.parent.path) == ["LUMO.app"])
        #expect(f.contents(of: f.destination) == "new")
    }

    @Test func otherCopiesComeBackWhenTheNewAppFails() throws {
        let f = try Fixture(name: "My Lumo.app", renamedTo: "LUMO.app")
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
        let f = try Fixture()
        defer { f.cleanUp() }
        let other = f.parent.appendingPathComponent("My Lumo.app")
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
