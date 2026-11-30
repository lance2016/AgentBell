import Foundation
import Testing
@testable import BellCore

struct MeetingHoldTests {
    func notice(_ session: String, _ kind: Notice.Kind, _ title: String = "t") -> Notice {
        Notice(session: session, kind: kind, title: title)
    }

    @Test func keepsWhatIsStillTrueOneEach() {
        var held = HeldNotices()
        held.apply(Notices.Changes(post: [notice("a", .waiting, "first"), notice("b", .failed)]))
        held.apply(Notices.Changes(post: [notice("a", .waiting, "second")]))
        // Answered during the meeting: nothing left to say.
        held.apply(Notices.Changes(withdraw: [Notice.id("b", .failed)]))
        #expect(held.items.map(\.title) == ["second"])
    }

    @Test func letsGoOfGoodNewsAndKeepsReminders() {
        var held = HeldNotices()
        held.apply(Notices.Changes(post: [notice("a", .done), notice("reminder:x", .reminder),
                                          notice("reminder:y", .lightReminder)]))
        #expect(held.items.map(\.kind) == [.reminder])
    }

    @Test func releasingEmptiesIt() {
        var held = HeldNotices()
        held.apply(Notices.Changes(post: [notice("a", .waiting)]))
        #expect(held.release().count == 1)
        #expect(held.items.isEmpty)
    }

    @Test func lengthsEndWhenTheySay() {
        let now = Date(timeIntervalSince1970: 0)
        #expect(MeetingLength.hour.end(from: now) == Date(timeIntervalSince1970: 3600))
        #expect(MeetingLength.untilEnded.end(from: now) == .distantFuture)
    }
}
