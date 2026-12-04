import Foundation
import Testing
@testable import BellCore

struct ReportMaterialTests {
    private let shanghai = TimeZone(identifier: "Asia/Shanghai")!
    /// Friday 2026-11-27, 10:00 in Shanghai.
    private var friday: Date { Date(timeIntervalSince1970: 1_795_744_800) }
    private var week: DateInterval { WeeklyPeriod.thisWeek.interval(now: friday, timeZone: shanghai) }

    private func item(_ id: String, root: String, title: String, prompt: String, at: Date? = nil) -> WeeklyMaterial.Item {
        WeeklyMaterial.Item(root: root, project: (root as NSString).lastPathComponent, branch: nil, title: title,
                            turns: [ConversationTurn(prompt: prompt, reply: "好了", at: at ?? friday)], sessionID: id)
    }

    private var sessions: WeeklyMaterial {
        WeeklyMaterial(items: [
            item("s1", root: "/work/robot", title: "分片上传", prompt: "加上分片上传"),
            item("s2", root: "/work/robot", title: "修文案", prompt: "改一下按钮文案"),
        ])
    }

    private var task: DevTask {
        let workspace = TaskWorkspace(sessionID: "s1", directory: "/work/robot",
                                      project: ProjectInfo(root: "/work/robot", branch: "feat/share"), at: friday)
        return DevTask(title: "照片分享", status: .inProgress,
                       deliveries: [TaskDelivery(repository: "robot", summary: "## 改了什么\n分片上传")], createdAt: friday)
            .linking(workspace)
            .addingIssue(TaskIssue(title: "大图超时", detail: "", source: .bug, createdAt: friday))
            .updatingIssue(1) { $0.resolved(with: "改成 2 MB 分片", at: self.friday) }
    }

    @Test func withoutTasksOrReviewsItIsTheSessionsAsBefore() {
        let material = ReportMaterial(interval: week, sessions: sessions, tasks: [], reviews: [])
        #expect(material.rendered(timeZone: shanghai) == sessions.rendered(timeZone: shanghai))
    }

    @Test func linkedSessionsGoUnderTheirTaskOnce() {
        let text = ReportMaterial(interval: week, sessions: sessions, tasks: [task], reviews: [])
            .rendered(timeZone: shanghai)
        #expect(text.hasPrefix("## 任务：照片分享（进行中）"))
        #expect(text.contains("小结：## 改了什么 分片上传"))
        #expect(text.contains("- 大图超时（已解决）：改成 2 MB 分片"))
        #expect(text.components(separatedBy: "加上分片上传").count == 2)
        // The other session stays under its project, after the tasks.
        let project = try! #require(text.range(of: "## 项目：robot"))
        #expect(text.range(of: "改一下按钮文案")!.lowerBound > project.lowerBound)
        #expect(text.range(of: "加上分片上传")!.lowerBound < project.lowerBound)
    }

    @Test func sourcesCanBeLeftOut() {
        let review = ReviewedWork(record: ReviewRecord(
            id: "r", plan: nil, repository: "/work/robot", sourceBranch: "feat/x", targetBranch: "main",
            finishedAt: friday), report: "## Review\n- 审查范围 feat/x → main\n\n没有问题")
        let material = ReportMaterial(interval: week, sessions: sessions, tasks: [task], reviews: [review])
        #expect(material.count(of: .tasks) == 1 && material.count(of: .reviews) == 1)
        let onlyTasks = material.rendered(sources: [.tasks], timeZone: shanghai)
        #expect(onlyTasks.contains("## 任务：照片分享"))
        #expect(!onlyTasks.contains("问："))
        #expect(!onlyTasks.contains("审查"))
        let onlyReviews = material.rendered(sources: [.reviews], timeZone: shanghai)
        #expect(onlyReviews == "## 我做的代码审查\n- 11月27日 审查 robot feat/x → main\n  结论：没有问题")
    }

    @Test func quietTasksAreLeftOut() {
        let idle = DevTask(title: "没动过", createdAt: friday)
        #expect(ReportMaterial(interval: week, sessions: sessions, tasks: [idle], reviews: []).tasks.isEmpty)
    }

