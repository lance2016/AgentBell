import BellCore
import ServiceManagement
import Testing
@testable import AgentBell

@MainActor
struct SettingsPresentationTests {
    @Test func loginRequirementDoesNotAppearAsEnabled() {
        let pending = SettingsModel.LoginItemState(.requiresApproval)
        #expect(pending == .approvalRequired)
        #expect(pending.title == "等待批准")
        #expect(pending.requestsLaunch)
        #expect(pending.guidance.contains("不会自动打开"))
        #expect(SettingsModel.LoginItemState(.enabled) == .on)
        #expect(SettingsModel.LoginItemState(.notRegistered) == .off)
        #expect(SettingsModel.LoginItemState(.notFound) == .unavailable)
    }

    @Test func eachWorkflowDeepLinkSelectsItsOwnSettingsGroup() {
        let navigation = WorkflowSettingsNavigation()
        #expect(navigation.destination == .tasks)
        navigation.destination = .review
        #expect(navigation.destination.title == "代码审查")
        navigation.destination = .weekly
        #expect(navigation.destination.title == "周报和月报")
    }

    @Test func olderPinnedProjectsMoveIntoActiveGroupWithoutDuplication() {
        func project(_ id: String) -> ProjectEntry {
            ProjectEntry(id: id, name: id, live: [], closed: [])
        }
        let current = project("current")
        let historic = project("historical")
        let quiet = project("quiet")
        let grouped = SidebarProjectGroups(current: [current], historical: [historic, quiet, current],
                                           pinned: ["missing", "historical", "current"])
        #expect(grouped.active.map(\.id) == ["historical", "current"])
        #expect(grouped.older.map(\.id) == ["quiet"])
        let restored = SidebarProjectGroups(current: [current], historical: [historic, quiet],
                                            pinned: ["current"])
        #expect(restored.active.map(\.id) == ["current"])
        #expect(restored.older.map(\.id) == ["historical", "quiet"])
    }
}
