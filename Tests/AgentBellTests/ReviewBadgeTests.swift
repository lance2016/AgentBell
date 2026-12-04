import BellCore
import Foundation
import Testing
@testable import AgentBell

struct ReviewBadgeTests {
    @Test func theBadgeAddsBothSourcesWhenShown() {
        #expect(ReviewBadge.count(assigned: 1, incoming: 2, shown: true) == 3)
    }

    @Test func turnedOffTheBadgeCountsNothing() {
        #expect(ReviewBadge.count(assigned: 1, incoming: 2, shown: false) == 0)
    }

    /// The 待处理 group holds exactly what the count counts: a test message waits apart.
    @Test func inboxGroupsMatchTheCount() {
        let now = Date()
        func item(_ kind: PeerMessage.Kind, handled: Bool = false) -> InboxItem {
            let message = PeerMessage(kind: kind, sender: "同事甲", repository: nil, report: "r", sentAt: now)
            return InboxItem(message: message, receivedAt: now).handled(handled, at: now)
        }
        let items = [item(.message), item(.test), item(.review), item(.message, handled: true), item(.test, handled: true)]
        let groups = InboxGroups(items)
        #expect(groups.counted.map(\.id) == [items[0].id, items[2].id])
        #expect(groups.counted.count == items.filter(\.counts).count)
        #expect(groups.tests.map(\.id) == [items[1].id])
        #expect(groups.handled.map(\.id) == [items[3].id, items[4].id])
    }
}
