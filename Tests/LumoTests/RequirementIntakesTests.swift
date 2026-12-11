import BellCore
import Foundation
import Testing
@testable import Lumo

@MainActor
struct RequirementIntakesTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("intakes-\(UUID().uuidString)", isDirectory: true)

    /// A stand-in for Claude Code that prints `result` as its answer.
    func claude(_ name: String, answering result: String) throws -> URL {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent(name)
        try Data("""
        #!/bin/sh
        cat >/dev/null
        printf '%s' '{"is_error":false,"result":"\(result)","session_id":"s"}'
        """.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }

    func settled(_ intakes: RequirementIntakes, _ id: UUID) async throws {
        for _ in 0..<200 {
            if intakes.phase(of: id) == nil || intakes.phase(of: id)?.failed == true { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        Issue.record("the intake never settled")
    }

    @Test func theWordsAreInTheListAtOnceThenClaudeWritesThemUp() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = RequirementStore(root: root.appendingPathComponent("Requirements"))
        store.load(watching: false)
        let intakes = RequirementIntakes(root: root.appendingPathComponent("work"))
        let good = try claude("good", answering: #"{\"items\":[{\"title\":\"自定义唤醒词\",\"kind\":\"bug\",\"background\":\"想换唤醒词\"}]}"#)

        let made = intakes.start("用户想自己改唤醒词", requirements: store, claude: good)
        #expect(made.title == "用户想自己改唤醒词")
        #expect(made.needsTidying)
        #expect(made.status == .new)
        try await settled(intakes, made.id)

        let written = try #require(store.requirement(made.id))
        #expect(intakes.phase(of: made.id) == nil)
        #expect(written.title == "自定义唤醒词")
        #expect(written.kind == .bug)
        #expect(written.body.background == "想换唤醒词")
        #expect(!written.needsTidying)
        #expect(written.events.last?.text == "Claude 整理完成")
        #expect(store.original(of: written.sources[0], in: written) == "用户想自己改唤醒词")
    }

    @Test func aFailureKeepsTheWordsAndCanBeRetried() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = RequirementStore(root: root.appendingPathComponent("Requirements"))
        store.load(watching: false)
        let intakes = RequirementIntakes(root: root.appendingPathComponent("work"))
        let vague = try claude("vague", answering: "好的")

        let made = intakes.start("导出报表", requirements: store, claude: vague)
        try await settled(intakes, made.id)
        #expect(intakes.phase(of: made.id)?.failed == true)
        #expect(store.requirement(made.id)?.title == "导出报表")

        let good = try claude("good", answering: #"{\"items\":[{\"title\":\"按月导出报表\"}]}"#)
        intakes.retry(made.id, requirements: store, claude: good)
        try await settled(intakes, made.id)
        #expect(intakes.phase(of: made.id) == nil)
        #expect(store.requirement(made.id)?.title == "按月导出报表")

        // Dismissing a failure leaves the requirement as it is.
        let again = intakes.start("再来一条", requirements: store, claude: vague)
        try await settled(intakes, again.id)
        intakes.dismiss(again.id)
        #expect(intakes.phase(of: again.id) == nil)
        #expect(store.requirement(again.id)?.needsTidying == true)
    }

    @Test func whatTheUserChangesMeanwhileIsNotOverwritten() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = RequirementStore(root: root.appendingPathComponent("Requirements"))
        store.load(watching: false)
        let intakes = RequirementIntakes(root: root.appendingPathComponent("work"))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let slow = root.appendingPathComponent("slow")
        try Data("""
        #!/bin/sh
        cat >/dev/null
        sleep 1
        printf '%s' '{"is_error":false,"result":"{\\"items\\":[{\\"title\\":\\"Claude 的标题\\"}]}","session_id":"s"}'
        """.utf8).write(to: slow)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: slow.path)

        let made = intakes.start("导出报表", requirements: store, claude: slow)
        store.update(made.id) { requirement in
            var next = requirement
            next.priority = .p0
            return next
        }
        try await settled(intakes, made.id)
        #expect(intakes.phase(of: made.id)?.failed == true)
        #expect(store.requirement(made.id)?.title == "导出报表")
        #expect(store.requirement(made.id)?.priority == .p0)
    }
}
