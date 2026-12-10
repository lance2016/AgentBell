import Foundation
import Testing
@testable import BellCore

struct DraftReminderTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let reporter = RequirementPerson(name: "张三", feishuOpenID: "ou_test")

    func draft(_ number: Int, madeHoursAgo made: Double, changedHoursAgo changed: Double? = nil,
               reporter: RequirementPerson? = nil, status: Requirement.Status = .draft,
               remindedAt: Date? = nil) -> Requirement {
        Requirement(number: number, title: "导出", status: status, reporter: reporter ?? self.reporter,
                    remindedAt: remindedAt, createdAt: now.addingTimeInterval(-made * 3600),
                    updatedAt: now.addingTimeInterval(-(changed ?? made) * 3600))
    }

    @Test func remindsOnceADayAfterTheLastChange() {
        let requirements = [
            draft(1, madeHoursAgo: 25),
            draft(2, madeHoursAgo: 23),
            draft(3, madeHoursAgo: 48, changedHoursAgo: 2),
            draft(4, madeHoursAgo: 30, remindedAt: now.addingTimeInterval(-3600)),
            draft(5, madeHoursAgo: 30, status: .new),
            draft(6, madeHoursAgo: 30, reporter: RequirementPerson(name: "李四")),
            draft(7, madeHoursAgo: 7 * 24 + 1),
        ]
        #expect(DraftReminder.due(requirements, now: now).map(\.number) == [1])
    }

    @Test func aWeekOldDraftExpires() {
        #expect(DraftReminder.isExpired(draft(1, madeHoursAgo: 7 * 24), now: now))
        #expect(!DraftReminder.isExpired(draft(2, madeHoursAgo: 7 * 24 - 1), now: now))
        #expect(!DraftReminder.isExpired(draft(3, madeHoursAgo: 8 * 24, status: .new), now: now))
    }

    @Test func reminderIsTheDraftFormWithItsDeadline() {
        let requirement = draft(2, madeHoursAgo: 25)
        let card = RequirementCards.reminder(requirement)
        let text = card.blocks.joined(separator: "\n")
        #expect(card.title == "需求 R-0002 还没提交")
        #expect(card.form?.buttons.map(\.name) == [RequirementForm.submit, RequirementForm.cancel])
        #expect(card.form?.fields.first == .text(name: "title", label: "标题", value: "导出",
                                                 placeholder: "一句话说清要什么", required: true))
        #expect(text.contains("还缺：背景、期望、验收标准"))
        #expect(text.contains(RequirementCards.time(DraftReminder.withdrawsAt(requirement)) + " 前没提交"))
    }

    @Test func expiredCardFilesItAgainAsNew() {
        let card = RequirementCards.expired(draft(2, madeHoursAgo: 7 * 24))
        #expect(card.title == "需求 R-0002 已自动撤回")
        #expect(card.form?.buttons.map(\.name) == [RequirementForm.create])
        #expect(card.form?.fields.first == .text(name: "title", label: "标题", value: "导出",
                                                 placeholder: "一句话说清要什么", required: true))
    }

    @Test func remindedAtIsKept() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("drafts-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = RequirementArchive(root: root)
        let requirement = draft(9, madeHoursAgo: 30, remindedAt: now)
        try archive.write(requirement, previous: nil)
        #expect(archive.read().requirements.first?.requirement.remindedAt == now)
    }
}
