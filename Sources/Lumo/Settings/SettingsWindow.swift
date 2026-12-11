import AppKit
import BellCore
import BellSupport
import BellUI
import ServiceManagement
import SwiftUI

/// Settings that are not session data. Re-read every time the window comes forward,
/// since the user may have changed them in System Settings meanwhile.
@MainActor
@Observable
final class SettingsModel {
    enum LoginItemState: Equatable {
        case off, on, approvalRequired, unavailable

        init(_ status: SMAppService.Status) {
            switch status {
            // macOS also says notFound for an app that never registered (a new bundle ID,
            // even run from /Applications); register() still works, so offer the toggle.
            case .notRegistered, .notFound: self = .off
            case .enabled: self = .on
            case .requiresApproval: self = .approvalRequired
            @unknown default: self = .unavailable
            }
        }

        var requestsLaunch: Bool { self == .on || self == .approvalRequired }

        var title: String {
            switch self {
            case .off: "未开启"
            case .on: "已开启"
            case .approvalRequired: "等待批准"
            case .unavailable: "不可用"
            }
        }

        var guidance: String {
            switch self {
            case .off: "登录后不会自动打开"
            case .on: "下次登录时会自动打开"
            case .approvalRequired: "在 macOS「登录项」允许前不会自动打开"
            case .unavailable: "macOS 没有给出登录项状态，可以在系统设置的「登录项」里查看"
            }
        }
    }

    private(set) var loginItemState = LoginItemState.unavailable
    private(set) var loginItemError: String?
    @ObservationIgnored private var failedLoginRequest: Bool?
    private(set) var installedTerminals: Set<TerminalApp> = []
    /// Installed but too old for LUMO's scripts, with the version found.
    private(set) var outdatedTerminals: [TerminalApp: String] = [:]
    private(set) var automation: [TerminalApp: AutomationPermission] = [:]
    private(set) var accessibilityAllowed = false

    @ObservationIgnored private let log = AppLog("settings")

    func refresh() {
        loginItemState = LoginItemState(SMAppService.mainApp.status)
        if let failedLoginRequest, loginItemState != .unavailable,
           loginItemState.requestsLaunch == failedLoginRequest {
            self.failedLoginRequest = nil
            loginItemError = nil
        }
        installedTerminals = Set(TerminalApp.allCases.filter(\.isInstalled))
        outdatedTerminals = Dictionary(uniqueKeysWithValues: installedTerminals.compactMap { app in
            app.outdatedVersion.map { (app, $0) }
        })
        automation = Dictionary(uniqueKeysWithValues: installedTerminals.map { ($0, AutomationPermission.of($0)) })
        accessibilityAllowed = TerminalHighlight.isAllowed
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        failedLoginRequest = nil
        loginItemError = nil
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            failedLoginRequest = enabled
            loginItemError = enabled ? "没能添加登录项" : "没能移除登录项"
            log.error("launch at login change failed: \(String(describing: error))")
        }
        refresh()
    }

    func retryLoginItem() {
        if let wanted = failedLoginRequest { setLaunchAtLogin(wanted) }
    }
}

/// Laid out like System Settings: the user's card on top of a sidebar of panes, the
/// pane on the right. Forms scroll on smaller displays.
@MainActor
final class SettingsWindowController {
    /// The pane at its narrowest; sheets on it are no wider.
    static let minContentWidth: CGFloat = 480
    static let minContentHeight: CGFloat = 480
    static let sidebarWidth: CGFloat = 220
    private static let frameName = "Lumo.SettingsSidebar"
    private let model = SettingsModel()
    private let workflowNavigation = WorkflowSettingsNavigation()
    private let navigation = SettingsNavigation()
    private lazy var window: NSWindow = makeWindow()
    private let store: SessionStore
    /// Settings › 权限 › 打开设置引导….
    var openSetup: (() -> Void)?

    init(store: SessionStore) {
        self.store = store
    }

    func show() {
        present()
    }

    func showWorkflows(_ destination: WorkflowSettingsDestination? = nil) {
        if let destination { workflowNavigation.destination = destination }
        present(tab: .workflows)
    }

    func showDiagnostics() {
        present(tab: .diagnostics)
    }

    func showTransfer() {
        present(tab: .transfer)
    }

    func showProfile() {
        present(tab: .profile)
    }

    func showMessages() {
        present(tab: .messages)
    }

    func showChannels() {
        present(tab: .channels)
    }

    func showNotificationSettings() {
        present(tab: .notifications)
    }

    func showAppearance() {
        present(tab: .appearance)
    }

    func showAbout() {
        present(tab: .about)
    }

    private func present(tab: SettingsTab? = nil) {
        refresh()
        let window = self.window
        if let tab { navigation.tab = tab }
        DockPresence.show(window)
        NSApp.activate()
        if !window.isVisible { fitWindowToScreen(window) }
        window.makeKeyAndOrderFront(nil)
    }

    private func fitWindowToScreen(_ window: NSWindow) {
        let available = (NSApp.keyWindow?.screen ?? window.screen ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 900, height: 710)
        let restored = window.setFrameUsingName(Self.frameName)
        let preferred = restored ? window.contentRect(forFrameRect: window.frame).size : NSSize(width: 800, height: 610)
        let size = NSSize(width: max(Self.minContentWidth + Self.sidebarWidth, min(preferred.width, available.width - 30)),
                          height: max(Self.minContentHeight, min(preferred.height, available.height - 85)))
        if !restored || size != preferred { window.setContentSize(size) }
        if !restored || !available.contains(window.frame) { window.center() }
    }

