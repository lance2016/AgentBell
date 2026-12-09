import Foundation
import Testing
@testable import BellCore

struct TaskMilestoneTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }

    private func day(_ text: String) -> Date {
        TaskMilestone.dayFormatter.date(from: text)!
    }

    /// 2026-12-03 at the given hour, local time.
    private func at(_ hour: Int, on text: String = "2026-12-03") -> Date {
        calendar.date(byAdding: .hour, value: hour, to: day(text))!
    }

    @Test func taskDocumentKeepsMilestonesInTheirOwnSection() {
        let task = DevTask(title: "照片分享", note: "背景", nextStep: "联调接口",
                           milestones: [TaskMilestone(name: "提测", day: day("2026-12-05")),
                                        TaskMilestone(name: "上线", day: day("2026-12-12"))],
                           createdAt: Date())
        let text = TaskDocument.render(task)
        #expect(text == """
        # 照片分享

        ## 时间节点

        - 提测：2026-12-05
        - 上线：2026-12-12

        ## 下一步

        联调接口

        ## 说明

        背景

        """)
        let parts = TaskDocument.parse(text)
        #expect(parts.milestones == task.milestones)
        #expect(parts.nextStep == "联调接口")
        #expect(parts.note == "背景")
    }

    @Test func noMilestonesWritesNoSection() {
        let text = TaskDocument.render(DevTask(title: "小改动", createdAt: Date()))
        #expect(!text.contains("时间节点"))
        #expect(TaskDocument.parse(text).milestones.isEmpty)
    }

    @Test func handWrittenLinesAreReadLeniently() {
        let parts = TaskDocument.parse("""
        # 照片分享

        ## 时间节点

        - 联调: 2026-12-01
        * 提测：2026-12-05
        - 上线：下周三

        ## 下一步

        写测试
        """)
        #expect(parts.milestones.map(\.name) == ["联调", "提测"])
        #expect(parts.nextStep == "写测试")
        // Not a date: kept, in the note.
        #expect(parts.note == "- 上线：下周三")
    }

    @Test func countdownSaysHowFarOff() {
        let milestone = TaskMilestone(name: "提测", day: day("2026-12-05"))
        #expect(milestone.countdown(from: at(23), calendar: calendar) == "还有 2 天")
        #expect(milestone.countdown(from: at(10, on: "2026-12-04"), calendar: calendar) == "明天")
        #expect(milestone.countdown(from: at(0, on: "2026-12-05"), calendar: calendar) == "今天")
        #expect(milestone.countdown(from: at(8, on: "2026-12-07"), calendar: calendar) == "已过 2 天")
    }

    @Test func listShowsTheNearestAheadOrTheLastPassed() {
        let task = DevTask(title: "照片分享", status: .inProgress,
                           milestones: [TaskMilestone(name: "上线", day: day("2026-12-12")),
                                        TaskMilestone(name: "联调", day: day("2026-12-01")),
                                        TaskMilestone(name: "提测", day: day("2026-12-05"))],
                           createdAt: Date())
        #expect(task.headlineMilestone(now: at(10), calendar: calendar)?.name == "提测")
        #expect(task.headlineMilestone(now: at(10, on: "2026-12-20"), calendar: calendar)?.name == "上线")
        var done = task
        done.status = .done
        #expect(done.headlineMilestone(now: at(10), calendar: calendar) == nil)
    }

    @Test func remindsTheDayBeforeAndOnTheDayFromNine() {
        let task = DevTask(title: "照片分享", status: .inProgress,
                           milestones: [TaskMilestone(name: "提测", day: day("2026-12-04")),
                                        TaskMilestone(name: "上线", day: day("2026-12-03")),
                                        TaskMilestone(name: "联调", day: day("2026-12-10"))],
                           createdAt: Date())
        #expect(MilestoneReminder.due(tasks: [task], now: at(8), sent: [], calendar: calendar).isEmpty)
        let due = MilestoneReminder.due(tasks: [task], now: at(9), sent: [], calendar: calendar)
        #expect(due.map(\.title) == ["明天提测", "今天上线"])
        #expect(due.allSatisfy { $0.body == "照片分享" && $0.taskID == task.id })
        // Each goes out once.
        let again = MilestoneReminder.due(tasks: [task], now: at(15), sent: Set(due.map(\.key)), calendar: calendar)
        #expect(again.isEmpty)
    }

    @Test func doneTasksAreNotReminded() {
        let task = DevTask(title: "照片分享", status: .done,
                           milestones: [TaskMilestone(name: "提测", day: day("2026-12-03"))], createdAt: Date())
        #expect(MilestoneReminder.due(tasks: [task], now: at(10), sent: [], calendar: calendar).isEmpty)
    }

    @Test func pausedAndCancelledTasksAreNotRemindedNorShowADeadline() {
        for status in [DevTask.Status.paused, .cancelled] {
            let task = DevTask(title: "照片分享", status: status, deadline: day("2026-12-03"),
                               milestones: [TaskMilestone(name: "提测", day: day("2026-12-03"))], createdAt: Date())
            #expect(MilestoneReminder.due(tasks: [task], now: at(10), sent: [], calendar: calendar).isEmpty)
            #expect(task.deadlineLabel(from: at(10), calendar: calendar) == nil)
            #expect(task.headlineMilestone(now: at(10), calendar: calendar) == nil)
        }
    }

    @Test func movingAMilestoneRemindsAgain() {
        var task = DevTask(title: "照片分享", status: .inProgress,
                           milestones: [TaskMilestone(name: "提测", day: day("2026-12-03"))], createdAt: Date())
        let first = MilestoneReminder.due(tasks: [task], now: at(10), sent: [], calendar: calendar)
        task.milestones[0].day = day("2026-12-04")
        let moved = MilestoneReminder.due(tasks: [task], now: at(10), sent: Set(first.map(\.key)), calendar: calendar)
        #expect(moved.map(\.title) == ["明天提测"])
    }

    @Test func oldKeysAreStale() {
        let task = UUID()
        let old = MilestoneReminder.key(task: task, milestone: TaskMilestone(name: "提测", day: day("2026-11-20")), days: 0)
        let recent = MilestoneReminder.key(task: task, milestone: TaskMilestone(name: "上线", day: day("2026-12-02")), days: 1)
        #expect(MilestoneReminder.stale([old, recent, "garbage"], now: at(10), calendar: calendar) == [old, "garbage"])
    }

    @Test func archiveReadsMilestonesBack() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = TaskArchive(root: root) { try FileManager.default.removeItem(at: $0) }
        let task = DevTask(title: "照片分享", milestones: [TaskMilestone(name: "提测", day: day("2026-12-05"))],
                           createdAt: Date())
        _ = try archive.save(task, over: nil)
        #expect(archive.load().tasks.first?.task.milestones == task.milestones)
    }
}

extension TaskMilestoneTests {
    @Test func oddNamesKeepTheirKeysFresh() {
        let task = UUID()
        for name in ["", "联调|二期"] {
            let key = MilestoneReminder.key(task: task, milestone: TaskMilestone(name: name, day: day("2026-12-03")), days: 0)
            #expect(MilestoneReminder.stale([key], now: at(10), calendar: calendar).isEmpty)
        }
    }

    @Test func anEmptyNameStaysAMilestone() {
        let task = DevTask(title: "t", milestones: [TaskMilestone(name: "", day: day("2026-12-05"))], createdAt: Date())
        let parts = TaskDocument.parse(TaskDocument.render(task))
        #expect(parts.milestones == task.milestones)
        #expect(parts.note.isEmpty)
    }

    @Test func theDayIsACalendarDayNotAnInstant() {
        var milestone = TaskMilestone(name: "提测", day: day("2026-12-05"))
        // Set from an instant late in the day, it is still that day.
        milestone.day = calendar.date(byAdding: .hour, value: 23, to: day("2026-12-06"))!
        #expect(milestone.line == "- 提测：2026-12-06")
    }
}
