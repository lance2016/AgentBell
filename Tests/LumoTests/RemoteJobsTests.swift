import BellCore
import BellSupport
import Foundation
import Testing
@testable import Lumo

@MainActor
struct RemoteJobsTests {
    /// What the jobs did towards Feishu, in order.
    @MainActor
    final class Recorder {
        var replies: [(card: FeishuCard, to: String)] = []
        var sent: [(card: FeishuCard, to: String)] = []
        var settled: [(message: String, ok: Bool)] = []
        var admins = ["ou_admin"]
        /// The admins of another bot on the same Mac.
        var otherAdmins = ["ou_other_admin"]

        var outlet: RemoteJobs.Outlet {
            RemoteJobs.Outlet(
                admins: { $0 == "cli_a" ? self.admins : self.otherAdmins },
                mark: { "mark-\($0.messageID)" },
                settle: { message, _, ok in self.settled.append((message.messageID, ok)) },
                reply: { card, message, _ in
                    self.replies.append((card, message.messageID))
                    return true
                },
                send: { card, id, _ in
                    self.sent.append((card, id))
                    return true
                }
            )
        }
    }

    /// Lets a test hold a job's work until it says go.
    actor Latch {
        private var waiters: [CheckedContinuation<Void, Never>] = []
        private var open = false

        func wait() async {
            if open { return }
            await withCheckedContinuation { waiters.append($0) }
        }

        func release() {
            open = true
            waiters.forEach { $0.resume() }
            waiters = []
        }
    }

    private let recorder = Recorder()
    private let jobs = RemoteJobs()

    init() {
        jobs.outlet = recorder.outlet
    }

    private func message(_ id: String, from sender: String = "ou_member", kind: RemoteMessage.ChatKind = .group) -> RemoteMessage {
        RemoteMessage(messageID: id, chatID: kind == .group ? "oc_g" : "oc_d", chatKind: kind, senderID: sender, type: "text",
                      text: "问", mentionsBot: true, sentAt: Date(), bot: "cli_a")
    }

    private func request(_ id: String, from sender: String = "ou_member", kind: RemoteMessage.ChatKind = .group,
                         reviewed: Bool = true, work: @escaping @Sendable () async throws -> String = { "答案" }) -> RemoteJobs.Request {
        RemoteJobs.Request(title: "查日志", message: message(id, from: sender, kind: kind),
                           origin: JobOrigin(asker: "小王", place: kind == .group ? "群聊「测试群」" : "私聊", inGroup: kind == .group, text: "问"),
                           reviewed: reviewed) {
            RemoteJobs.Output(text: try await work(), note: "脚注")
        }
    }

    private func click(_ action: JobAction, by operatorID: String = "ou_admin", bot: String = "cli_a",
                       fromList: Bool = false) -> FeishuEvent.CardAction {
        let value = fromList ? action.value.merging(["from": "list"]) { first, _ in first } : action.value
        return FeishuEvent.CardAction(operatorID: operatorID, messageID: "om_card", chatID: "oc_d", value: value, bot: bot)
    }

    private func toast(_ data: Data?) throws -> String {
        let data = try #require(data)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        return (object["toast"] as? [String: Any])?["content"] as? String ?? ""
    }

