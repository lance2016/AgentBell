import AppKit
import BellCore
import Foundation
import Testing
@testable import AgentBell

@MainActor
struct MenuBarIconTests {
    @Test func promptAndTitleDistinguishAllStates() throws {
        let states: [OverallStatus] = [.idle, .working, .waiting(count: 12), .failed]
        let images = states.map(MenuBarIcon.image(for:))

        for image in images {
            #expect(image.size == NSSize(width: 18, height: 18))
            #expect(image.isTemplate)
        }

        let rendered = try images.map { try #require($0.tiffRepresentation) }
        #expect(Set(rendered).count == 3)
        #expect(rendered[0] == rendered[2])
        #expect(states.map(MenuBarIcon.title(for:)) == ["", "", "12", ""])
    }
}
