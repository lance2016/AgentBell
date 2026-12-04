import Foundation
import Testing
@testable import BellCore

struct NoticeBatchTests {
    @Test func oneBannerStaysAsItIs() {
        #expect(BannerBatch.coalesce([.banner], centerAvailable: true) == nil)
        #expect(BannerBatch.coalesce([.banner, .centerOnly, .none], centerAvailable: true) == nil)
        #expect(BannerBatch.coalesce([], centerAvailable: true) == nil)
    }

    @Test func severalBannersGoToTheCenterBehindOneSummary() {
        #expect(BannerBatch.coalesce([.banner, .none, .banner, .centerOnly], centerAvailable: true)
            == [.centerOnly, .none, .centerOnly, .centerOnly])
        // Without the center only the summary is left to show them.
        #expect(BannerBatch.coalesce([.banner, .banner], centerAvailable: false) == [.none, .none])
    }

    @Test func summarySaysHowManyAndWhere() {
        #expect(BannerBatch.title(count: 3, afterMeeting: false, sessionsOnly: true) == "3 个会话等你")
        #expect(BannerBatch.title(count: 2, afterMeeting: false, sessionsOnly: false) == "有 2 条新通知")
        #expect(BannerBatch.title(count: 4, afterMeeting: true, sessionsOnly: true) == "会议期间有 4 件事")
        #expect(BannerBatch.body(["a", "b"]) == "a\nb")
        #expect(BannerBatch.body(["a", "b", "c", "d"]) == "a\nb\nc\n…")
    }

    @Test func aMessageFadesAndGivesWayToWhatASessionIsStuckOn() {
        let message = Notice.Kind.message
        #expect(message.bubbleLifetime != nil)
        #expect(!message.snoozes)
        #expect(!Notice(session: "incoming:x", kind: message, title: "t").silent)
        #expect(message.bubbleRank > Notice.Kind.done.bubbleRank)
        #expect(message.bubbleRank < Notice.Kind.reminder.bubbleRank)
        #expect(message.bubbleRank < Notice.Kind.waiting.bubbleRank)
        // Kept in Notification Center beside a bubble, like a question.
        #expect(NoticeRoute.system(for: message, available: true, bubblePresented: true, centerAvailable: true)
            == .centerOnly)
        var queue = BubbleQueue()
        queue.apply(Notices.Changes(post: [Notice(session: "a", kind: .waiting, title: "t"),
                                           Notice(session: "incoming:x", kind: message, title: "t")]))
        #expect(queue.lead?.kind == .waiting)
    }

    @Test func aMeetingHoldsMessages() {
        var held = HeldNotices()
        held.apply(Notices.Changes(post: [Notice(session: "assigned:x", kind: .message, title: "t")]))
        #expect(held.items.map(\.kind) == [.message])
    }

    @Test func aSnoozedReminderSurvivesARestart() throws {
        let notice = Notice(session: "reminder:x", kind: .reminder, title: "打卡", body: "定时提醒 · 18:00",
                            clock: "18:00", privacyTitle: "有一条定时提醒")
        let item = SnoozedNotice(notice: notice, until: Date(timeIntervalSince1970: 1_800_000_000))
        let decoded = SnoozedNotice.decode(SnoozedNotice.encode([item]))
        #expect(decoded == [item])
        #expect(decoded.first?.notice.id == notice.id)
        #expect(SnoozedNotice.decode(nil).isEmpty)
        #expect(SnoozedNotice.decode(Data("junk".utf8)).isEmpty)
    }
}
