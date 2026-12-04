import AppKit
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

    /// macOS 26 floats a system sidebar over the window; the settings sidebar is a plain
    /// column flush with the window's edge on every system.
    @Test func settingsSidebarIsAFlushColumn() {
        let sidebar = NSViewController()
        sidebar.view = NSView()
        let detail = NSViewController()
        detail.view = NSView()
        let split = SettingsWindowController.makeSplit(sidebar: sidebar, detail: detail)
        let items = split.splitViewItems
        #expect(items.count == 2)
        #expect(items[0].viewController === sidebar)
        #expect(items[0].behavior == .default)
        #expect(!items[0].canCollapse)
        #expect(items[0].minimumThickness == SettingsWindowController.sidebarWidth)
        // The window's extra width goes to the pane, not the sidebar.
        #expect(items[0].holdingPriority > items[1].holdingPriority)
        #expect(items[1].viewController === detail)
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

    @Test func logsSheetStaysInsideTheSettingsWindow() {
        let narrow = DeveloperLogsView.size(within: CGSize(width: 580, height: 610))
        #expect(narrow == CGSize(width: 580, height: 480))
        let widest = DeveloperLogsView.size(within: CGSize(width: 760, height: 940))
        #expect(widest.width <= 760)
        // Before the page is measured, the window's own minimum stands in.
        let unmeasured = DeveloperLogsView.size(within: .zero)
        #expect(unmeasured == CGSize(width: SettingsWindowController.minContentWidth,
                                     height: SettingsWindowController.minContentHeight))
    }

    @Test func notificationPermissionHasOneDetailPerState() {
        let details = [
            PermissionSettings.notificationDetail(.unknown, canPresent: false),
            PermissionSettings.notificationDetail(.notAsked, canPresent: false),
            PermissionSettings.notificationDetail(.denied, canPresent: false),
            PermissionSettings.notificationDetail(.allowed, canPresent: false),
            PermissionSettings.notificationDetail(.allowed, canPresent: true),
        ]
        #expect(Set(details).count == details.count)
        #expect(details.allSatisfy { !$0.hasSuffix("。") && !$0.contains("！") })
    }

    @Test func eachSettingsActionHasItsOwnLabel() {
        let labels = [SettingsAction.allowNotifications, SettingsAction.openSystemSettings,
                      SettingsAction.showPermissions, SettingsAction.showNotifications,
                      SettingsAction.showAppearance, SettingsAction.showDiagnostics]
        #expect(Set(labels).count == labels.count)
    }
}
