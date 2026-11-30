import CoreGraphics
import Foundation
import Testing
@testable import BellCore

struct BubbleQueueTests {
    func notice(_ session: String, _ kind: Notice.Kind) -> Notice {
        Notice(session: session, kind: kind, title: "\(session) \(kind)", subtitle: nil, body: nil)
    }

    @Test func newestFirstAndOnePerSession() {
        var queue = BubbleQueue()
        queue.apply(Notices.Changes(post: [notice("a", .waiting)]))
        queue.apply(Notices.Changes(post: [notice("b", .done)]))
        #expect(queue.items.map(\.id) == ["b.done", "a.waiting"])
        // The session moved on: its newer news replaces the old bubble.
        queue.apply(Notices.Changes(post: [notice("a", .failed)]))
        #expect(queue.items.map(\.id) == ["a.failed", "b.done"])
    }

    @Test func withdrawnNoticesLeave() {
        var queue = BubbleQueue()
        queue.apply(Notices.Changes(post: [notice("a", .waiting), notice("b", .waiting)]))
        queue.apply(Notices.Changes(withdraw: ["a.waiting"]))
        #expect(queue.items.map(\.id) == ["b.waiting"])
        queue.remove("b.waiting")
        #expect(queue.items.isEmpty)
    }

    @Test func overTheLimitDropsWhatWouldExpireAnyway() {
        var queue = BubbleQueue()
        queue.apply(Notices.Changes(post: [notice("a", .waiting)]))
        queue.apply(Notices.Changes(post: [notice("b", .done)]))
        queue.apply(Notices.Changes(post: [notice("c", .waiting)]))
        queue.apply(Notices.Changes(post: [notice("d", .waiting)]))
        #expect(queue.items.map(\.id) == ["d.waiting", "c.waiting", "a.waiting"])
        queue.apply(Notices.Changes(post: [notice("e", .waiting)]))
        #expect(queue.items.map(\.id) == ["e.waiting", "d.waiting", "c.waiting"])
    }

    @Test func remindersOutlastNewsButGiveWayToQuestions() {
        var queue = BubbleQueue()
        queue.apply(Notices.Changes(post: [notice("r1", .reminder)]))
        queue.apply(Notices.Changes(post: [notice("b", .done)]))
        queue.apply(Notices.Changes(post: [notice("a", .waiting)]))
        queue.apply(Notices.Changes(post: [notice("r2", .reminder)]))
        #expect(queue.items.map(\.id) == ["r2.reminder", "a.waiting", "r1.reminder"])
        queue.apply(Notices.Changes(post: [notice("c", .failed)]))
        #expect(queue.items.map(\.id) == ["c.failed", "r2.reminder", "a.waiting"])
    }

    @Test func foldedStackLeadsWithWhatMattersMost() {
        var queue = BubbleQueue()
        #expect(queue.lead == nil)
        queue.apply(Notices.Changes(post: [notice("r", .reminder)]))
        queue.apply(Notices.Changes(post: [notice("b", .done)]))
        #expect(queue.lead?.id == "r.reminder")
        queue.apply(Notices.Changes(post: [notice("a", .waiting)]))
        #expect(queue.lead?.id == "a.waiting")
    }

    @Test func foldedAwayIsNotShown() {
        var queue = BubbleQueue()
        #expect(queue.shown(all: false).isEmpty)
        queue.apply(Notices.Changes(post: [notice("b", .done), notice("r", .reminder)]))
        #expect(queue.shown(all: false).map(\.id) == ["r.reminder"])
        #expect(queue.shown(all: true).map(\.id) == ["r.reminder", "b.done"])
        // Put away, the one behind comes up.
        queue.remove("r.reminder")
        #expect(queue.shown(all: false).map(\.id) == ["b.done"])
    }

    @Test func onlyNewsThatAsksNothingFades() {
        #expect(Notice.Kind.waiting.bubbleLifetime == nil)
        #expect(Notice.Kind.failed.bubbleLifetime == nil)
        #expect(Notice.Kind.reminder.bubbleLifetime == nil)
        #expect(Notice.Kind.done.bubbleLifetime != nil)
    }

    @Test func onlyRemindersCanBePutOff() {
        #expect(Notice.Kind.reminder.snoozes)
        #expect(!Notice.Kind.waiting.snoozes && !Notice.Kind.failed.snoozes && !Notice.Kind.done.snoozes)
        // A light one fades instead.
        #expect(!Notice.Kind.lightReminder.snoozes && Notice.Kind.lightReminder.bubbleLifetime != nil)
    }

    @Test func whatIsPushedOutIsHandedBack() {
        var queue = BubbleQueue()
        queue.apply(Notices.Changes(post: [notice("r", .reminder), notice("x", .waiting)]))
        queue.apply(Notices.Changes(post: [notice("a", .waiting)]))
        let dropped = queue.apply(Notices.Changes(post: [notice("b", .failed)]))
        #expect(dropped.map(\.id) == ["r.reminder"])
        // A light one gives way first, even to good news.
        var light = BubbleQueue()
        light.apply(Notices.Changes(post: [notice("l", .lightReminder), notice("x", .waiting), notice("y", .waiting)]))
        #expect(light.apply(Notices.Changes(post: [notice("d", .done)])).map(\.id) == ["l.lightReminder"])
    }
}

