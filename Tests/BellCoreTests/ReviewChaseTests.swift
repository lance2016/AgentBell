import Foundation
import Testing
@testable import BellCore

struct ReviewChaseTests {
    private let zhangsan = ReviewChase.Reviewer(username: "zhangsan", name: "张三", approved: false)
    private let lisi = ReviewChase.Reviewer(username: "lisi", name: "李四", approved: false)
    private let lisiApproved = ReviewChase.Reviewer(username: "lisi", name: "李四", approved: true)
    private let me = ReviewChase.Reviewer(username: "wangwu", name: "王五", approved: false)

    private func request(_ iid: Int, _ reviewers: [ReviewChase.Reviewer], head: String = "abc1234") -> ReviewChase.Request {
        ReviewChase.Request(url: "https://git.example.com/team/app/-/merge_requests/\(iid)", iid: iid, title: "MR \(iid)",
                            head: head, reviewers: reviewers)
    }

    // MARK: Command

    @Test func recognisesWholeMessagesOnly() {
        for text in ["催审查", "帮我催一下", "帮我催一下！", " 催一下 review ", "催 Review。"] {
            #expect(RemoteCommand.parse(text) == .chase, "\(text)")
        }
        for text in ["催一下张三", "帮我催一下进度", "催审查 https://git.example.com/a/b/-/merge_requests/1"] {
            #expect(RemoteCommand.parse(text) != .chase, "\(text)")
        }
    }

    @Test func menuButtonIsForAdminsOnly() {
        #expect(MenuCommand.chase.capability == .sessions)
        let member = RemoteReport.helpCard(for: [.review, .chat])
        #expect(!member.buttons.contains { $0.text == "催审查" })
        let admin = RemoteReport.helpCard(for: RemoteCapability.effective([.review], isAdmin: true))
        #expect(admin.buttons.contains { $0.text == "催审查" })
    }

    // MARK: Plan

    @Test func groupsMergeRequestsByReviewerAndSkipsApprovedAndSelf() {
        let groups = ReviewChase.plan([request(1, [zhangsan, lisiApproved, me]), request(2, [zhangsan, lisi])], me: ["wangwu"])
        #expect(groups.map(\.reviewer.username) == ["lisi", "zhangsan"])
        #expect(groups[0].requests.map(\.iid) == [2])
        #expect(groups[1].requests.map(\.iid) == [1, 2])
        #expect(groups.allSatisfy { $0.canSend })
    }

    @Test func leavesOutWhatTheReviewerDealtWith() {
        let groups = ReviewChase.plan([request(1, [zhangsan]), request(2, [zhangsan])]) { request, reviewer in
            request.iid == 1 && reviewer.username == "zhangsan"
        }
        #expect(groups.first?.requests.map(\.iid) == [2])
        #expect(ReviewChase.plan([request(1, [zhangsan])]) { _, _ in true }.isEmpty)
    }

