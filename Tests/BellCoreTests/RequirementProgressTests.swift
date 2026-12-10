import Foundation
import Testing
@testable import BellCore

struct RequirementProgressTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func requirement(_ number: Int, _ status: Requirement.Status, updated: TimeInterval = 0,
                             tasks: [UUID] = [], reason: String = "") -> Requirement {
        var requirement = Requirement(number: number, title: "需求 \(number)", status: status,
                                      reporter: RequirementPerson(name: "测试员", feishuOpenID: "ou_test"),
                                      taskIDs: tasks, rejectReason: reason, createdAt: now.addingTimeInterval(-90 * 86400))
        requirement.updatedAt = now.addingTimeInterval(-updated)
        return requirement
    }

    @Test func onlyTakingOnFinishingAndTurningDownAreNews() {
        #expect(RequirementProgress.isNews(from: .new, to: .accepted))
        #expect(RequirementProgress.isNews(from: .accepted, to: .done))
        #expect(RequirementProgress.isNews(from: .new, to: .rejected))
        #expect(RequirementProgress.isNews(from: .done, to: .accepted))
        #expect(!RequirementProgress.isNews(from: .draft, to: .new))
        #expect(!RequirementProgress.isNews(from: .new, to: .withdrawn))
        #expect(!RequirementProgress.isNews(from: .accepted, to: .new))
        #expect(!RequirementProgress.isNews(from: .accepted, to: .accepted))
    }

    @Test func theNoticeSaysTheStatusTheReasonAndTheTaskButNotItsTitle() throws {
        let day = try #require(Calendar.current.date(byAdding: .day, value: 3, to: now))
        let task = DevTask(title: "内部任务名", status: .inProgress, milestones: [TaskMilestone(name: "提测", day: day)], createdAt: now)
        let accepted = RequirementProgress.notice(requirement(12, .accepted, tasks: [task.id]), tasks: [task], now: now)
        let text = accepted.blocks.joined(separator: "\n")
        #expect(accepted.title == "需求已接受")
        #expect(text.contains("**R-0012** 需求 12：已接受"))
        #expect(text.contains("开发任务：进行中 · 提测"))
        #expect(text.contains("还有 3 天"))
        #expect(!text.contains("内部任务名"))
        let rejected = RequirementProgress.notice(requirement(3, .rejected, reason: "重复了"), tasks: [], now: now)
        #expect(rejected.blocks.joined().contains("原因：重复了"))
    }

    @Test func theListPutsOpenOnesFirstAndDropsOldAndWithdrawn() {
        let list = RequirementProgress.list([
            requirement(1, .done, updated: 40 * 86400),
            requirement(2, .done, updated: 86400),
            requirement(3, .withdrawn),
            requirement(4, .new),
            requirement(5, .draft),
            requirement(6, .rejected, updated: 3600, reason: "以后再说"),
        ], tasks: { _ in nil }, now: now)
        let codes = list.blocks.map { String($0.prefix(10)) }
        #expect(codes == ["**R-0005**", "**R-0004**", "**R-0006**", "**R-0002**"])
        #expect(list.blocks[0].contains("草稿，等你提交"))
        #expect(list.blocks[2].contains("原因：以后再说"))
    }

    @Test func theListIsCappedAndSaysWhatIsLeft() {
        let many = (1...13).map { requirement($0, .new) }
        let list = RequirementProgress.list(many, tasks: { _ in nil }, now: now)
        #expect(list.blocks.count == RequirementProgress.listLimit)
        #expect(list.note == "还有 3 条更早的没列出")
        let empty = RequirementProgress.list([requirement(1, .withdrawn)], tasks: { _ in nil }, now: now)
        #expect(empty.tone == .grey)
    }

    @Test func myRequirementsIsACommandAndAMenuButton() {
        #expect(RemoteCommand.parse("我的需求") == .myRequirements)
        #expect(RemoteCommand.parse(" 我的需求？") == .myRequirements)
        #expect(RemoteCommand.parse("我的需求做到哪了") == .none)
        #expect(RemoteCommand.myRequirements.capability == .requirements)
        let card = RemoteReport.helpCard(for: [.requirements, .chat])
        #expect(card.buttons.compactMap { MenuCommand.parse($0.value) } == [.requirement, .myRequirements])
    }
}
