import Testing
@testable import AgentBell

struct MascotNamingTests {
    @Test func newNicknameKeepsSavedRoleAndAppearsInTheGuide() {
        let role = DesktopMascotRole(rawValue: "terminal")
        #expect(role?.title == "麦麦")
        #expect(MascotInteraction.peek.explanation(for: .terminal).contains("麦麦"))
        #expect(MascotInteraction.meeting.explanation(for: .terminal).contains("麦麦"))
        #expect(DesktopMascotRole.nightOwl.title == "小夜")
    }
}
