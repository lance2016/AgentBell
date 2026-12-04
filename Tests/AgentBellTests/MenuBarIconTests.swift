import AppKit
import BellCore
import Foundation
import Testing
@testable import AgentBell

@MainActor
struct MenuBarIconTests {
    @Test func promptAndTitleDistinguishAllStates() throws {
        let states: [OverallStatus] = [.idle, .working, .waiting(count: 12), .failed]
        let images = states.map { MenuBarIcon.image(for: $0) }

        for image in images {
            #expect(image.size == NSSize(width: 18, height: 18))
            #expect(image.isTemplate)
        }

        let rendered = try images.map { try #require($0.tiffRepresentation) }
        #expect(Set(rendered).count == 3)
        #expect(rendered[0] == rendered[2])
        #expect(states.map(MenuBarIcon.title(for:)) == ["", "", "12", ""])
    }

    @Test func meetingModeHasItsOwnIcon() throws {
        let meeting = MenuBarIcon.image(for: .idle, meeting: true)
        #expect(meeting.isTemplate)
        let others = try [OverallStatus.idle, .working, .failed].map { try #require(MenuBarIcon.image(for: $0).tiffRepresentation) }
        let rendered = try #require(meeting.tiffRepresentation)
        #expect(!others.contains(rendered))
        // Whatever the sessions do, a meeting looks the same; the count still shows.
        #expect(MenuBarIcon.image(for: .working, meeting: true).tiffRepresentation == rendered)
    }
}
