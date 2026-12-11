import AppKit
import BellCore
import ServiceManagement
import Testing
@testable import Lumo

@MainActor
struct SettingsPresentationTests {
    /// The proxy is saved when the field is left, never mid-way through typing a port.
    @Test func proxyAddressSavesOnlyAValidChange() {
        #expect(BackgroundProxySettings.change(typed: " 127.0.0.1:7890 ", saved: "") == "127.0.0.1:7890")
        #expect(BackgroundProxySettings.change(typed: "127.0.0.1:7890", saved: "127.0.0.1:7890") == nil)
        // Not a proxy: the last good address stays.
        #expect(BackgroundProxySettings.change(typed: "127.0.0.1", saved: "127.0.0.1:7890") == nil)
        // Emptied: back to the terminal's proxy.
        #expect(BackgroundProxySettings.change(typed: "", saved: "127.0.0.1:7890") == "")
    }

    /// Allowed with banners and Notification Center both off shows nothing: not done.
    @Test func setupCountsNotificationsOnlyWhenTheyCanShow() {
        #expect(SetupModel.notificationsOn(.allowed, canPresent: true))
        #expect(!SetupModel.notificationsOn(.allowed, canPresent: false))
        #expect(!SetupModel.notificationsOn(.denied, canPresent: false))
        #expect(!SetupModel.notificationsOn(.notAsked, canPresent: false))
    }

    /// A tool page's import is acted on once, by whichever pane takes it first.
    @Test func toolPageImportRequestIsTakenOnce() {
        let request = TransferImportRequest()
        #expect(request.take() == nil)
        request.ask(scope: "/tmp/demo")
        let pending = request.take()
        #expect(pending?.scope == "/tmp/demo")
        #expect(request.take() == nil)
        request.ask(scope: nil)
        #expect(request.take().map { $0.scope == nil } == true)
    }

    @Test func loginRequirementDoesNotAppearAsEnabled() {
        let pending = SettingsModel.LoginItemState(.requiresApproval)
        #expect(pending == .approvalRequired)
        #expect(pending.title == "等待批准")
        #expect(pending.requestsLaunch)
        #expect(pending.guidance.contains("不会自动打开"))
        #expect(SettingsModel.LoginItemState(.enabled) == .on)
        #expect(SettingsModel.LoginItemState(.notRegistered) == .off)
        // macOS reports an app that never registered as notFound, even from /Applications;
        // the toggle must stay usable so register() can run.
        #expect(SettingsModel.LoginItemState(.notFound) == .off)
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

    @Test func destinationKeepsItsKindWhenStored() {
        let person = FeishuChannel.Destination.person("ou_a")
        let group = FeishuChannel.Destination.group("oc_b")
        #expect(FeishuChannel.Destination(stored: person.stored) == person)
        #expect(FeishuChannel.Destination(stored: group.stored) == group)
        #expect(FeishuChannel.Destination(stored: "oc_b") == nil)
        #expect(person.recipient == .user(openID: "ou_a"))
        #expect(group.recipient == .chat("oc_b"))
    }

    /// 2.35 kept direct chats and a bare chat_id; direct chats are the people now.
    @Test func oldChatsMoveToPeopleAndGroups() {
        let seen = Date(timeIntervalSince1970: 0)
        let chats = [
            FeishuChannel.KnownChat(id: "oc_direct", kind: .direct, lastSeen: seen, person: "ou_a"),
            FeishuChannel.KnownChat(id: "oc_unknown", kind: .direct, lastSeen: seen),
            FeishuChannel.KnownChat(id: "oc_group", kind: .group, lastSeen: seen),
        ]
        #expect(FeishuChannel.migrate(chats: chats, target: nil).groups.map(\.id) == ["oc_group"])
        #expect(FeishuChannel.migrate(chats: chats, target: "oc_group").target == .group("oc_group"))
        #expect(FeishuChannel.migrate(chats: chats, target: "oc_direct").target == .person("ou_a"))
        // A direct chat without its person falls back to the first destination.
        #expect(FeishuChannel.migrate(chats: chats, target: "oc_unknown").target == nil)
        #expect(FeishuChannel.migrate(chats: chats, target: "user:ou_b").target == .person("ou_b"))
    }

    /// A group the bot was removed from leaves 发到, and so does choosing it.
    @Test func aGroupTheBotLeftIsForgotten() {
        let seen = Date(timeIntervalSince1970: 0)
        let groups = [
            FeishuChannel.KnownChat(id: "oc_a", kind: .group, lastSeen: seen),
            FeishuChannel.KnownChat(id: "oc_b", kind: .group, lastSeen: seen),
        ]
        let chosen = FeishuChannel.forgetting("oc_a", groups: groups, target: .group("oc_a"))
        #expect(chosen.groups.map(\.id) == ["oc_b"])
        #expect(chosen.target == nil)
        let other = FeishuChannel.forgetting("oc_a", groups: groups, target: .person("ou_a"))
        #expect(other.target == .person("ou_a"))
    }

    /// The menu must not shuffle as people write: groups keep the order first heard in.
    @Test func groupsKeepTheirOrderAndDropTheLongestSilent() {
        var groups: [FeishuChannel.KnownChat] = []
        for index in 0..<FeishuChannel.groupLimit {
            groups = FeishuChannel.remembering("oc_\(index)", in: groups, at: Date(timeIntervalSince1970: Double(index)))
        }
        groups = FeishuChannel.remembering("oc_0", in: groups, at: Date(timeIntervalSince1970: 100))
        #expect(groups.first?.id == "oc_0")
        #expect(groups.count == FeishuChannel.groupLimit)
        groups = FeishuChannel.remembering("oc_new", in: groups, at: Date(timeIntervalSince1970: 101))
        #expect(groups.count == FeishuChannel.groupLimit)
        #expect(!groups.contains { $0.id == "oc_1" })
        #expect(groups.first?.id == "oc_0")
        #expect(groups.last?.id == "oc_new")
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