    @Test func monthsRunFirstToLastDay() {
        let month = WeeklyPeriod.thisMonth.interval(now: friday, timeZone: shanghai)
        #expect(WeeklyPeriod.days(month, timeZone: shanghai) == "11月1日 – 11月30日")
        let last = WeeklyPeriod.lastMonth.interval(now: friday, timeZone: shanghai)
        #expect(WeeklyPeriod.days(last, timeZone: shanghai) == "10月1日 – 10月31日")
        let weeks = WeeklyPeriod.weeks(in: month, timeZone: shanghai)
        #expect(weeks.map { WeeklyPeriod.days($0, timeZone: shanghai) }
            == ["11月1日 – 11月1日", "11月2日 – 11月8日", "11月9日 – 11月15日", "11月16日 – 11月22日",
                "11月23日 – 11月29日", "11月30日 – 11月30日"])
        #expect(WeeklyPeriod.thisMonth.kind == "月报" && WeeklyPeriod.lastWeek.kind == "周报")
    }

    @Test func monthUsesWeeklyReportsAndFillsTheOtherWeeksFromSessions() throws {
        let month = WeeklyPeriod.thisMonth.interval(now: friday, timeZone: shanghai)
        let early = Date(timeIntervalSince1970: 1_794_016_800) // Sat 2026-11-07, Shanghai
        let material = WeeklyMaterial(items: [
            item("s1", root: "/work/robot", title: "分片上传", prompt: "加上分片上传"),
            item("s3", root: "/work/robot", title: "早先", prompt: "第二周的事", at: early),
        ])
        let lastWeek = WeeklyPeriod.thisWeek.interval(now: friday, timeZone: shanghai)
        let outcome = WeeklyOutcome(report: "", sessionID: nil, workspace: URL(fileURLWithPath: "/tmp/w"))
        let record = WeeklyRecord(id: "w", period: .thisWeek, interval: lastWeek, model: .recommended,
                                  material: WeeklyMaterial(items: []), outcome: outcome, startedAt: friday,
                                  finishedAt: friday.addingTimeInterval(3600))
        let monthly = MonthlyMaterial(interval: month, sessions: material, tasks: [task], reviews: [],
                                      reports: [(record, "1. 本周工作进展：\n   a. 照片分享上线")], timeZone: shanghai)
        #expect(monthly.reportCount == 1)
        let text = monthly.rendered(timeZone: shanghai)
        #expect(text.contains("## 任务：照片分享"))
        #expect(text.contains("## 11月23日 – 11月29日 的周报\n\n1. 本周工作进展："))
        #expect(text.contains("## 11月2日 – 11月8日（这周没有周报，以下是会话记录）\n\n### 项目：robot"))
        #expect(text.contains("第二周的事"))
        // The week with a report is not filled from sessions before it as well.
        #expect(!text.contains("加上分片上传"))

        // Work after the report was written still counts.
        let later = item("s4", root: "/work/robot", title: "周末", prompt: "周六修的bug",
                         at: friday.addingTimeInterval(86_400))
        let withLater = MonthlyMaterial(interval: month, sessions: WeeklyMaterial(items: material.items + [later]),
                                        tasks: [], reviews: [], reports: [(record, "周报正文")], timeZone: shanghai)
        #expect(withLater.rendered(timeZone: shanghai).contains("周报写完以后这周还有这些会话"))
        #expect(withLater.rendered(timeZone: shanghai).contains("周六修的bug"))
    }

    @Test func aWeeklyReportRunningIntoAnotherMonthIsNotUsed() {
        let december = Date(timeIntervalSince1970: 1_796_436_000) // Wed 2026-12-02, Shanghai
        let month = WeeklyPeriod.thisMonth.interval(now: december, timeZone: shanghai)
        let crossing = WeeklyPeriod.thisWeek.interval(now: december, timeZone: shanghai) // 11/30 – 12/6
        let outcome = WeeklyOutcome(report: "", sessionID: nil, workspace: URL(fileURLWithPath: "/tmp/w"))
        let record = WeeklyRecord(id: "w", period: .thisWeek, interval: crossing, model: .recommended,
                                  material: WeeklyMaterial(items: []), outcome: outcome, startedAt: december)
        let first = WeeklyPeriod.weeks(in: month, timeZone: shanghai)[0]
        #expect(MonthlyMaterial.report(for: first, in: month, among: [record]) == nil)
    }

    @Test func findingsThatStartWithAListAreKept() {
        let report = "## Review\n- 审查范围 feat/x → main\n- 源提交 abc\n\n- **P1** 重试没有上限\n- **P2** 命名"
        #expect(ReviewedWork.withoutHeader(report) == "- **P1** 重试没有上限\n- **P2** 命名")
    }
}

private extension ReviewRecord {
    init(id: String, plan: ReviewPlan?, repository: String, sourceBranch: String, targetBranch: String, finishedAt: Date) {
        let json = """
        {"id":"\(id)","repository":"\(repository)","sourceBranch":"\(sourceBranch)","targetBranch":"\(targetBranch)",
         "head":"abc","model":"","focus":"","startedAt":"2026-11-27T02:00:00Z",
         "finishedAt":"\(ISO8601DateFormatter().string(from: finishedAt))","checkout":"/tmp/c"}
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self = try! decoder.decode(ReviewRecord.self, from: Data(json.utf8))
    }
}

struct RecordQuestionTests {
    @Test func promptComesBeforeTheAddedFolders() {
        let root = URL(fileURLWithPath: "/data/Tasks")
        let weekly = URL(fileURLWithPath: "/data/Weekly Reports")
        let arguments = RecordQuestion.arguments(question: "导出超时怎么解决的", taskRoot: root, others: [weekly])
        #expect(arguments.count == 3)
        #expect(arguments[0].contains("每个子文件夹是一个开发任务"))
        #expect(arguments[0].hasSuffix("我的问题：导出超时怎么解决的"))
        #expect(arguments[0].contains("`/data/Weekly Reports`"))
        #expect(Array(arguments[1...]) == ["--add-dir", "/data/Weekly Reports"])
        #expect(RecordQuestion.arguments(question: "x", taskRoot: root, others: []).count == 1)
    }
}
