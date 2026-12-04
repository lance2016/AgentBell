import BellCore
import Foundation
import Testing
@testable import AgentBell

struct UpdateStagingTests {
    /// Only an old folder holding nothing but a downloaded app goes; anything that is the
    /// way back after a failed update stays.
    @Test func removesOnlyAbandonedUpdateStages() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("UpdateStagingTests-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        func stage(_ name: String, holding entries: [String], age: TimeInterval) throws -> URL {
            let directory = root.appendingPathComponent(UpdateSwap.directoryPrefix + name)
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            for entry in entries {
                try fm.createDirectory(at: directory.appendingPathComponent(entry), withIntermediateDirectories: true)
            }
            try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: directory.path)
            return directory
        }
        let abandoned = try stage("old", holding: ["CodeMarten.app"], age: 7200)
        _ = try stage("recent", holding: ["CodeMarten.app"], age: 60)
        _ = try stage("backup", holding: ["CodeMarten.app", "previous.app"], age: 7200)
        _ = try stage("duplicates", holding: ["duplicate-0.app"], age: 7200)
        _ = try stage("log", holding: ["install.log"], age: 7200)
        try fm.createDirectory(at: root.appendingPathComponent("Other.app"), withIntermediateDirectories: true)

        let found = UpdateInstaller.abandonedStages(in: root, before: Date().addingTimeInterval(-3600))
        #expect(found.map(\.lastPathComponent) == [abandoned.lastPathComponent])
    }
}