    /// Waits until `condition` holds; a job's steps run on tasks of their own.
    private func eventually(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<400 where !condition() {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    // MARK: Answers

    @Test func anAdminInTheirOwnChatGetsTheAnswerStraightAway() async {
        #expect(await jobs.submit(request("om_1", from: "ou_admin", kind: .direct)) == nil)
        await eventually { !recorder.settled.isEmpty }
        #expect(recorder.replies.map(\.to) == ["om_1"])
        #expect(recorder.replies[0].card.blocks == ["答案"] && recorder.replies[0].card.note == "脚注")
        #expect(recorder.sent.isEmpty)
        #expect(recorder.settled.map(\.ok) == [true])
        #expect(jobs.lines.isEmpty)
    }

    @Test func anyoneElsesAnswerWaitsForAnAdminsClick() async throws {
        #expect(await jobs.submit(request("om_1")) == nil)
        await eventually { !recorder.sent.isEmpty }
        #expect(recorder.replies.isEmpty)
        #expect(recorder.sent.map(\.to) == ["ou_admin"] && recorder.sent[0].card.title == "确认后发出 · 查日志")
        #expect(jobs.lines.map(\.state) == [.review])
        let id = try #require(recorder.sent[0].card.buttons.compactMap { JobAction.parse($0.value) }.first?.id)

        #expect(try toast(jobs.handleCard(click(.send(id), by: "ou_member"))) == "只有管理员能处理")
        #expect(recorder.replies.isEmpty)
        #expect(try toast(jobs.handleCard(click(.send(id)))) == "已回复对方")
        await eventually { !recorder.settled.isEmpty }
        #expect(recorder.replies.map(\.to) == ["om_1"] && recorder.settled.map(\.ok) == [true])
        #expect(jobs.lines.isEmpty)
        #expect(try toast(jobs.handleCard(click(.send(id)))).contains("已经处理过了"))
    }

    @Test func anAnswerKeptBackStillTellsTheAsker() async throws {
        _ = await jobs.submit(request("om_1"))
        await eventually { !recorder.sent.isEmpty }
        let id = try #require(jobs.lines.first?.id)
        #expect(try toast(jobs.handleCard(click(.hold(id)))) == "不发了")
        await eventually { !recorder.settled.isEmpty }
        #expect(recorder.replies.map(\.card) == [JobCards.heldNote])
        #expect(recorder.settled.map(\.ok) == [false])
    }

    @Test func anAnswerNobodyCheckedCanBeDroppedFromTheList() async throws {
        _ = await jobs.submit(request("om_1"))
        await eventually { jobs.lines.first?.state == .review }
        let id = try #require(jobs.lines.first?.id)
        let data = try #require(jobs.handleCard(click(.hold(id), fromList: true)))
        // The list comes back, without the job.
        #expect(String(decoding: data, as: UTF8.self).contains("后台任务"))
        #expect(jobs.lines.isEmpty)
        await eventually { !recorder.settled.isEmpty }
        #expect(recorder.replies.map(\.card) == [JobCards.heldNote])
    }

    @Test func anotherBotsAdminNeitherSeesNorTouchesTheJob() async throws {
        _ = await jobs.submit(request("om_1"))
        await eventually { jobs.lines.first?.state == .review }
        let id = try #require(jobs.lines.first?.id)
        #expect(jobs.lines(of: "cli_a").count == 1 && jobs.lines(of: "cli_b").isEmpty)
        #expect(try toast(jobs.handleCard(click(.send(id), by: "ou_other_admin", bot: "cli_b"))) == "只有管理员能处理")
        #expect(try toast(jobs.handleCard(click(.hold(id), by: "ou_other_admin"))) == "只有管理员能处理")
        #expect(try toast(jobs.handleCard(click(.send(id), bot: "cli_b"))) == "只有管理员能处理")
        #expect(recorder.replies.isEmpty && jobs.lines.count == 1)
    }

    @Test func anUncheckedToolAnswersAMemberDirectly() async {
        _ = await jobs.submit(request("om_1", reviewed: false))
        await eventually { !recorder.settled.isEmpty }
        #expect(recorder.replies.map(\.to) == ["om_1"] && recorder.sent.isEmpty)
    }

    @Test func withoutAnAdminNothingThatNeedsACheckIsTaken() async {
        recorder.admins = []
        #expect(await jobs.submit(request("om_1"))?.contains("还没有管理员") == true)
        #expect(jobs.lines.isEmpty)
        #expect(await jobs.submit(request("om_2", reviewed: false)) == nil)
    }

    // MARK: Failures

    @Test func aFailureTellsTheAdminsWhyAndTheAskerOnlyThatItFailed() async {
        _ = await jobs.submit(request("om_1") { throw UserFacingError("读不到 /Users/someone/secret") })
        await eventually { !recorder.settled.isEmpty }
        #expect(recorder.sent.map(\.to) == ["ou_admin"])
        #expect(recorder.sent[0].card.blocks.joined().contains("读不到"))
        #expect(recorder.replies.map(\.card) == [JobCards.failedNote])
        #expect(recorder.settled.map(\.ok) == [false])
        #expect(jobs.lines.isEmpty)
    }

    @Test func anAdminsOwnFailureComesBackWithItsReason() async {
        _ = await jobs.submit(request("om_1", from: "ou_admin", kind: .direct) { throw UserFacingError("超时了") })
        await eventually { !recorder.settled.isEmpty }
        #expect(recorder.sent.isEmpty)
        #expect(recorder.replies.count == 1 && recorder.replies[0].card.blocks.joined().contains("超时了"))
    }

    // MARK: The line

    @Test func jobsRunOneAtATimeInTheOrderTheyCame() async {
        let latch = Latch()
        _ = await jobs.submit(request("om_1", from: "ou_admin", kind: .direct) {
            await latch.wait()
            return "一"
        })
        _ = await jobs.submit(request("om_2", from: "ou_admin", kind: .direct) { "二" })
        await eventually { jobs.lines.first?.state == .running }
        #expect(jobs.lines.map(\.state) == [.running, .queued])
        #expect(recorder.replies.isEmpty)
        await latch.release()
        await eventually { recorder.settled.count == 2 }
        #expect(recorder.replies.map(\.card.blocks) == [["一"], ["二"]])
    }

    @Test func anAdminStopsAJobThatWaitsInLine() async throws {
        let latch = Latch()
        _ = await jobs.submit(request("om_1", from: "ou_admin", kind: .direct) {
            await latch.wait()
            return "一"
        })
        _ = await jobs.submit(request("om_2") { "二" })
        await eventually { jobs.lines.first?.state == .running }
        let queued = try #require(jobs.lines.last?.id)
        #expect(try toast(jobs.handleCard(click(.cancel(queued), by: "ou_member"))) == "只有管理员能处理")
        #expect(try toast(jobs.handleCard(click(.cancel(queued)))) == "已取消")
        #expect(jobs.lines.count == 1)
        await latch.release()
        await eventually { recorder.settled.count == 2 }
        // The asker is told; the work never ran, so no admin was asked to check anything.
        #expect(recorder.replies.contains { $0.to == "om_2" && $0.card == JobCards.cancelledNote })
        #expect(recorder.sent.isEmpty)
        #expect(recorder.replies.contains { $0.to == "om_1" && $0.card.blocks == ["一"] })
        #expect(try toast(jobs.handleCard(click(.cancel(queued)))).contains("已经处理过了"))
    }

    @Test func aRunningJobIsStoppedAndSaysNothingMore() async throws {
        _ = await jobs.submit(request("om_1", from: "ou_admin", kind: .direct) {
            try await Task.sleep(for: .seconds(30))
            return "太晚了"
        })
        await eventually { jobs.lines.first?.state == .running }
        let id = try #require(jobs.lines.first?.id)
        #expect(try toast(jobs.handleCard(click(.cancel(id)))) == "已取消")
        await eventually { !recorder.settled.isEmpty }
        try? await Task.sleep(for: .milliseconds(50))
        // Whoever stopped their own job saw it on the card: no reply, only the mark.
        #expect(recorder.replies.isEmpty && recorder.sent.isEmpty)
        #expect(recorder.settled.map(\.ok) == [false] && jobs.lines.isEmpty)
        // The line moves on.
        _ = await jobs.submit(request("om_2", from: "ou_admin", kind: .direct) { "下一个" })
        await eventually { recorder.settled.count == 2 }
        #expect(recorder.replies.map(\.card.blocks) == [["下一个"]])
    }

    // MARK: Asking first

    @Test func aToolThatAsksFirstStartsOnlyOnItsAskersClick() async throws {
        let tool = CustomTool(title: "发测试包", trigger: "x", instruction: "y", access: .commands)
        let sent = await jobs.confirm(request("om_1", from: "ou_admin", kind: .direct)) { id, decided in
            tool.confirmCard(id: id, request: "打包", decided: decided)
        }
        #expect(sent && jobs.lines.isEmpty)
        let id = try #require(recorder.replies[0].card.buttons.compactMap { JobAction.parse($0.value) }.first?.id)
        #expect(try toast(jobs.handleCard(click(.run(id), by: "ou_other"))) == "只有提出的人能决定")
        #expect(jobs.lines.isEmpty)
        #expect(try toast(jobs.handleCard(click(.run(id)))) == "开始执行，好了回复你")
        await eventually { !recorder.settled.isEmpty }
        #expect(recorder.replies.last?.card.blocks == ["答案"])
        #expect(try toast(jobs.handleCard(click(.run(id)))).contains("已经处理过了"))
    }

    @Test func aConfirmationNoLongerAllowedStartsNothing() async throws {
        var allowed = true
        _ = await jobs.confirm(request("om_1", from: "ou_admin", kind: .direct) {
            Issue.record("ran though it was no longer allowed")
            return ""
        }, check: { allowed ? nil : "「发测试包」改过了，再说一次要做的事" }) { id, decided in
            CustomTool(title: "发测试包").confirmCard(id: id, request: "r", decided: decided)
        }
        let id = try #require(recorder.replies[0].card.buttons.compactMap { JobAction.parse($0.value) }.first?.id)
        allowed = false
        #expect(try toast(jobs.handleCard(click(.run(id)))) == "「发测试包」改过了，再说一次要做的事")
        try? await Task.sleep(for: .milliseconds(50))
        #expect(jobs.lines.isEmpty)
        // The card is spent: it cannot be clicked again once the tool is fine again.
        allowed = true
        #expect(try toast(jobs.handleCard(click(.run(id)))).contains("已经处理过了"))
    }

    @Test func aToolNotConfirmedNeverRuns() async throws {
        _ = await jobs.confirm(request("om_1", from: "ou_admin", kind: .direct) {
            Issue.record("ran without a confirmation")
            return ""
        }) { id, decided in CustomTool(title: "t").confirmCard(id: id, request: "r", decided: decided) }
        let id = try #require(recorder.replies[0].card.buttons.compactMap { JobAction.parse($0.value) }.first?.id)
        #expect(try toast(jobs.handleCard(click(.drop(id)))) == "不执行了")
        try? await Task.sleep(for: .milliseconds(50))
        #expect(jobs.lines.isEmpty && recorder.settled.isEmpty)
    }

    @Test func otherCardsAreNotItsBusiness() {
        #expect(jobs.handleCard(FeishuEvent.CardAction(operatorID: "ou_admin", messageID: "m", chatID: "c",
                                                       value: ["action": "menu", "command": "list"])) == nil)
    }
}