    /// The user may have changed permissions in System Settings meanwhile.
    private func refresh() {
        model.refresh()
        store.hooks.refresh()
        Task { await store.notifier.refresh() }
    }

    /// AppKit's split view, not SwiftUI's: hosted by AppKit, SwiftUI's split view does
    /// not keep its sidebar to the width asked for.
    ///
    /// Both columns are plain items. A system sidebar floats over the window as an inset
    /// glass panel on macOS 26; a plain item stays flush with the window's edge, a
    /// hairline between it and the pane, on every system.
    static func makeSplit(sidebar: NSViewController, detail: NSViewController) -> NSSplitViewController {
        let split = NSSplitViewController()
        let sidebarItem = NSSplitViewItem(viewController: sidebar)
        sidebarItem.minimumThickness = sidebarWidth
        sidebarItem.maximumThickness = 280
        sidebarItem.canCollapse = false
        // As a system sidebar holds its width: the window's extra width goes to the pane.
        sidebarItem.holdingPriority = .init(NSLayoutConstraint.Priority.defaultLow.rawValue + 10)
        split.addSplitViewItem(sidebarItem)
        let detailItem = NSSplitViewItem(viewController: detail)
        detailItem.minimumThickness = minContentWidth
        split.addSplitViewItem(detailItem)
        return split
    }

    private func makeWindow() -> NSWindow {
        let sidebar = NSHostingController(rootView: SettingsSidebar(navigation: navigation, peers: store.peers))
        let detail = NSHostingController(rootView: SettingsDetail(
            navigation: navigation, model: model, store: store, workflowNavigation: workflowNavigation,
            openAppearance: { [weak self] in self?.showAppearance() },
            openNotifications: { [weak self] in self?.showNotificationSettings() },
            openPermissions: { [weak self] in self?.present(tab: .permissions) },
            openSetup: { [weak self] in self?.openSetup?() },
            retitle: { [weak self] title in self?.window.title = title }
        ))
        sidebar.sizingOptions = []
        detail.sizingOptions = []
        let window = NSWindow(contentViewController: Self.makeSplit(sidebar: sidebar, detail: detail))
        window.backgroundColor = Palette.content
        window.styleMask = [.titled, .closable, .resizable, .fullSizeContentView]
        // Comes to the Space the user is on instead of pulling them back to its own.
        // The panes stop at contentMaxSize, so the green button zooms, never goes full screen.
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenNone]
        window.contentMinSize = NSSize(width: Self.minContentWidth + Self.sidebarWidth, height: Self.minContentHeight)
        window.contentMaxSize = NSSize(width: 760 + 280, height: 940)
        // Each column's fill runs to the top of the window, with no strip of the bar's own.
        // No toolbar: the title bar keeps its plain height, as the workspace window's does.
        window.titlebarAppearsTransparent = true
        // Each pane names itself in its header, as in System Settings.
        window.titleVisibility = .hidden
        window.title = (navigation.tab ?? .general).title
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName(Self.frameName)
        NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        return window
    }
}

/// The pane shown, so the controller can open one from elsewhere. The last one picked
/// opens again after a relaunch.
@MainActor
@Observable
final class SettingsNavigation {
    static let lastTabKey = "settings.lastTab"
    @ObservationIgnored private let defaults: UserDefaults

    var tab: SettingsTab? {
        didSet { defaults.set(tab?.rawValue, forKey: Self.lastTabKey) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        tab = defaults.string(forKey: Self.lastTabKey).flatMap(SettingsTab.init(rawValue:)) ?? .general
    }
}

/// The sidebar: the user's card first, then the panes in groups.
private struct SettingsSidebar: View {
    /// Where the window's close, minimize and zoom buttons end, from its top edge.
    private static let trafficLightsBottom: CGFloat = 24

    @Bindable var navigation: SettingsNavigation
    let peers: PeerExchange
    /// The list takes focus itself, so ↑↓ work without macOS's keyboard navigation turned on.
    @FocusState private var listFocused: Bool

