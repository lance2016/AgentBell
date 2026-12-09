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
        // One page: nothing to scroll to until a link asks.
        #expect(navigation.destination == nil)
        navigation.destination = .review
        #expect(navigation.destination?.title == "代码审查")
        navigation.destination = .weekly
        #expect(navigation.destination?.title == "周报和月报")
    }

    @Test func settingsReopenOnTheLastPane() throws {
        let suite = "SettingsPresentationTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(SettingsNavigation(defaults: defaults).tab == .general)
        SettingsNavigation(defaults: defaults).tab = .workflows
        #expect(SettingsNavigation(defaults: defaults).tab == .workflows)
        // A pane a later version dropped falls back to 通用.
        defaults.set("gone", forKey: SettingsNavigation.lastTabKey)
        #expect(SettingsNavigation(defaults: defaults).tab == .general)
    }

    @Test func remindersPaneIsNamedForScheduledReminders() {
        #expect(SettingsTab.reminders.title == "定时提醒")
        #expect(SettingsTab.notifications.title == "通知")
    }

    @Test func sidebarListsEveryPaneOnce() {
        let listed = SettingsTab.groups.flatMap { $0 }
        #expect(Set(listed).count == listed.count)
        #expect(Set(listed + [.profile]) == Set(SettingsTab.allCases))
    }

    /// 消息 and the Feishu pane once read as one thing (消息 and 消息渠道); no pane's name
    /// may hold another's.
    @Test func noPaneNameHoldsAnother() {
        let titles = SettingsTab.allCases.map(\.title)
        for title in titles {
            #expect(titles.filter { $0 != title && $0.contains(title) }.isEmpty, "\(title)")
        }
        #expect(SettingsTab.channels.title == "飞书机器人")
    }

    @Test func directChatIsNamedForThePerson() {
        let seen = Date(timeIntervalSince1970: 0)
        let direct = FeishuChannel.KnownChat(id: "oc_direct000001", kind: .direct, lastSeen: seen, person: "ou_a")
        #expect(ChannelSettings.chatTitle(direct, name: "李雷") == "私聊 · 李雷")
        #expect(ChannelSettings.chatTitle(direct, name: "").hasPrefix("私聊 …000001"))
        let group = FeishuChannel.KnownChat(id: "oc_group0000002", kind: .group, lastSeen: seen)
        #expect(ChannelSettings.chatTitle(group, name: "李雷").hasPrefix("群聊 …000002"))
    }

    /// Chats remembered by 2.35.0 have no person; they still load.
    @Test func chatsSavedWithoutAPersonStillDecode() throws {
        let old = #"[{"id":"oc_x","kind":"direct","lastSeen":0}]"#
        let chats = try JSONDecoder().decode([FeishuChannel.KnownChat].self, from: Data(old.utf8))
        #expect(chats.first?.person == nil)
    }

    @Test func reviewTargetBranchMustBeABranchName() {
        #expect(ReviewPreference.validBranch(" main ") == "main")
        #expect(ReviewPreference.validBranch("release/2.26") == "release/2.26")
        #expect(ReviewPreference.validBranch("") == nil)
        #expect(ReviewPreference.validBranch("  ") == nil)
        #expect(ReviewPreference.validBranch("my branch") == nil)
        #expect(ReviewPreference.validBranch("-main") == nil)
        #expect(ReviewPreference.validBranch("a..b") == nil)
        #expect(ReviewPreference.validBranch("main.lock") == nil)
        #expect(ReviewPreference.validBranch("feat~1") == nil)
    }

    @Test func lastEventReadsTheSameOnEveryPage() {
        let now = Date()
        #expect(HookController.lastEventText(now.addingTimeInterval(-20), now: now) == "刚刚收到事件")
        #expect(HookController.lastEventText(now.addingTimeInterval(-300), now: now) == "上次收到事件 5 分前")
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
                      SettingsAction.showAppearance]
        #expect(Set(labels).count == labels.count)
    }
}
