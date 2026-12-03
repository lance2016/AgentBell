import Foundation
import Testing
@testable import BellCore

struct NoticeDeliveryTests {
    @Test func privacyKeepsIdentityButNeverKeepsRawTextOrTime() {
        let notice = Notice(session: "task:local-id", kind: .reminder, title: "秘密里程碑",
                            subtitle: "秘密工作", body: "秘密正文", clock: "09:41", privacyTitle: "开发任务提醒")
        let hidden = notice.redacted()
        #expect(hidden.id == notice.id)
        #expect(hidden.kind == notice.kind)
        #expect(hidden.title == "开发任务提醒")
        #expect(hidden.subtitle == nil && hidden.body == nil && hidden.clock == nil)
        #expect(hidden.redacted() == hidden)
    }

    @Test func privacyAlsoScrubsAlreadyQueuedAndMeetingHeldCopies() {
        let raw = Notice(session: "review:local-id", kind: .waiting, title: "隐藏标题", body: "隐藏正文")
        var queue = BubbleQueue()
        var meeting = HeldNotices()
        queue.apply(.init(post: [raw]))
        meeting.apply(.init(post: [raw]))
        queue.apply(.init(redactQueued: true))
        meeting.apply(.init(redactQueued: true))
        #expect(queue.items == [raw.redacted()])
        #expect(meeting.release() == [raw.redacted()])
    }

    @Test func anUnseenOrFoldedBubbleDoesNotSuppressAnActionableBanner() {
        for kind in [Notice.Kind.waiting, .failed, .reminder] {
            #expect(NoticeRoute.system(for: kind, available: true, bubblePresented: false,
                                       centerAvailable: true) == .banner)
            #expect(NoticeRoute.system(for: kind, available: true, bubblePresented: true,
                                       centerAvailable: true) == .centerOnly)
            #expect(NoticeRoute.system(for: kind, available: false, bubblePresented: false,
                                       centerAvailable: false) == .none)
        }
        #expect(NoticeRoute.system(for: .done, available: true, bubblePresented: true,
                                   centerAvailable: true) == .none)
    }

    @Test func aFoldedRecurringNudgeCannotWaitIndefinitelyAndTheMilestoneKeyIsOpaque() {
        #expect(Notice.Kind.lightReminder.maxQueuedAge == 60)
        #expect(Notice.Kind.reminder.maxQueuedAge == nil)
        #expect(Notice.Kind.waiting.maxQueuedAge == nil)
        let raw = "task-id|秘密里程碑|2026-12-03|0"
        let encoded = NoticeTransportKey.opaque(raw)
        #expect(encoded.count == 64)
        #expect(!encoded.contains("秘密"))
        #expect(encoded == NoticeTransportKey.opaque(raw))
        #expect(encoded != NoticeTransportKey.opaque(raw + "1"))
    }

    @Test func preferredDockMatchesTheSameDisplayAfterSystemIDChanges() {
        let original = CGRect(x: 100, y: -300, width: 1700, height: 900)
        let fraction = DesktopDockAnchor.fraction(for: 100, side: 100, visible: original)
        let anchor = DesktopDockAnchor(edge: .right, display: 12, stableDisplay: "display-a", verticalFraction: fraction)
        #expect(anchor.matches(display: 15, stableDisplay: "display-a"))
        #expect(!anchor.matches(display: 12, stableDisplay: "display-b"))
        let reconnected = CGRect(x: -900, y: 200, width: 900, height: 600)
        #expect(anchor.y(fallback: 0, side: 100, visible: reconnected) == 450)
        let legacy = DesktopDockAnchor(edge: .left, display: 12, stableDisplay: nil, verticalFraction: nil)
        #expect(legacy.matches(display: 12, stableDisplay: "display-a"))
        #expect(legacy.y(fallback: 333, side: 100, visible: reconnected) == 333)
    }

    @Test func queuedFixedRemindersExpireButPeriodicNudgesAreNeverStoredInMeetingHold() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 3,
                                                               hour: 11, minute: 45)))
        let daily = DailyReminder(title: "Fixed", hour: 11, minute: 35, repeats: .everyDay)
        let firing = try #require(DailyReminder.due([daily], now: now, sent: [], calendar: calendar).first)
        let deadline = try #require(firing.expires(on: now, calendar: calendar))
        #expect(deadline.timeIntervalSince(now) == 300)
        var held = HeldNotices()
        held.apply(.init(post: [
            Notice(session: "reminder:now", kind: .lightReminder, title: "Nudge"),
            Notice(session: "reminder:fixed", kind: .reminder, title: "Fixed"),
        ]))
        #expect(held.release().map(\.session) == ["reminder:fixed"])
    }
}
