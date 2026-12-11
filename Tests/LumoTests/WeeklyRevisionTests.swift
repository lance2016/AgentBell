@testable import BellCore
import Foundation
import Testing
@testable import Lumo

/// 按要求重写 is tracked by the store: under way while away from the page, its answer
/// written to the file and announced, so the page reads it rather than saving old text on top.
@MainActor
struct WeeklyRevisionTests {
    @Test func aRewriteIsUnderWayUntilItsAnswerIsInTheFile() async throws {
        let (archive, record) = try Self.saved("初稿")
        let revisions = WeeklyRevisions(archive: archive)
        let gate = Gate()

        let rewrite = Task {
            try await revisions.revise(record, from: "初稿，我改过") { text in
                await gate.wait()
                return text + "（更简洁）"
            }
        }
        for _ in 0..<100 where !revisions.running.contains(record.id) { await Task.yield() }
        #expect(revisions.running.contains(record.id))
        #expect(revisions.landed[record.id] == nil)

        await gate.open()
        try await rewrite.value

        #expect(!revisions.running.contains(record.id))
        #expect(archive.report(record) == "初稿，我改过（更简洁）")
        #expect(revisions.originals[record.id] == "初稿，我改过")
        #expect(revisions.landed[record.id] == 1)
    }

    @Test func aFailedRewriteLeavesTheFileAndNothingToRestore() async throws {
        let (archive, record) = try Self.saved("初稿")
        let revisions = WeeklyRevisions(archive: archive)

        await #expect(throws: CancellationError.self) {
            try await revisions.revise(record, from: "初稿") { _ in throw CancellationError() }
        }

        #expect(revisions.running.isEmpty)
        #expect(archive.report(record) == "初稿")
        #expect(revisions.originals[record.id] == nil)
        #expect(revisions.landed[record.id] == nil)
    }

    @Test func restoringPutsTheTextBackInTheFile() async throws {
        let (archive, record) = try Self.saved("初稿")
        let revisions = WeeklyRevisions(archive: archive)
        try await revisions.revise(record, from: "初稿") { _ in "短稿" }

        try revisions.restore(record)

        #expect(archive.report(record) == "初稿")
        #expect(revisions.originals[record.id] == nil)
        #expect(revisions.landed[record.id] == 2)
    }

    private static func saved(_ report: String) throws -> (WeeklyArchive, WeeklyRecord) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let archive = WeeklyArchive(root: root)
        let outcome = WeeklyOutcome(report: report, sessionID: nil, workspace: URL(fileURLWithPath: "/tmp/w"))
        let record = WeeklyRecord(id: UUID().uuidString, period: .thisWeek, interval: WeeklyPeriod.thisWeek.interval(),
                                  model: .recommended, material: WeeklyMaterial(items: []), outcome: outcome,
                                  startedAt: Date())
        return (archive, try archive.save(record, report: report))
    }
}

/// Holds a rewrite until the test lets it finish.
private actor Gate {
    private var opened = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if opened { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func open() {
        opened = true
        waiting.forEach { $0.resume() }
        waiting = []
    }
}