struct DesktopPlacementTests {
    let screen = CGRect(x: 0, y: 0, width: 1440, height: 875)

    @Test func startsAtTheBottomRight() {
        let origin = DesktopPlacement.defaultOrigin(size: CGSize(width: 72, height: 72), visible: screen)
        #expect(origin == CGPoint(x: 1440 - 72 - 24, y: 24))
    }

    @Test func resizingKeepsTheBottomRightAnchorAndCanReturnToTheOldSize() {
        let frame = CGRect(x: 1352, y: 24, width: 64, height: 64)
        let larger = DesktopPlacement.resizedIcon(frame, to: CGSize(width: 128, height: 128), visible: screen)
        #expect(larger == CGRect(x: 1288, y: 24, width: 128, height: 128))
        #expect(DesktopPlacement.resizedIcon(larger, to: frame.size, visible: screen) == frame)
    }

    @Test func resizingClampsAPartiallyOffscreenIconOnASecondaryDisplay() {
        let display = CGRect(x: -900, y: 50, width: 900, height: 850)
        let frame = CGRect(x: -62, y: 848, width: 88, height: 88)
        let resized = DesktopPlacement.resizedIcon(frame, to: CGSize(width: 128, height: 128), visible: display)
        #expect(resized == CGRect(x: -128, y: 772, width: 128, height: 128))
    }

    @Test func onlyNearbyOuterSidesAcceptDocking() {
        let left = CGRect(x: 10, y: 300, width: 88, height: 88)
        let right = CGRect(x: 1345, y: 300, width: 88, height: 88)
        let bottom = CGRect(x: 500, y: 0, width: 88, height: 88)
        #expect(DesktopPlacement.dockingEdge(for: left, screen: screen, visible: screen, neighbors: []) == .left)
        #expect(DesktopPlacement.dockingEdge(for: right, screen: screen, visible: screen, neighbors: []) == .right)
        #expect(DesktopPlacement.dockingEdge(for: bottom, screen: screen, visible: screen, neighbors: []) == nil)
    }

    @Test func leavesDisplaySeamsAndTheSideDockFree() {
        let icon = CGRect(x: 1352, y: 250, width: 88, height: 88)
        let neighbor = CGRect(x: 1440, y: 100, width: 1000, height: 500)
        let higherNeighbor = neighbor.offsetBy(dx: 0, dy: 250)
        #expect(DesktopPlacement.dockingEdge(for: icon, screen: screen, visible: screen, neighbors: [neighbor]) == nil)
        #expect(DesktopPlacement.dockingEdge(for: icon, screen: screen, visible: screen, neighbors: [higherNeighbor]) == .right)
        let dockOnRight = CGRect(x: 0, y: 0, width: 1380, height: 875)
        #expect(!DesktopPlacement.canDock(.right, icon: icon, screen: screen, visible: dockOnRight, neighbors: []))
    }

    @Test func dockedFramesStayInsideAndExposeMoreForAttention() {
        let visible = CGRect(x: -900, y: 50, width: 900, height: 850)
        let peek = DesktopPlacement.dockedIcon(.left, size: 88, y: 40, visible: visible,
                                               expanded: false, needsAttention: false)
        let attention = DesktopPlacement.dockedIcon(.right, size: 88, y: 40, visible: visible,
                                                    expanded: false, needsAttention: true)
        let expanded = DesktopPlacement.dockedIcon(.right, size: 88, y: 40, visible: visible,
                                                   expanded: true, needsAttention: true)
        #expect(peek == CGRect(x: -900, y: 50, width: 43, height: 88))
        #expect(attention == CGRect(x: -59, y: 50, width: 59, height: 88))
        #expect(expanded == CGRect(x: -88, y: 50, width: 88, height: 88))
    }

    @Test func mascotLooksOutsideItsWindowAndReturnsToCenter() {
        let icon = CGRect(x: 200, y: 300, width: 64, height: 64)
        let near = DesktopPlacement.mascotGaze(pointer: CGPoint(x: 280, y: 370), icon: icon)
        let farther = DesktopPlacement.mascotGaze(pointer: CGPoint(x: 295, y: 385), icon: icon)
        #expect(near.width > farther.width && farther.width > 0)
        #expect(near.height < farther.height && farther.height < 0)
        #expect(DesktopPlacement.mascotGaze(pointer: CGPoint(x: 400, y: 400), icon: icon) == .zero)
    }

    @Test func bubbleOpensTowardsTheMiddle() {
        let size = CGSize(width: 280, height: 64)
        let right = CGRect(x: 1300, y: 400, width: 72, height: 72)
        #expect(DesktopPlacement.bubbleFrame(size: size, icon: right, visible: screen)
            == CGRect(x: 1300 - 4 - 280, y: 472 - 64, width: 280, height: 64))
        let left = CGRect(x: 40, y: 400, width: 72, height: 72)
        #expect(DesktopPlacement.bubbleFrame(size: size, icon: left, visible: screen).minX == CGFloat(116))
    }

    @Test func bubbleStaysOnScreen() {
        let size = CGSize(width: 280, height: 220)
        let low = CGRect(x: 1300, y: 10, width: 72, height: 72)
        #expect(DesktopPlacement.bubbleFrame(size: size, icon: low, visible: screen).minY == 0)
    }
}