    var body: some View {
        // The rows stop under the title bar instead of scrolling beneath the traffic lights.
        GeometryReader { geometry in
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 12) {
                        row(.profile) {
                            ProfileCard(peers: peers).padding(.vertical, 6)
                        }
                        ForEach(SettingsTab.groups, id: \.self) { group in
                            VStack(spacing: 2) {
                                ForEach(group) { pane in
                                    row(pane) {
                                        HStack(spacing: 8) {
                                            SettingsIcon(tab: pane)
                                            // Regular weight, as System Settings sets its sidebar.
                                            Text(pane.title).font(.body)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .padding(8)
                }
                .clipped()
                .onChange(of: navigation.tab) { _, tab in
                    if let tab { proxy.scrollTo(tab) }
                }
            }
            // The bar without a toolbar leaves almost no safe area, so the card would sit
            // in the traffic lights' row: they end 24 pt down, the rows start below them.
            .padding(.top, max(geometry.safeAreaInsets.top, Self.trafficLightsBottom))
        }
        .ignoresSafeArea(.container, edges: .top)
        .focusable()
        .focused($listFocused)
        .focusEffectDisabled()
        .onKeyPress(.upArrow) { step(by: -1) }
        .onKeyPress(.downArrow) { step(by: 1) }
        .onAppear { listFocused = true }
        .background { BellLayout.sidebarFill.ignoresSafeArea() }
    }

    private func row<Label: View>(_ pane: SettingsTab, @ViewBuilder label: () -> Label) -> some View {
        let selected = (navigation.tab ?? .general) == pane
        return Button {
            navigation.tab = pane
            listFocused = true
        } label: {
            label()
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                // The workspace sidebar's selection, so both windows pick the same way.
                .background(selected ? BellLayout.selectionFill : .clear,
                            in: RoundedRectangle(cornerRadius: BellLayout.rowRadius + 2, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .id(pane)
    }

    private func step(by offset: Int) -> KeyPress.Result {
        let panes = [.profile] + SettingsTab.groups.flatMap { $0 }
        guard let index = panes.firstIndex(of: navigation.tab ?? .general),
              panes.indices.contains(index + offset) else {
            return .ignored
        }
        navigation.tab = panes[index + offset]
        return .handled
    }
}

/// The pane picked in the sidebar.
private struct SettingsDetail: View {
    let navigation: SettingsNavigation
    let model: SettingsModel
    let store: SessionStore
    let workflowNavigation: WorkflowSettingsNavigation
    let openAppearance: () -> Void
    let openNotifications: () -> Void
    let openPermissions: () -> Void
    let openSetup: () -> Void
    /// For the Window menu and VoiceOver; the title itself is hidden.
    let retitle: (String) -> Void

    var body: some View {
        let tab = navigation.tab ?? .general
        SettingsPage(tab: tab, model: model, store: store, workflowNavigation: workflowNavigation,
                     openAppearance: openAppearance,
                     openNotifications: openNotifications, openPermissions: openPermissions, openSetup: openSetup)
            .onChange(of: tab) { _, tab in retitle(tab.title) }
    }
}

/// One pane. Its form fits the window and supplies overflow scrolling.
private struct SettingsPage: View {
    let tab: SettingsTab
    let model: SettingsModel
    let store: SessionStore
    let workflowNavigation: WorkflowSettingsNavigation
    let openAppearance: () -> Void
    let openNotifications: () -> Void
    let openPermissions: () -> Void
    let openSetup: () -> Void

    var body: some View {
        styledPane
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            // The traffic lights are over the sidebar, so the pane starts at the window's
            // top edge instead of under an empty title bar.
            .ignoresSafeArea(.container, edges: .top)
            .background { BellLayout.contentFill.ignoresSafeArea() }
    }

    @ViewBuilder private var styledPane: some View {
        if #available(macOS 15, *) {
            pane.formStyle(SettingsCardFormStyle())
        } else {
            pane.formStyle(.grouped).scrollContentBackground(.hidden)
        }
    }

    @ViewBuilder private var pane: some View {
        switch tab {
            case .profile: PeerSettings(peers: store.peers)
            case .messages: MessageSettings(openNotifications: openNotifications)
            case .general: GeneralSettings(model: model, store: store)
            case .notifications: NotificationSettings(store: store, openAppearance: openAppearance)
            case .reminders: ReminderSettings(holidays: store.holidays, notifier: store.notifier)
            case .appearance: DesktopSettings()
            case .permissions: PermissionSettings(model: model, store: store, openSetup: openSetup)
            case .workflows: WorkflowSettings(store: store, navigation: workflowNavigation)
            case .tools: ToolSettings()
            case .channels: ChannelSettings(feishu: store.feishu)
            case .transfer: ToolSettingsTransferPane()
            case .diagnostics: ConnectionDiagnostics(model: model, store: store, openNotifications: openNotifications,
                                                     openPermissions: openPermissions)
            case .about: AboutSettings(model: model, store: store)
        }
    }
}

/// On macOS 15 and later the Form's actual section/row subviews keep their
/// native bindings and controls, while the window decides how cards are painted.
@available(macOS 15, *)
private struct SettingsCardFormStyle: FormStyle {
    func makeBody(configuration: Configuration) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Group(sections: configuration.content) { sections in
                    ForEach(sections) { section in
                        if !section.content.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                if !section.header.isEmpty {
                                    ForEach(section.header) { header in
                                        header.font(.groupName).accessibilityAddTraits(.isHeader)
                                    }
                                    .padding(.horizontal, 12)
                                }
                                VStack(alignment: .leading, spacing: 0) {
                                    ForEach(section.content) { row in
                                        if row.id != section.content.first?.id {
                                            Divider().padding(.horizontal, 12)
                                        }
                                        row
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 8)
                                    }
                                }
                                // Outlined when the user asked for more contrast, as other cards are.
                                .modifier(SessionGroupSurface())
                                if !section.footer.isEmpty {
                                    ForEach(section.footer) { footer in
                                        footer.font(.callout).foregroundStyle(.secondary)
                                    }
                                    .padding(.horizontal, 12)
                                }
                            }
                        }
                    }
                }
            }
            .padding(16)
        }
        .labeledContentStyle(SettingsLabeledRowStyle())
        .toggleStyle(SettingsSwitchRowStyle())
    }
}

@available(macOS 15, *)
private struct SettingsRowLabel<Content: View>: View {
    let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Group(subviews: content) { views in
                ForEach(views) { view in
                    if view.id == views.first?.id {
                        view
                    } else {
                        // 11 pt, the size System Settings gives a row's explanation.
                        view.font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

@available(macOS 15, *)
private struct SettingsLabeledRowStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            SettingsRowLabel(content: configuration.label)
            Spacer(minLength: 0)
            configuration.content
        }
    }
}

@available(macOS 15, *)
private struct SettingsSwitchRowStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            SettingsRowLabel(content: configuration.label)
                .accessibilityHidden(true)
            Spacer(minLength: 0)
            // System Settings uses the small switch; the regular one is a size up from it.
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
    }
}

