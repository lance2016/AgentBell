import BellCore
import Foundation
import Testing
@testable import CommandsFeature
@testable import QuickLinksFeature

@MainActor
struct ToolStoreRecoveryTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ToolStoreRecoveryTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func unreadableLinksAreBackedUpThenSavedAgain() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("Quick Links.json")
        try Data("not json".utf8).write(to: file)
        let store = QuickLinkStore(file: file)
        #expect(store.unreadable)
        var link = QuickLink(project: nil)
        link.name = "文档"
        link.destinations = [.init(address: "https://docs.example.com")]
        #expect(!store.save(link))

        store.backUpAndReset()
        #expect(!store.unreadable)
        #expect(store.error == nil)
        #expect(store.save(link))
        #expect(QuickLinkStore(file: file).links.map(\.name) == ["文档"])
        let names = try FileManager.default.contentsOfDirectory(atPath: root.path)
        let backup = try #require(names.first { $0.hasPrefix("Quick Links (unreadable ") })
        #expect(try String(contentsOf: root.appendingPathComponent(backup), encoding: .utf8) == "not json")
    }

    @Test func unreadableCommandsAreBackedUpThenSavedAgain() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("Command Templates.json")
        try Data("[{".utf8).write(to: file)
        let store = CommandTemplateStore(file: file, presets: nil)
        #expect(store.unreadable)

        store.backUpAndReset()
        #expect(!store.unreadable)
        var template = CommandTemplate()
        template.name = "查日志"
        template.source = "tail -f app.log"
        #expect(store.save(template))
        #expect(CommandTemplateStore(file: file, presets: nil).templates.map(\.name) == ["查日志"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).count == 2)
    }

    @Test func aReadableStoreIsNeverReset() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("Quick Links.json")
        try Data("[]".utf8).write(to: file)
        let store = QuickLinkStore(file: file)
        store.backUpAndReset()
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["Quick Links.json"])
    }
}
