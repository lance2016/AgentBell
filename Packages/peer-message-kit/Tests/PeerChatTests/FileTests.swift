import Foundation
import PeerRuntime
import PeerWire
import Testing
@testable import PeerChat

struct FileNameTests {
    @Test func namesAreOnePathComponentAndVisible() {
        #expect(ChatFiles.safeName("build.log") == "build.log")
        #expect(ChatFiles.safeName("../../etc/passwd") == "_.._etc_passwd")
        #expect(ChatFiles.safeName(".hidden") == "hidden")
        #expect(ChatFiles.safeName("a:b\u{0}c\n") == "a_bc")
        #expect(ChatFiles.safeName("...") == nil)
        #expect(ChatFiles.safeName(String(repeating: "长", count: 300))?.count == ChatFiles.maxName)
        #expect(ChatFiles.mime(forName: "notes.zip") == "application/zip")
        #expect(ChatFiles.mime(forName: "README") == "application/octet-stream")
        #expect(throws: PeerError.invalid) { try ChatMedia(name: "../x").validate() }
    }

    @Test func foldersAndEmptyFilesAreNotSent() throws {
        let blobs = PeerBlobStore(root: folder("blobs"))
        let directory = folder("dir")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #expect(throws: ChatFiles.Failure.folder) { try ChatFiles.keep(directory, in: blobs) }
        let empty = directory.appendingPathComponent("empty.txt")
        try Data().write(to: empty)
        #expect(throws: ChatFiles.Failure.empty) { try ChatFiles.keep(empty, in: blobs) }
    }

    @Test func aSavedFileIsMarkedAsDownloaded() throws {
        let directory = folder("export")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let source = directory.appendingPathComponent("source")
        try Data("echo hi".utf8).write(to: source)
        let target = directory.appendingPathComponent("run.sh")
        try ChatFiles.export(source, to: target, from: "Tests")
        let values = try target.resourceValues(forKeys: [.quarantinePropertiesKey])
        #expect(values.quarantineProperties != nil)
        #expect(try Data(contentsOf: target) == Data("echo hi".utf8))
    }
}

@MainActor
struct FileExchangeTests {
    @Test func aFileArrivesWithItsName() async throws {
        let theirs = messenger()
        let them = ChatCenter(messenger: theirs, root: folder("their-chat"))
        let target = try await ready(theirs)
        defer { theirs.stop() }
        let mine = messenger()
        let me = ChatCenter(messenger: mine, root: folder("my-chat"))
        try await seeing(target, from: mine)
        defer { mine.stop() }

        let directory = folder("files")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let log = directory.appendingPathComponent("crash 12-08.log")
        let bytes = Data((0..<400_000).map { UInt8($0 % 251) })
        try bytes.write(to: log)
        try await me.send(file: log, in: me.conversation(with: target))
        try await settle(seconds: 5) { them.conversations.first?.last != nil }
        let arrived = try #require(them.conversations.first?.last)
        #expect(arrived.content.kind == .file && arrived.content.fileName == "crash 12-08.log")
        #expect(arrived.content.preview == "[文件] crash 12-08.log")
        let attachment = try #require(arrived.content.attachment)
        #expect(try them.file(for: attachment).map { try Data(contentsOf: $0) } == bytes)
    }
}