enum SettingsTab: String, CaseIterable, Identifiable {
    /// 同事互传: the user's card on top of the sidebar.
    case profile
    case general, messages, notifications, reminders, appearance, permissions, workflows, tools, channels, transfer, diagnostics, about

    var id: Self { self }

    /// The panes under the card, in groups set apart as System Settings sets its own.
    static let groups: [[SettingsTab]] = [
        [.general, .appearance],
        [.notifications, .reminders],
        // Both reach people: colleagues on the network, and the user on Feishu.
        [.messages, .channels],
        [.workflows, .tools, .transfer],
        [.permissions, .diagnostics],
        [.about],
    ]

    var title: String {
        switch self {
        case .profile: "同事互传"
        case .general: "通用"
        case .messages: "消息"
        case .notifications: "通知"
        case .reminders: "定时提醒"
        case .appearance: "外观"
        case .permissions: "权限"
        case .workflows: "工作流"
        case .tools: "工具"
        case .channels: "飞书机器人"
        case .transfer: "导入与导出"
        case .diagnostics: "连接诊断"
        case .about: "关于"
        }
    }

    var symbol: String {
        switch self {
        case .profile: "person.crop.circle"
        case .general: "gearshape"
        case .messages: "bubble.left.and.bubble.right"
        case .notifications: "bell"
        case .reminders: "alarm"
        case .appearance: "menubar.dock.rectangle"
        case .permissions: "hand.raised"
        case .workflows: "flowchart"
        case .tools: "wrench.and.screwdriver"
        case .channels: "paperplane"
        case .transfer: "arrow.up.arrow.down"
        case .diagnostics: "stethoscope"
        case .about: "info.circle"
        }
    }

    /// The colour of the pane's icon tile, as each pane of System Settings has its own.
    var tint: Color {
        switch self {
        case .profile, .permissions: .blue
        case .general, .about: .gray
        case .notifications: .red
        case .reminders: .orange
        case .appearance: .indigo
        case .workflows: .purple
        case .tools: .brown
        case .channels: .cyan
        case .transfer: .teal
        case .messages, .diagnostics: .green
        }
    }

    /// What the pane holds, under its name in the header.
    var summary: String {
        switch self {
        case .profile: "同事在局域网里看到的你"
        case .general: "开机启动、Claude Code 连接、终端和快捷键"
        case .messages: "和同事聊天：怎样发送、同事能看到什么，以及戳一戳和通知"
        case .notifications: "会话需要你时，用哪种方式、在什么时候通知你"
        case .reminders: "到点提醒你的事，以及按哪些工作日提醒"
        case .appearance: "菜单栏图标、面板样式和桌面角色"
        case .permissions: "\(AppBrand.displayName) 用到的 macOS 权限，以及没开时会少什么"
        case .workflows: "后台任务的代理，以及开发任务、代码审查和周报的做法"
        case .tools: "侧栏里放哪些工具，工具箱和网络页显示哪些卡片"
        case .channels: "同事在飞书里审代码、提需求、闲聊，只理开通了的人"
        case .transfer: "把快捷链接、常用命令和工具箱配置存成文件，换电脑或发给同事"
        case .diagnostics: "检查 Claude Code、会话事件、命令行工具、终端定位和权限。测试只在点按钮后运行"
        case .about: "版本、更新和数据"
        }
    }
}

/// A white symbol on the pane's coloured tile, the icon System Settings gives its panes.
struct SettingsIcon: View {
    let tab: SettingsTab
    var size: CGFloat = 20

