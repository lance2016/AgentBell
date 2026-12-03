import AppKit
import Testing
@testable import AgentBell

@MainActor
struct DesktopEntryTests {
    @Test func mascotFloatsOverFullScreenAppsUnlessAskedNotTo() {
        let shown = Entry.desktopCollectionBehavior(hidesOverFullScreen: false)
        let hidden = Entry.desktopCollectionBehavior(hidesOverFullScreen: true)
        #expect(shown.contains(.fullScreenAuxiliary))
        #expect(!hidden.contains(.fullScreenAuxiliary))
        // Either way it stays on every ordinary Space and out of ⌘` cycling.
        for behavior in [shown, hidden] {
            #expect(behavior.isSuperset(of: [.canJoinAllSpaces, .stationary, .ignoresCycle]))
        }
    }
}