    @Test func waitsAfterARecentReminder() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let first = request(1, [zhangsan])
        let sent = [NudgeNote(mergeRequest: first.url, person: ReviewChase.key(of: "zhangsan"), at: now.addingTimeInterval(-600))]
        let groups = ReviewChase.plan([first, request(2, [zhangsan, lisi])], sent: sent, now: now)
        let zhang = groups.first { $0.reviewer.username == "zhangsan" }
        #expect(zhang?.nextAllowed == now.addingTimeInterval(-600 + NudgePolicy.cooldown))
        #expect(groups.first { $0.reviewer.username == "lisi" }?.canSend == true)
        // A LAN nudge goes by device and does not hold the Feishu one back.
        let lan = [NudgeNote(mergeRequest: first.url, person: "device-1", at: now)]
        #expect(ReviewChase.plan([first], sent: lan, now: now).first?.canSend == true)
    }

    // MARK: Email

    @Test func emailIsUsernameAtDomainUnlessSetByHand() {
        let overrides = ReviewChase.parseOverrides("ZhangSan zhang.san@example.com\nbad line\nlisi, li.si@example.com\nwho@x.com nobody@example.com")
        #expect(overrides == ["zhangsan": "zhang.san@example.com", "lisi": "li.si@example.com"])
        #expect(ReviewChase.email(of: "zhangsan", domain: "example.com", overrides: overrides) == "zhang.san@example.com")
        #expect(ReviewChase.email(of: "wangwu", domain: "@example.com ", overrides: overrides) == "wangwu@example.com")
        #expect(ReviewChase.email(of: "wangwu", domain: "", overrides: overrides) == nil)
        #expect(ReviewChase.email(of: "wangwu", domain: "example", overrides: [:]) == nil)
    }

    // MARK: GitLab

    @Test func readsTheListWithoutDraftsOrMergeRequestsWithoutReviewers() throws {
        let json = """
        [{"iid":1,"project_id":7,"title":"Fix\\nlogin","web_url":"https://git.example.com/team/app/-/merge_requests/1","sha":"abc1234",
          "draft":false,"reviewers":[{"username":"zhangsan","name":"张三"}]},
         {"iid":2,"project_id":7,"title":"WIP","web_url":"https://git.example.com/team/app/-/merge_requests/2","sha":"def",
          "draft":true,"reviewers":[{"username":"lisi","name":"李四"}]},
         {"iid":3,"project_id":7,"title":"Nobody","web_url":"https://git.example.com/team/app/-/merge_requests/3","sha":"ghi",
          "draft":false,"reviewers":[]}]
        """
        let listed = try #require(ReviewChase.decodeList(Data(json.utf8)))
        #expect(listed.count == 1)
        #expect(listed[0].projectID == 7)
        #expect(listed[0].request.title == "Fix login")
        #expect(listed[0].request.reviewers == [zhangsan])
    }

    @Test func readsReviewerStates() throws {
        let json = """
        [{"user":{"username":"zhangsan","name":"张三","state":"active"},"state":"unreviewed","created_at":"2026-12-01T00:00:00Z"},
         {"user":{"username":"lisi","name":"李四","state":"active"},"state":"approved","created_at":"2026-12-01T00:00:00Z"}]
        """
        #expect(ReviewChase.decodeReviewers(Data(json.utf8)) == [zhangsan, lisiApproved])
    }

    // MARK: Cards

    @Test func listOffersOnlyThoseWhoMayBeRemindedNow() throws {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let groups = [
            ReviewChase.Group(reviewer: lisi, requests: [request(2, [lisi])], nextAllowed: now.addingTimeInterval(600)),
            ReviewChase.Group(reviewer: zhangsan, requests: [request(1, [zhangsan]), request(2, [zhangsan])], nextAllowed: nil),
        ]
        let card = ChaseCards.list(groups, now: now)
        #expect(card.title == "2 人还没审你的 2 个 MR")
        #expect(card.blocks[0].contains("刚催过"))
        let form = try #require(card.form)
        guard case .choices(_, _, let options, let selected, _) = form.fields.first else {
            Issue.record("no people field")
            return
        }
        #expect(options.map(\.value) == ["zhangsan"])
        #expect(selected == ["zhangsan"])
        #expect(ChaseCards.list([]).form == nil)
    }

    @Test func reminderHasASeenButtonPerMergeRequest() {
        let card = ChaseCards.reminder(for: zhangsan, requests: [request(1, [zhangsan]), request(2, [zhangsan], head: "fff0000")],
                                       from: "王五")
        #expect(card.title == "请你审查 2 个 MR")
        #expect(card.blocks[0].contains("[!1 MR 1](https://git.example.com/team/app/-/merge_requests/1)"))
        #expect(card.buttons.map(\.text) == ["已看过 !1", "已看过 !2"])
        #expect(card.buttons[1].value == ["action": ChaseCards.Name.seen, "mr": "https://git.example.com/team/app/-/merge_requests/2",
                                          "head": "fff0000", "user": "zhangsan"])
    }

    @Test func emailRecipientUsesEmailIDType() {
        let send = FeishuAPI.sendRequest(.text("x"), to: .email("zhangsan@example.com"), uuid: "u", token: "t")
        #expect(send.url?.query == "receive_id_type=email")
    }
}