    var body: some View {
        Image(systemName: tab.symbol)
            .font(.system(size: size * 0.55, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(tab.tint, in: RoundedRectangle(cornerRadius: size * 0.25, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// The top of a pane: its icon, its name and what it holds, on one short row, sized as
/// the first card of a System Settings pane so the pane's own settings start high.
struct SettingsPaneHeader: View {
    let tab: SettingsTab

    init(_ tab: SettingsTab) {
        self.tab = tab
    }

    var body: some View {
        HStack(spacing: 12) {
            SettingsIcon(tab: tab, size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(tab.title).font(.headline)
                Text(tab.summary)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// One label per action, whichever tab it is on. A permission is explained in full on
/// 权限; other tabs show a short status and the way there.
enum SettingsAction {
    static let allowNotifications = "允许通知"
    /// Opens the System Settings pane of the permission it sits beside.
    static let openSystemSettings = "打开系统设置"
    static let showPermissions = "前往权限设置"
    static let showNotifications = "前往通知设置"
    static let showAppearance = "前往外观设置"
}

struct GeneralSettings: View {
    let model: SettingsModel
    let store: SessionStore

    @AppStorage(TerminalApp.defaultsKey) private var storedTerminal = ""
    @AppStorage(TerminalJumper.zoomSplitKey) private var zoomSplit = false
    @AppStorage(TerminalJumper.switchBranchKey) private var switchBranch = false

    var body: some View {
        Form {
            Section { SettingsPaneHeader(.general) }
            Section {
                if model.loginItemState == .approvalRequired {
                    // Both ways out sit at the row's end, as every row's actions do.
                    LabeledContent {
                        HStack(spacing: 8) {
                            Button("撤回请求") { model.setLaunchAtLogin(false) }
                            Button(SettingsAction.openSystemSettings) { SMAppService.openSystemSettingsLoginItems() }
                        }
                    } label: {
                        Text("开机时启动：等待批准")
                        Text(model.loginItemState.guidance)
                    }
                } else {
                    Toggle(isOn: Binding(get: { model.loginItemState.requestsLaunch },
                                         set: { model.setLaunchAtLogin($0) })) {
                        Text("开机时启动")
                        Text("\(model.loginItemState.title)：\(model.loginItemState.guidance)")
                    }
                    .disabled(model.loginItemState == .unavailable)
                }
                if let error = model.loginItemError {
                    LabeledContent {
                        Button("重试", action: model.retryLoginItem)
                    } label: {
                        InlineError(error)
                    }
                }
            }
            Section("Claude Code") {
                connectionRow
                LabeledContent("claude 的位置") {
                    HStack(spacing: 12) {
                        claudePathText
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Button(store.claude == .notFound ? "选择…" : "更改…") { ClaudePicker.choose(store: store) }
                    }
                }
            }
            // Notifications are what the hooks are for: say so, then let the user ask.
            if store.hooks.isReady && store.notifier.permission == .notAsked {
                Section {
                    LabeledContent {
                        Button(SettingsAction.allowNotifications) { Task { await store.notifier.requestPermission() } }
                    } label: {
                        Text("还没允许通知")
                        Text("等你确认、出错或长回合做完时发通知，点一下回到那个终端")
                    }
                }
            }
            terminalSection
            Section("快捷键") {
                ForEach(Shortcut.allCases) { shortcut in
                    ShortcutRow(shortcut: shortcut, hotKeys: .shared)
                }
            }
        }
    }

    private var terminal: TerminalApp {
        TerminalApp.resolve(stored: storedTerminal.isEmpty ? nil : storedTerminal,
                            isInstalled: model.installedTerminals.contains)
    }

    /// Where new sessions open. Any terminal works for going back to a session; these
    /// three are the ones LUMO can open a tab in and find the exact tab again.
    private var terminalSection: some View {
        Section("终端") {
            LabeledContent {
                Picker("新会话打开位置", selection: Binding(get: { terminal }, set: { storedTerminal = $0.rawValue })) {
                    ForEach(TerminalApp.allCases) { app in
                        Text(pickerTitle(app)).tag(app)
                    }
                }
                .labelsHidden()
                .fixedSize()
            } label: {
                Text("新会话打开位置")
                Text(terminal == .terminal ? "跳回时能定位到窗口和标签页" : "跳回时能定位到标签页和分屏")
            }
            if let version = model.outdatedTerminals[terminal], let page = terminal.downloadPage {
                LabeledContent {
                    Link("更新", destination: page)
                } label: {
                    Text(terminal.outdatedNote(version))
                    Text("更新前，新会话打不开，跳回时也找不到具体分屏")
                }
            } else if let app = suggestedDownload, let page = app.downloadPage {
                LabeledContent {
                    Link("下载", destination: page)
                } label: {
                    if app == terminal {
                        Text("\(app.title) 还没安装")
                        Text("安装前，新会话打不开")
                    } else {
                        Text("推荐 Ghostty")
                        Text("免费开源，跳回时能定位到具体分屏")
                    }
                }
            }
            // Only Ghostty's jump script can zoom a split, so the toggle belongs to it.
            if terminal == .ghostty {
                Toggle(isOn: $zoomSplit) {
                    Text("跳回后放大分屏")
                    Text("再按一次放大分屏的快捷键可还原")
                }
            }
            Toggle(isOn: $switchBranch) {
                Text("回到会话时自动切回它的分支")
                Text("目录被别的会话切到其他分支时直接切回去，不再先问；有未提交的改动或同目录还有会话在运行时不切换，并说明原因")
            }
        }
    }

    private func pickerTitle(_ app: TerminalApp) -> String {
        if !model.installedTerminals.contains(app) { return "\(app.title)（未安装）" }
        return model.outdatedTerminals[app] == nil ? app.title : "\(app.title)（需更新）"
    }

    /// The picked terminal when it is missing, else Ghostty when it is.
    private var suggestedDownload: TerminalApp? {
        if !model.installedTerminals.contains(terminal) { return terminal }
        return model.installedTerminals.contains(.ghostty) ? nil : .ghostty
    }

    /// UI_DESIGN.md §6: lamp, state, and the one action that changes it. Disconnecting
    /// asks nothing: connecting again undoes it.
    private var connectionRow: some View {
        let hooks = store.hooks
        return HStack(spacing: 8) {
            LampView(kind: connectionLamp(hooks))
            VStack(alignment: .leading, spacing: 2) {
                Text(connectionText(hooks))
                if let problem = hooks.problem ?? hooks.listenerProblem {
                    Text(problem).font(.rowDetail).foregroundStyle(Color.bellRed).textSelection(.enabled)
                } else if hooks.isReady, let last = hooks.lastEventAt {
                    Text(HookController.lastEventText(last))
                        .font(.rowDetail)
                        .foregroundStyle(.secondary)
                } else if hooks.isReady {
                    Text("在 Claude Code 里操作一次，确认能收到事件")
                        .font(.rowDetail)
                        .foregroundStyle(.secondary)
                }
                // Connecting edits the user's own Claude Code settings: say so where it happens.
                HStack(spacing: 6) {
                    Text("连接会在 ~/.claude/settings.json 里加几条钩子")
                        .font(.rowDetail)
                        .foregroundStyle(.secondary)
                    HookChangesButton().font(.rowDetail)
                }
            }
            Spacer(minLength: 8)
            if let file = hooks.problemFile {
                Button("在访达中显示") {
                    NSWorkspace.shared.activateFileViewerSelecting([file])
                }
            }
            if !hooks.isReady {
                Button(hooks.connection == .notConnected ? "连接" : "重新连接") { hooks.connect() }
            }
            if hooks.connection != .notConnected {
                Button("断开") { hooks.disconnect() }
            }
        }
    }

    private func connectionLamp(_ hooks: HookController) -> LampKind {
        switch hooks.connection {
        // Amber means "waiting for you" everywhere else: an unproven connection stays grey.
        case .connected: !hooks.isReady ? .failed : (hooks.lastEventAt == nil ? .faint : .completed)
        case .stale: .failed
        case .notConnected: hooks.problem == nil ? .faint : .failed
        }
    }

    private func connectionText(_ hooks: HookController) -> String {
        switch hooks.connection {
        case .notConnected: "未连接"
        case .stale: "连接已失效"
        case .connected:
            if !hooks.isReady { "通知不可用" }
            else if hooks.lastEventAt == nil { "已连接，还没收到事件" }
            else { "已连接" }
        }
    }

    /// The path when found; a missing `claude` is the one failure that stops everything,
    /// so it reads as an error, not as another grey path.
    @ViewBuilder private var claudePathText: some View {
        switch store.claude {
        case .ready(let url):
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            Text(url.path.hasPrefix(home) ? "~" + url.path.dropFirst(home.count) : url.path)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(.secondary)
        case .notFound:
            Text("找不到 claude").foregroundStyle(Color.bellRed)
        case .locating:
            Text("正在查找…").foregroundStyle(.secondary)
        }
    }

}

struct NotificationSettings: View {
    let store: SessionStore
    let openAppearance: () -> Void

    @AppStorage(Notifier.Key.waiting) private var notifyWaiting = true
    @AppStorage(Notifier.Key.failed) private var notifyFailed = true
    @AppStorage(Notifier.Key.done) private var notifyDone = true
    @AppStorage(Notifier.Key.milestone) private var notifyMilestone = true
    @AppStorage(Notifier.Key.showContent) private var showContent = true
    @AppStorage(Notifier.Key.longRound) private var longRound = NoticePrefs.longRoundChoices[0]
    @AppStorage(Notifier.Key.system) private var systemNotices = true
    @AppStorage(Notifier.Key.bubble) private var bubbles = true
    @AppStorage(Notifier.Key.sound) private var sound = true
    @AppStorage(Notifier.Key.assigned) private var notifyAssigned = true
    @AppStorage(Notifier.Key.peers) private var notifyPeers = true
    @AppStorage(ReviewBadge.key) private var reviewBadge = true
    @AppStorage(Entry.desktopKey) private var desktopIcon = true
    @State private var testing = false
    @State private var testResult: String?

    var body: some View {
        Form {
            Section { SettingsPaneHeader(.notifications) }
            Section("通知方式") {
                Toggle(isOn: $systemNotices) {
                    Text("系统通知")
                    Text(systemChannelNote)
                }
                // Asking is one click anywhere; a refusal is fixed in System Settings, opened from here.
                if systemNotices && !store.notifier.systemChannelAvailable {
                    if store.notifier.permission == .notAsked {
                        Button(SettingsAction.allowNotifications) { Task { await store.notifier.requestPermission() } }
                    } else if store.notifier.permission != .unknown {
                        Button(SettingsAction.openSystemSettings) { Notifier.settingsURL.map { _ = NSWorkspace.shared.open($0) } }
                    }
                }
                Toggle(isOn: $bubbles) {
                    Text("桌面角色旁的气泡")
                    Text(store.notifier.bubbleChannelEnabled
                         ? "点气泡回到终端；等你确认或出错时会保留"
                         : desktopIcon ? "应用内气泡已关闭" : "要先开启桌面角色")
                }
                .disabled(!desktopIcon)
                if !desktopIcon {
                    Button(SettingsAction.showAppearance, action: openAppearance)
                }
                Toggle(isOn: $sound) {
                    Text("提示音")
                    Text("通知或气泡出现时响一声。专注模式只让系统通知静音，开会时请用会议模式")
                }
                if !store.notifier.hasEnabledDeliveryChannel && store.notifier.permission != .unknown {
                    Label("当前没有可用的通知方式。打开系统通知或桌面气泡后，下面的通知才会发出来", systemImage: "bell.slash")
                        .foregroundStyle(.secondary)
                }
            }
            Section("什么时候通知") {
                Toggle("等你确认时", isOn: $notifyWaiting)
                Toggle(isOn: $notifyFailed) {
                    Text("出错时")
                    Text("会话出错，或代码审查、周报、小结没做成")
                }
                Toggle(isOn: $notifyDone) {
                    Text("长回合做完时")
                    Text("短回合做完不打扰你；代码审查、周报、小结做完也算")
                }
                LabeledContent("超过多久算长回合") {
                    Picker("超过多久算长回合", selection: $longRound) {
                        ForEach(NoticePrefs.longRoundChoices, id: \.self) { seconds in
                            Text(Copy.roundLength(seconds)).tag(seconds)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                .disabled(!notifyDone)
                Toggle(isOn: $notifyMilestone) {
                    Text("节点快到时")
                    Text("开发任务的节点前一天和当天各通知一次，已完成的任务不通知")
                }
                Toggle(isOn: $notifyAssigned) {
                    Text("有 MR 请你审查时")
                    Text("新的 MR 把你列为审查人，或同事戳你催审")
                }
                Toggle(isOn: $notifyPeers) {
                    Text("同事发来消息时")
                    Text("同事发来的审查报告和消息")
                }
            }
            Section("待处理数量") {
                Toggle(isOn: $reviewBadge) {
                    Text("侧边栏「代码审查」显示红色数字")
                    Text("数的是等你审查的 MR 和同事发来、还没处理的报告与消息。它不是未读数：打开看过不会减少，要审过 MR，或在「代码审查」页里标为已处理才会减少。关掉后只是不显示数字，页面里照样分组列出")
                }
            }
            // The row names itself; a header with the same words would say it twice.
            Section {
                MeetingModeRow()
            }
            Section {
                Toggle(isOn: $showContent) {
                    Text("通知里显示具体内容")
                    Text("同时应用于系统通知和桌面气泡；关掉后只显示项目和状态")
                }
            }
            // Where people look when a notice never came; the same test as 连接诊断.
            Section {
                LabeledContent {
                    Button("发送测试通知") {
                        testing = true
                        testResult = nil
                        Task {
                            let sent = await store.notifier.sendTestNotification()
                            testResult = sent ? "已交给 macOS，没看到横幅时可查看通知中心" : "测试没发出，请检查系统通知开关和 macOS 设置"
                            testing = false
                        }
                    }
                    .disabled(testing || !store.notifier.systemChannelAvailable)
                } label: {
                    Text("测试通知")
                    Text(testResult ?? (store.notifier.systemChannelAvailable
                        ? "测试一条系统通知，不测试桌面气泡"
                        : "系统通知开启并获得 macOS 允许后可测试"))
                }
            }
        }
        .onChange(of: store.notifier.systemChannelAvailable) { _, _ in testResult = nil }
    }

    private var systemChannelNote: String {
        guard systemNotices else { return "已在应用内关闭" }
        switch store.notifier.permission {
        case .unknown: return "正在检查 macOS 权限…"
        case .notAsked: return "等待 macOS 授权"
        case .denied: return "已被 macOS 阻止"
        case .allowed:
            return store.notifier.systemChannelAvailable
                ? "已启用，显示方式由 macOS 通知设置决定"
                : "macOS 没有启用可见的通知位置"
        }
    }
}

struct PermissionSettings: View {
    let model: SettingsModel
    let store: SessionStore
    let openSetup: () -> Void

    var body: some View {
        Form {
            Section { SettingsPaneHeader(.permissions) }
            Section {
                LabeledContent {
                    notificationStatus
                } label: {
                    Text("通知")
                    Text(Self.notificationDetail(store.notifier.permission, canPresent: store.notifier.systemCanPresent))
                }
                if store.notifier.permission == .allowed {
                    LabeledContent {
                        previewStatus
                    } label: {
                        Text("通知预览")
                        Text("关着时横幅只显示「1 个通知」")
                    }
                }
                LabeledContent {
                    accessibilityStatus
                } label: {
                    Text("辅助功能")
                    Text("跳回终端后，用一圈边框标出是哪个分屏。只读分屏的位置")
                }
            }
            // One row per installed terminal; what the permission is for is said once.
            let terminals = TerminalApp.allCases.filter(model.installedTerminals.contains)
            if !terminals.isEmpty {
                Section {
                    ForEach(terminals) { app in
                        LabeledContent(app.title) { automationStatus(app) }
                    }
                } header: {
                    Text("控制终端")
                } footer: {
                    Text("跳回会话所在的标签页，在这里打开新会话")
                }
            }
            Section {
                LabeledContent {
                    Button("打开设置引导…", action: openSetup)
                } label: {
                    Text("设置引导")
                    Text("第一次打开时的那一页，没开的项可以在这里一次开完")
                }
            }
        }
    }

    private var allowedStatus: some View {
        HStack(spacing: 4) {
            LampView(kind: .completed)
            Text("已允许").foregroundStyle(.secondary)
        }
    }

    /// The full story; 通知 and 连接诊断 say it in a word and link here.
    static func notificationDetail(_ permission: Notifier.Permission, canPresent: Bool) -> String {
        switch permission {
        case .unknown: "正在检查 macOS 权限…"
        case .notAsked: "还没询问。允许后，等你确认、出错或长回合做完时发系统通知"
        case .denied: "已被 macOS 阻止。在系统设置里打开后才能收到系统通知"
        case .allowed: canPresent
            ? "等你确认、出错或长回合做完时发系统通知"
            : "已允许，但横幅和通知中心都关着，通知不会出现"
        }
    }

    @ViewBuilder private var accessibilityStatus: some View {
        if model.accessibilityAllowed {
            allowedStatus
        } else {
            Button(SettingsAction.openSystemSettings) {
                // Asking adds the app to the list; the pane is where the switch is.
                TerminalHighlight.askPermission()
                NSWorkspace.shared.open(SetupModel.accessibilitySettingsURL)
            }
        }
    }

    @ViewBuilder private var notificationStatus: some View {
        switch store.notifier.permission {
        case .allowed where store.notifier.systemCanPresent:
            allowedStatus
        case .notAsked:
            Button(SettingsAction.allowNotifications) { Task { await store.notifier.requestPermission() } }
        case .allowed, .denied:
            Button(SettingsAction.openSystemSettings) { Notifier.settingsURL.map { _ = NSWorkspace.shared.open($0) } }
        case .unknown:
            EmptyView()
        }
    }

    @ViewBuilder private var previewStatus: some View {
        if store.notifier.previewsHidden {
            Button(SettingsAction.openSystemSettings) { Notifier.settingsURL.map { _ = NSWorkspace.shared.open($0) } }
        } else {
            allowedStatus
        }
    }

    @ViewBuilder private func automationStatus(_ app: TerminalApp) -> some View {
        switch model.automation[app] ?? .targetNotRunning {
        case .allowed:
            allowedStatus
        case .denied:
            Button(SettingsAction.openSystemSettings) { NSWorkspace.shared.open(AutomationPermission.settingsURL) }
        case .notAsked:
            Text("第一次跳转时会询问").foregroundStyle(.secondary)
        case .targetNotRunning:
            Text("没在运行").foregroundStyle(.secondary)
        }
    }
}

struct AboutSettings: View {
    let model: SettingsModel
    let store: SessionStore

    @AppStorage(DeveloperLogs.modeKey) private var developerMode = false
    @AppStorage(AppLog.verboseKey) private var verboseLog = false
    @ViewState private var showsNotes = false
    @ViewState private var showsLogs = false
    @ViewState private var pageSize = CGSize.zero

    private var updates: UpdateChecker { store.updates }

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "开发版"
        return "版本 \(short)"
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 16) {
                    BellAppIcon(size: 56)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(AppBrand.displayName).font(.panelHeader)
                        Text(version).foregroundStyle(.secondary)
                        Text("你的 Mac 开发工作台。找会话、接着做任务，随手打开常用工具。")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 4)
                LabeledContent {
                    Button("查看") { showsNotes = true }
                } label: {
                    Text("更新说明")
                    Text("这一版新增了什么")
                }
                if updates.currentVersion != nil {
                    LabeledContent {
                        updateStatus
                    } label: {
                        Text("软件更新")
                        if case .failed(let reason) = updates.state {
                            Text(reason)
                        } else if case .installFailed(_, let message) = updates.state {
                            Text(message)
                        }
                    }
                }
            }
            Section("数据") {
                Text("会话状态和会话事件只在本机处理。发起代码审查时，所选代码差异会交给你配置的 Claude Code 模型。")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                LabeledContent("数据文件夹") {
                    Button("在访达中显示") {
                        NSWorkspace.shared.activateFileViewerSelecting([BellPaths.supportDirectory])
                    }
                }
            }
            Section("开发者") {
                Toggle(isOn: $developerMode) {
                    Text("开发者模式")
                    Text("查看和导出运行日志，排查问题时用")
                }
                // Hidden with developer mode, so it must not stay on unseen.
                .onChange(of: developerMode) { _, on in if !on { verboseLog = false } }
                if developerMode {
                    LabeledContent {
                        HStack(spacing: 8) {
                            Button("查看…") { showsLogs = true }
                            Button("导出…") { Task { await DeveloperLogs.export(model: model, store: store) } }
                        }
                    } label: {
                        Text("运行日志")
                        Text("最近 7 天的事件和错误，存在本机的「~/Library/Logs/LUMO」，不含提问、回复和会话标题")
                    }
                    Toggle(isOn: $verboseLog) {
                        Text("详细日志")
                        Text("另外记下每个会话事件和每条系统通知，排查状态不对时打开，查完记得关掉")
                    }
                }
            }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { pageSize = $0 }
        .sheet(isPresented: $showsNotes) { WhatsNewView() }
        .sheet(isPresented: $showsLogs) { DeveloperLogsView(model: model, store: store, available: pageSize) }
    }

    @ViewBuilder private var updateStatus: some View {
        HStack(spacing: 8) {
            switch updates.state {
            case .idle:
                EmptyView()
            case .checking:
                Text("正在检查…").foregroundStyle(.secondary)
            case .upToDate:
                Text("已是最新").foregroundStyle(.secondary)
            case .failed:
                Text("检查失败").foregroundStyle(Color.bellRed)
            case .available(let release):
                if release.archive != nil {
                    Button("查看更新内容") { NSWorkspace.shared.open(release.page) }
                        .buttonStyle(.link)
                    Button("下载并安装 \(release.version)") { Task { await updates.install(release) } }
                        .buttonStyle(.borderedProminent)
                } else {
                    Button("下载 \(release.version)") { NSWorkspace.shared.open(release.page) }
                        .buttonStyle(.link)
                }
            case .downloading(_, let progress):
                if let progress {
                    ProgressView(value: progress).frame(width: 80)
                    Text("正在下载 \(Int(progress * 100))%").foregroundStyle(.secondary).monospacedDigit()
                } else {
                    ProgressView().controlSize(.small)
                    Text("正在下载…").foregroundStyle(.secondary)
                }
                Button("取消") { updates.cancelInstall() }
            case .ready(let release):
                Text("\(release.version) 已下载").foregroundStyle(.secondary)
                Button("重启完成更新") { updates.restart() }
                    .buttonStyle(.borderedProminent)
            case .installFailed(let release, _):
                Text("安装失败").foregroundStyle(Color.bellRed)
                Button("重试") { Task { await updates.install(release) } }
                Button("去下载页") { NSWorkspace.shared.open(release.page) }
                    .buttonStyle(.link)
            }
            if showsCheckButton {
                Button("检查更新") { Task { await updates.check() } }
                    .disabled(updates.state == .checking)
            }
        }
    }

    private var showsCheckButton: Bool {
        switch updates.state {
        case .downloading, .ready: false
        default: true
        }
    }
}

/// Lets the user point at a `claude` executable by hand.
@MainActor
enum ClaudePicker {
    static func choose(store: SessionStore) {
        let panel = NSOpenPanel()
        panel.title = "选择 claude 可执行文件"
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        store.useClaude(at: url.path)
    }
}
