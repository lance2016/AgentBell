import BellCore
import Foundation
import Testing
@testable import Lumo

@MainActor
struct ProjectAsksTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("asks-\(UUID().uuidString)", isDirectory: true)

    /// A stand-in for Claude Code that prints `result` as its answer.
    func claude(answering result: String) throws -> URL {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent("claude")
        try Data("""
        #!/bin/sh
        cat >/dev/null
        printf '%s' '{"is_error":false,"result":"\(result)","session_id":"s"}'
        """.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }

    func settled(_ asks: ProjectAsks, in project: String) async throws {
        for _ in 0..<200 {
            if !asks.isRunning(in: project) { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        Issue.record("the question never settled")
    }

    @Test func anAnswerStaysUnseenUntilItsProjectIsLookedAt() async throws {
        let asks = ProjectAsks(root: root.appendingPathComponent("work", isDirectory: true))
        let project = root.path
        asks.ask("这个字段在哪用到？", in: project, claude: try claude(answering: "在 Store 里"))
        #expect(asks.isRunning(in: project))
        #expect(!asks.hasUnseen(in: project))

        try await settled(asks, in: project)
        #expect(asks.asks(in: project).first?.state == .answered("在 Store 里"))
        #expect(asks.hasUnseen(in: project))
        #expect(!asks.hasUnseen(in: "/elsewhere"))

        asks.markSeen(in: project)
        #expect(!asks.hasUnseen(in: project))
    }
}
