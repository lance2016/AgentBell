import AppKit
import BellCore
import Foundation
import Testing
@testable import AgentBell

@MainActor
struct MenuBarIconTests {
    @Test func markUsesNativeTemplatesWithDistinctStateArtwork() throws {
        let states: [OverallStatus] = [.idle, .working, .waiting(count: 1), .failed]
        let images = states.map(MenuBarIcon.image(for:))

        for image in images {
            #expect(image.size == NSSize(width: 20, height: 18))
            #expect(image.isTemplate)
        }

        let rendered = try images.map { try #require($0.tiffRepresentation) }
        #expect(Set(rendered).count == states.count)
    }
}
