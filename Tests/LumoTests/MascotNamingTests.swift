import Testing
@testable import Lumo

struct MascotNamingTests {
    @Test func thePetIsLumiInTheGuide() {
        #expect(DesktopMascot.name == "LUMI")
        #expect(MascotInteraction.peek.explanation.contains("LUMI"))
        #expect(MascotInteraction.meeting.explanation.contains("LUMI"))
    }
}
