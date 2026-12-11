import Foundation
import Testing
@testable import BellCore

struct MorningBriefTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }

    /// 2026-12-11 09:00 in Shanghai.
    private let morning = Date(timeIntervalSince1970: 1_796_950_800)

    private func at(_ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(bySettingHour: hour, minute: minute, second: 0, of: morning)!
    }

    private func content(meetings: MorningBrief.Meetings = .ready([]),
                         reviews: MorningBrief.Part<[AssignedMergeRequest]> = .ready([]),
                         owed: MorningBrief.Part<[ReviewChase.Group]> = .ready([]),
                         requirements: [Requirement] = []) -> MorningBrief.Content {
        .init(meetings: meetings, reviews: reviews, owed: owed, live: [], newRequirements: requirements, tasks: [], showContent: false)
    }

    @Test func dueOnWorkdaysFromTheStartForAFewHoursOnce() {
        let schedule = WorkSchedule.standard
        let today = MorningBrief.day(of: morning, calendar: calendar)
        #expect(today == "2026-12-11")
        #expect(!MorningBrief.isDue(now: at(8, 59), schedule: schedule, isWorkday: true, sentOn: nil, calendar: calendar))
        #expect(MorningBrief.isDue(now: at(9), schedule: schedule, isWorkday: true, sentOn: "2026-12-10", calendar: calendar))
        // The Mac woke up late in the morning: still worth it.
        #expect(MorningBrief.isDue(now: at(12, 59), schedule: schedule, isWorkday: true, sentOn: nil, calendar: calendar))
        #expect(!MorningBrief.isDue(now: at(13), schedule: schedule, isWorkday: true, sentOn: nil, calendar: calendar))
        #expect(!MorningBrief.isDue(now: at(10), schedule: schedule, isWorkday: true, sentOn: today, calendar: calendar))
        #expect(!MorningBrief.isDue(now: at(10), schedule: schedule, isWorkday: false, sentOn: nil, calendar: calendar))
    }

    @Test func theCardListsEachPart() {
        let request = AssignedMergeRequest(url: "https://gitlab.example.test/g/demo/-/merge_requests/42", iid: 42, project: "g/demo",
                                           title: "修登录", authorName: "李四", authorUsername: "lisi", head: "h",
                                           updatedAt: morning, isDraft: false)
        let mine = ReviewChase.Request(url: "https://gitlab.example.test/g/demo/-/merge_requests/7", iid: 7, title: "t", head: "h",
                                       reviewers: [])
        let group = ReviewChase.Group(reviewer: .init(username: "wangwu", name: "王五", approved: false), requests: [mine], nextAllowed: nil)
        let requirement = Requirement(number: 12, title: "导出 CSV", status: .new, createdAt: morning)
        let card = MorningBrief.card(content(meetings: .ready([.init(id: "a", title: "站会", start: at(9, 30), end: at(9, 45))]),
                                             reviews: .ready([request]), owed: .ready([group]), requirements: [requirement]),
                                     now: morning, calendar: calendar)
        #expect(card.title == "早报 · 12月11日 周五")
        #expect(card.blocks == [
            "**今天的会**（1 个）\n**09:30–09:45** · 站会",
            "**待你审查**（1 个）\n[!42 修登录](https://gitlab.example.test/g/demo/-/merge_requests/42) · demo · 李四",
            "**你的 MR 还在等**（1 人）\n王五：[!7](https://gitlab.example.test/g/demo/-/merge_requests/7)",
            "**会话**　没有要你处理或在跑的\n**需求**　1 个新需求等你看：R-0012 导出 CSV",
        ])
        #expect(card.buttons.map { $0.text } == ["催审查"])
    }

    @Test func emptyAndFailedPartsSaySo() {
        let card = MorningBrief.card(content(meetings: .notGranted, reviews: .failed("glab 没登录"), owed: .ready([])),
                                     now: morning, calendar: calendar)
        #expect(card.blocks[0].contains("还没授权看你的日历"))
        #expect(card.blocks[1] == "**待你审查**　没查到：glab 没登录")
        #expect(card.blocks[2] == "**你的 MR**　没有在等别人审的")
        #expect(card.buttons.isEmpty)
        #expect(MorningBrief.card(content(), now: morning, calendar: calendar).blocks[0] == "**今天的会**　没有")
    }
}
