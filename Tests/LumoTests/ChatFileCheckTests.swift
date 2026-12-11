import Foundation
import PeerChat
import Testing
@testable import Lumo

/// A file that cannot be sent is refused when it is picked or dropped, not after it waited
/// in the tray and 发送 was pressed.
struct ChatFileCheckTests {
    @Test func aFileThatCannotGoIsRefusedBeforeItWaits() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let log = folder.appendingPathComponent("worker.log")
        try Data("started".utf8).write(to: log)
        let empty = folder.appendingPathComponent("empty.txt")
        try Data().write(to: empty)
        let huge = folder.appendingPathComponent("dump.bin")
        try Data().write(to: huge)
        let handle = try FileHandle(forWritingTo: huge)
        try handle.truncate(atOffset: UInt64(ChatFiles.maxBytes + 1))
        try handle.close()

        #expect(ChatPaste.problem(with: log) == nil)
        #expect(ChatPaste.problem(with: folder) == .folder)
        #expect(ChatPaste.problem(with: empty) == .empty)
        #expect(ChatPaste.problem(with: huge) == .tooLarge(ChatFiles.maxBytes + 1))
        #expect(ChatPaste.problem(with: folder.appendingPathComponent("gone.txt")) == .unreadable)
    }
}
