import AppKit
import BellCore
import BellHooks
import BellSupport
import BellUI
import QuickLinksFeature
import SwiftUI

/// A borderless panel that can take keyboard focus without activating the app, and
/// shows above full-screen apps.
private final class BellPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

private struct KeyPress: Sendable {
    let windowNumber: Int
    let keyCode: UInt16
    let modifiers: NSEvent.ModifierFlags
    var command: Bool { modifiers.contains(.command) }
    let characters: String?
}

/// Shows the session panel, either hanging from the status item or in a window of its
/// own. `MenuBarExtra` is not used: it cannot be opened from code and cannot float above
/// full-screen apps.
@MainActor
final class PanelController {
    enum Presentation {
        /// Under the status item; goes away on a click elsewhere, Esc, or a jump.
        case popover
        /// A regular window: moved, resized and closed by the user, and left open after
        /// a jump back to a terminal.
        case window
    }

    /// The status item looks pressed while its popover is open; the window shows the
    /// Dock icon while it is open.
    var onVisibilityChange: ((Bool) -> Void)?
    var openSettings: (() -> Void)?
    /// Starts installing the newer release, in Settings › 关于.
    var installUpdate: (() -> Void)?
    /// Opens a review in the review window.
    var openReview: ((String) -> Void)?
    /// Reuses workflow settings when opening a form in the workspace.
    var openWorkflowSettings: ((WorkflowSettingsDestination) -> Void)?
    var openTransferSettings: (() -> Void)?
    /// Opens a weekly report in the weekly window.
    var openWeekly: ((String) -> Void)?
    /// Opens a task's summary in the summary window.
    var openSummary: ((DeliveryKey) -> Void)?
    /// Where the panel hangs from when it opens without a click on the status item.
    var defaultAnchor: (() -> NSRect?)?

    let presentation: Presentation
    private let store: SessionStore
    private let reviews: ReviewStore
    private let weekly: WeeklyStore
    private let state = PanelState()
    private let panel: NSWindow
    private let shape: PanelShapeView
    private var anchor: (() -> NSRect?)?
    private var showingAttachedFilePanel = false
    private var outsideClickMonitor: Any?
    private var keyMonitor: Any?
    private var jumpTask: Task<Void, Never>?
    private var launchTask: Task<Void, Never>?
    /// Sessions being turned into or joined to a requirement, while their transcript is read.
    private var handingOver: Set<String> = []
    /// Whether the store counts this panel as open. A minimized window is not visible yet
    /// was never closed, so `isShown` alone would count it twice when it comes back.
    private var countedOpen = false
    /// When the panel was last put away; nil while it is open, minimized or hidden with
    /// the app included, none of which is a new opening when it comes back.
    private var hiddenAt: Date? = .distantPast
    /// The SwiftUI content, which holds the keyboard while nothing in it has focus.
    private weak var hostingView: NSView?
    /// The glass window's split view, its sidebar column, and what both columns read
    /// about the sidebar's fold.
    private var split: NSSplitViewController?
    private weak var sidebarItem: NSSplitViewItem?
    private let splitSidebar = SplitSidebarState()

    var isShown: Bool { panel.isVisible }
    var isKeyWorkspace: Bool { panel.isKeyWindow }

    @discardableResult
    func searchGlobally() -> Bool {
        guard state.canBrowse(store) else { return false }
        state.showSearch()
        return true
    }

    @discardableResult
    func searchCurrentPage() -> Bool {
        if state.tasksVisible && state.issueCapture == nil { state.focusTaskSearch() }
        else if hasPageSearch { state.focusPageSearch() }
        else if state.reportPage != nil { return state.focusReportSearch() }
        else if state.toolPage == nil, !state.tasksVisible, state.reportPage == nil,
                state.detailSession(store) == nil, state.canBrowse(store) {
            state.showSearch(global: state.isGlobalSearch)
        } else { return false }
        return true
    }

    @discardableResult
    func focusSessionList() -> Bool {
        guard canFocusSessionList else { return false }
        state.requestSessionListFocus()
        return true
    }

    // MARK: - Menu commands

    /// What `searchCurrentPage` acts on; the menu greys ⌘F elsewhere.
    var canSearchCurrentPage: Bool {
        if state.tasksVisible { return state.issueCapture == nil }
        if hasPageSearch { return true }
        if state.reportPage != nil { return !state.showsReportDetail }
        return state.toolPage == nil && state.detailSession(store) == nil && state.canBrowse(store)
    }

    var canSearchGlobally: Bool { state.canBrowse(store) }

    /// A feature page with its own search field is open.
    private var hasPageSearch: Bool {
        guard case let .feature(id) = state.toolPage else { return false }
        return Features.page(id)?.searchable == true
    }

    var canFocusSessionList: Bool {
        sessionPage && state.detailSession(store) == nil && state.canBrowse(store)
            && !state.selectableSessions(store).isEmpty
    }

    private var sessionPage: Bool {
        !state.tasksVisible && state.reportPage == nil && state.toolPage == nil
    }

    var canShowSelectedDetail: Bool {
        sessionPage && state.detailSession(store) == nil && state.selectionShown && selectedSession() != nil
    }

    /// ⌘I: the detail of the row that shows as selected.
    @discardableResult
    func showSelectedDetail() -> Bool {
        guard sessionPage, state.detailSession(store) == nil else { return false }
        return state.openSelectedDetail(in: state.selectableSessions(store))
    }

    /// The name ⌘N's menu item takes on this page.
    var newItemTitle: String {
        if onToolPage { return state.toolPage == .requirements ? "新建需求" : "新建" }
        switch state.reportPage {
        case .reviews: return "新建代码审查"
        case .weekly: return "生成周报"
        case nil: return state.tasksVisible && state.detailID == nil ? "新建任务" : "新建会话"
        }
    }

    /// A tool page that is not a session's detail: its header has no 新建会话, so ⌘N
    /// must not open a terminal in a project the page does not show.
    private var onToolPage: Bool {
        state.toolPage != nil && state.detailSession(store) == nil
    }

    var canCreateOnCurrentPage: Bool {
        if onToolPage { return state.toolPage == .requirements }
        return state.reportPage != nil || (state.tasksVisible && state.detailID == nil) || state.currentProject(store) != nil
    }

    /// ⌘N: a report on its page, a task on the tasks page, a requirement on its page,
    /// nothing on the other tool pages, else a session in the current project.
    @discardableResult
    func newOnCurrentPage() -> Bool {
        if onToolPage {
            guard state.toolPage == .requirements else { return false }
            state.requestRequirementComposer()
            return true
        }
        if let page = state.reportPage {
            state.composeReport(on: page)
            return true
        }
        // On the tasks page ⌘N adds a task, as the + in its header does.
        if state.tasksVisible && state.detailID == nil {
            state.openTaskCreator()
            return true
        }
        guard let project = state.currentProject(store) else { return false }
        launchClaude(project: project)
        return true
    }

    /// ⌘1–⌘9 and ⌘0: the pages in the sidebar's order.
    func showPage(_ number: Int) {
        switch number {
        case 1: state.showAttention(true, store)
        case 2: state.showTasks(true)
        case 3: state.showToolPage(.requirements, store)
        case 4: state.showReportPage(.reviews)
        case 5: state.showReportPage(.weekly)
        case Self.firstToolShortcut...: if let page = Self.toolPage(forShortcut: number) { state.showToolPage(page, store) }
        default: break
        }
    }

    /// 数据, from the 显示 menu: the one page there without a shortcut.
    func showStatsPage() {
        state.showToolPage(.stats, store)
    }

    /// The pages ⌘6 onwards open: 消息, then the tools. 需求 has ⌘3, beside 开发任务;
    /// 数据 has none, so adding it moved no one's shortcut.
    static let shortcutPages = ToolPage.allCases.filter { $0 != .requirements && $0 != .stats }
    /// The number of the first of `shortcutPages`; below it are the work pages, always shown.
    static let firstToolShortcut = 6

    /// The tool page ⌘6 onwards opens; nil past the last page or for one turned off in
    /// Settings › 工具. The numbers stay put when a page is turned off.
    static func toolPage(forShortcut number: Int) -> ToolPage? {
        let index = number - firstToolShortcut
        guard shortcutPages.indices.contains(index) else { return nil }
        let page = shortcutPages[index]
        return ToolVisibility.shared.isShown(page) ? page : nil
    }

    /// ⌃⌘S folds the sidebar only where there is one.
    var canToggleSidebar: Bool { PanelStyle.current == .sidebar && state.canBrowse(store) }

    func toggleSidebar() {
        guard canToggleSidebar else { return }
        let key = PanelView.sidebarCollapsedKey
        UserDefaults.standard.set(!UserDefaults.standard.bool(forKey: key), forKey: key)
    }

    /// The task whose detail is in front, when no session detail covers it.
    private var visibleDetailTask: DevTask? {
        guard state.tasksVisible, state.detailID == nil else { return nil }
        return state.visibleTaskID.flatMap(store.tasks.task)
    }

    var canCycleDetailTab: Bool { state.detailSession(store) != nil || visibleDetailTask != nil }

    /// ⌃Tab and ⌃⇧Tab: the next or previous tab of the open session's or task's detail.
    func cycleDetailTab(by offset: Int) {
        if state.detailSession(store) != nil {
            state.cycleSessionTab(by: offset)
        } else if let task = visibleDetailTask {
            state.cycleDetailTab(of: task, by: offset)
        }
    }

    var canCaptureIssue: Bool { state.tasksVisible && state.detailID == nil }

    /// ⇧⌘N on the tasks page: 记问题, as its button in the header does.
    func captureIssue() {
        guard canCaptureIssue else { return }
        state.captureIssue(project: nil)
    }

    init(store: SessionStore, reviews: ReviewStore, weekly: WeeklyStore, presentation: Presentation) {
        self.store = store
        self.reviews = reviews
        self.weekly = weekly
        self.presentation = presentation
        switch presentation {
        case .popover:
            shape = PanelShapeView(arrow: true)
            panel = Self.makePopover()
        case .window:
            shape = PanelShapeView(arrow: false)
            panel = Self.makeWindow()
        }
        installContent()

        switch presentation {
        case .popover:
            NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification, object: panel, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.hidePopoverUnlessPresentingSheet()
                }
            }
        case .window:
            // The glass split view keeps its sidebar to the window's width and the fold.
            NotificationCenter.default.addObserver(
                forName: NSWindow.didResizeNotification, object: panel, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.fitSplitSidebar() }
            }
            // The fold (⌃⌘S or the sidebar's button), and the glass switch in Settings.
            NotificationCenter.default.addObserver(
                forName: UserDefaults.didChangeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if PanelGlass.isOn != (self.split != nil) { self.installContent() }
                    self.fitSplitSidebar()
                }
            }
            // The close button, ⌘W and the Window menu all close it this way.
            NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: panel, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.didHide() }
            }
            // In the Dock nobody reads it: poll at the background pace until it is back.
            NotificationCenter.default.addObserver(
                forName: NSWindow.didMiniaturizeNotification, object: panel, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.countOpen(false) }
            }
            NotificationCenter.default.addObserver(
                forName: NSWindow.didDeminiaturizeNotification, object: panel, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.countOpen(true) }
            }
        }
    }

    private static func makePopover() -> NSWindow {
        let panel = BellPanel(
            contentRect: NSRect(x: 0, y: 0, width: BellLayout.width(for: .list), height: BellLayout.height + PanelShapeView.arrowHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.isFloatingPanel = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        return panel
    }

    /// The sidebar and the content pane's fill run up behind a transparent title bar, so
    /// the window has no separate grey strip. The sidebar stays in the safe area below the
    /// traffic lights; beside an open sidebar, the content pane's header sits at the
    /// window's top edge. Folded, the sidebar is narrower than the traffic lights, so the
    /// header stays below them.
    private static func makeWindow() -> NSWindow {
        // Roomier than the popover: wide enough beside the sidebar for the detail's two
        // columns. The user's own size wins once saved.
        let width: CGFloat = PanelStyle.current == .sidebar ? 840 : 480
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: 600),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )
        // Kept for the Window menu and the Dock, hidden in the bar.
        window.title = AppBrand.displayName
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.isMovableByWindowBackground = false
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: BellLayout.minWindowWidth, height: 420)
        window.center()
        // Restores the size and place the user left it at, if any.
        // Renamed with the larger default, so a size saved for the old layout is not kept.
        window.setFrameAutosaveName("SessionWindow.v2")
        return window
    }

    // MARK: - Show / hide

    /// - Parameter anchor: the status button's frame in screen coordinates.
    func toggle(anchor: (() -> NSRect?)? = nil) {
        isShown ? hide() : show(anchor: anchor)
    }

    /// - Parameter anchor: where the popover hangs from; the window ignores it.
    func show(anchor: (() -> NSRect?)? = nil) {
        let wasShown = isShown
        // A window that was only minimized or hidden with the app comes back as it was; so
        // does the popover put away a short while ago, as when a click went to another app.
        let keepsPlace = hiddenAt.map { presentation == .popover && state.keepsPlace(hiddenAt: $0) } ?? true
        var placeChanged = false
        if !wasShown {
            placeChanged = state.reopen(store, keepingPlace: keepsPlace)
            let terminal = TerminalApp.current
            state.outdatedTerminal = terminal.outdatedVersion.map { (terminal, $0) }
            countOpen(true)
            // Before activating: the window turns the Dock icon on, and only an app that
            // has one gets the menu bar when it comes forward.
            onVisibilityChange?(true)
        }
        if presentation == .popover {
            self.anchor = anchor
            reposition()
        }
        if panel.isMiniaturized { panel.deminiaturize(nil) }
        // Become the active app while the panel is open, as native menu bar panels do.
        // Without it, controls in the panel lose their click to the app in front, and
        // macOS 14 lets only the active app hand activation over to the terminal.
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        if !wasShown {
            if placeChanged {
                // The sidebar's search field would take the keyboard as the window comes
                // up; the session list takes it instead, so ↑↓ and ↩ work at once. The
                // field gets focus on a click or ⌘F.
                panel.makeFirstResponder(nil)
                state.requestSessionListFocus()
            }
            installMonitors()
        }
        hiddenAt = nil
    }

    /// The desktop icon: brings the window forward, or closes it when it already is.
    /// Brought forward for a session, it shows that session, whatever page was up.
    func toggleFromIcon(focusing sessionID: String? = nil) {
        if isShown && panel.isKeyWindow && NSApp.isActive {
            panel.performClose(nil)
            return
        }
        if let sessionID, let session = store.tracker.live[sessionID] {
            if isShown { state.focus(on: session, store) } else { state.focusOnShow = session.id }
        }
        show()
    }

    /// A notification or bubble was clicked: back to that session's terminal. When the
    /// session is gone, the panel opens instead. Either way the panel shows that session,
    /// now if it is open, otherwise the next time it opens.
    func open(sessionID: String) {
        let session = store.tracker.live[sessionID] ?? store.tracker.recent.first { $0.id == sessionID }
        if let session {
            if isShown { state.focus(on: session, store) } else { state.focusOnShow = session.id }
        }
        guard let session, !session.isEnded else {
            if !isShown { showUnprompted() }
            if session != nil { state.detailID = sessionID }
            return
        }
        activate(session)
    }

    /// A notification about a task was clicked: the panel opens on it.
    func openRequirement(_ id: UUID) {
        if !isShown { showUnprompted() }
        state.openRequirement(id, store)
    }

    func openTask(_ id: UUID) {
        if !isShown { showUnprompted() }
        state.openTask(id)
    }

    func openReport(_ id: String, on page: ReportPage) {
        if !isShown { showUnprompted() }
        state.openReportRecord(id, on: page)
    }

    /// Whether the user is watching this report or its progress here, so its end needs
    /// no notification.
    func isWatchingReport(_ id: String, on page: ReportPage) -> Bool {
        NSApp.isActive && panel.isKeyWindow && state.reportPage == page && state.reportRecordID == id
    }

    /// The 消息 page on the conversation with this id.
    func openConversation(_ id: String) {
        if !isShown { showUnprompted() }
        state.showMessages(conversation: id, store)
    }

    /// Whether the user is reading this conversation here, so a new message in it needs
    /// no notification.
    func isReadingConversation(_ id: String) -> Bool {
        NSApp.isActive && panel.isKeyWindow && state.toolPage == .messages && state.conversationID == id
    }

    func reviewAssigned(_ url: String?) {
        if !isShown { showUnprompted() }
        state.reviewAssigned(url)
    }

    func openQuickLinks() {
        QuickLinksWindow.shared.show(project: state.currentProject(store))
    }

    func hide() {
        guard panel.isVisible else { return }
        panel.orderOut(nil)
        didHide()
    }

    /// Tells the store once per change, so it polls fast only while the panel is up.
    private func countOpen(_ open: Bool) {
        guard open != countedOpen else { return }
        countedOpen = open
        open ? store.panelDidShow() : store.panelDidHide()
    }

    private func didHide() {
        hiddenAt = Date()
        for page in Features.pages { page.panelDidHide?() }
        countOpen(false)
        removeMonitors()
        onVisibilityChange?(false)
        guard presentation == .popover else { return }
        // The panel activated the app; hand the keyboard back to whatever was in front
        // before, unless the settings window is still open.
        let otherWindowOpen = NSApp.windows.contains { $0 !== panel && $0.isVisible && $0.canBecomeMain }
        if NSApp.isActive && !otherWindowOpen {
            NSApp.hide(nil)
        }
    }

    /// The popover gets out of the way of what comes next; the window stays.
    private func dismiss() {
        if presentation == .popover { hide() }
    }

    /// The open-panel shortcut: shows it, or puts it away when it is already in front.
    func toggleUnprompted() {
        switch presentation {
        case .window: toggleFromIcon()
        case .popover: isShown ? hide() : showUnprompted()
        }
    }

    /// Opened by something other than a click on the status item.
    func showUnprompted() {
        switch presentation {
        case .window: show()
        case .popover: if let defaultAnchor { show(anchor: defaultAnchor) }
        }
    }

    /// Keep the popover anchored to the status item without resizing on navigation; the
    /// width follows the layout picked in Settings.
    private func reposition() {
        guard let button = anchor?(),
              let screen = NSScreen.screens.first(where: { $0.frame.contains(button.origin) }) ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        let width = min(BellLayout.width(for: PanelStyle.current), visible.width - 16)
        let top = button.minY - 2
        let height = min(BellLayout.height + PanelShapeView.arrowHeight, top - visible.minY - 8)
        let x = min(max(button.midX - width / 2, visible.minX + 8), visible.maxX - width - 8)
        shape.arrowX = button.midX - x
        panel.setFrame(NSRect(x: x, y: top - height, width: width, height: height), display: true)
        panel.invalidateShadow()
    }

    // MARK: - Content

    /// The panel's content: the glass split view in the window when glass is on,
    /// otherwise one view on the panel's own material.
    private func installContent() {
        if presentation == .window && PanelGlass.isOn {
            // Installing a controller would fit the window to its view: the user's size stays.
            let frame = panel.frame
            panel.contentViewController = makeSplit()
            panel.setFrame(frame, display: true)
            panel.backgroundColor = Palette.content
        } else {
            let frame = panel.frame
            panel.contentViewController = nil
            panel.contentView = makeContent()
            if presentation == .window { panel.setFrame(frame, display: true) }
            split = nil
        }
    }

    private func makeActions() -> PanelActions {
        PanelActions(
            activate: { [weak self] in self?.activate($0) },
            copyResume: { [weak self] in self?.copyResume($0, message: "已复制恢复命令") },
            closeSession: { [weak self] in self?.closeSession($0) },
            reveal: { [weak self] in self?.revealDirectory($0.project.worktree ?? $0.workDirectory) },
            branch: { [weak self] in await self?.branchSession($0, after: $1) },
            revealProject: { [weak self] in self?.revealDirectory($0) },
            launchInProject: { [weak self] in self?.launchClaude(project: $0) },
            launchInFolder: { [weak self] in self?.launchClaude(project: nil) },
            openReview: { [weak self] in
                self?.openReview?($0)
                if self?.presentation == .popover { self?.dismiss() }
            },
            newReview: { [weak self] in
                self?.state.composeReport(on: .reviews, repository: $0)
            },
            openWeekly: { [weak self] in
                self?.openWeekly?($0)
                if self?.presentation == .popover { self?.dismiss() }
            },
            newWeekly: { [weak self] in
                self?.state.composeReport(on: .weekly)
            },
            openWorkflowSettings: { [weak self] in self?.openWorkflowSettings?($0) },
            chooseClaude: { [weak self] in
                guard let self else { return }
                self.dismiss()
                ClaudePicker.choose(store: self.store)
            },
            refreshSessions: { [weak self] in self?.store.pollNow() },
            openTerminalApp: { [weak self] in self?.openTerminalApp(for: $0) },
            connectHooks: { [weak self] in self?.store.hooks.connect() },
            explainHooks: { [weak self] in self?.explainHooks() },
            openSettings: { [weak self] in
                // Settings first: with a window up, hiding the panel keeps the app active.
                self?.openSettings?()
                self?.dismiss()
            },
            openTransferSettings: { [weak self] in
                self?.openTransferSettings?()
                self?.dismiss()
            },
            installUpdate: { [weak self] in
                self?.installUpdate?()
                self?.dismiss()
            },
            askRecords: { [weak self] in self?.askRecords($0) },
            askProject: { [weak self] in self?.askProject($0, in: $1) ?? false },
            continueAsk: { [weak self] in self?.continueAsk($0) },
            askToRequirement: { [weak self] in self?.requirement(from: $0) },
            tasks: TaskActions(
                newTask: { [weak self] session in
                    guard let self else { return }
                    let task = self.store.tasks.add(from: session)
                    self.state.openTask(task.id, focusTitle: true)
                },
                link: { [weak self] session, id in
                    guard let self else { return }
                    self.store.tasks.link(session, to: id)
                    let title = self.store.tasks.task(id)?.title ?? ""
                    self.state.showFeedback("已加入任务「\(title)」", for: session.id)
                },
                unlink: { [weak self] in self?.confirmUnlink($0, from: $1) },
                startSession: { [weak self] in self?.startFirstSession($0, project: $1) },
                open: { [weak self] in self?.state.openTask($0) },
                activate: { [weak self] in self?.activate($0) },
                resume: { [weak self] in self?.resume($0) },
                startIssues: { [weak self] in self?.startIssues($0, numbers: $1) },
                startReview: { [weak self] in self?.startReview($0, number: $1) },
                summarize: { [weak self] session in
                    guard let self else { return }
                    let tasks = self.store.tasks
                    let id = tasks.tasks(containing: session.id).first?.id ?? tasks.add(from: session).id
                    self.state.openTask(id)
                    self.store.summaries.start(DeliveryKey(task: id, repository: session.project.name))
                },
                continueSummary: { [weak self] in self?.continueSummary($0) },
                openSummary: { [weak self] in self?.openSummary?($0) },
                reveal: { [weak self] in self?.revealDirectory($0) },
                openTerminal: { [weak self] in self?.openTerminal(in: $0) },
                resolveConflicts: { [weak self] in self?.resolveConflicts(of: $0, in: $1) },
                pickCheckout: { [weak self] in self?.pickCheckout($1, of: $0) }
            ),
            requirements: RequirementActions(
                analyze: { [weak self] in self?.startAnalysis($0, project: $1, feedback: $2) },
                tidy: { [weak self] in self?.tidyRequirement($0) },
                retryTidying: { [weak self] in self?.retryTidying($0) },
                resume: { [weak self] session in
                    self?.resume(TaskWorkspace(sessionID: session.id, directory: session.directory,
                                               project: ProjectInfo.lookup(cwd: session.directory), at: session.startedAt))
                },
                fromSession: { [weak self] in self?.makeRequirement(from: $0, kind: $1) },
                join: { [weak self] in self?.joinRequirement($0, to: $1) },
                open: { [weak self] in
                    guard let self else { return }
                    self.state.openRequirement($0, self.store)
                }
            )
        )
    }

    private func rootView(_ part: PanelPart, actions: PanelActions) -> some View {
        var root = PanelView(store: store, reviews: reviews, weekly: weekly, state: state, actions: actions,
                             inWindow: presentation == .window)
        root.part = part
        root.split = part == .whole ? nil : splitSidebar
        if part == .content {
            root.sidebarShown = { [weak self] shown in self?.showSplitSidebar(shown) }
        }
        return root
            .environment(\.presentOpenPanel) { [weak self] picker, complete in
                self?.presentFilePanel(picker) { complete(picker.urls) }
            }
            .environment(\.presentSavePanel) { [weak self] picker, complete in
                self?.presentFilePanel(picker) { if let url = picker.url { complete(url) } }
            }
    }

    private func makeContent() -> NSView {
        let content = rootView(.whole, actions: makeActions())
        // A window behind others only comes forward on the first click, as windows do: a
        // click on a row must not jump to a terminal or resume a session unseen.
        let hosting = presentation == .popover ? FirstClickHostingView(rootView: content) : NSHostingView(rootView: content)
        hostingView = hosting
        shape.install(hosting)
        return shape
    }

    // MARK: - Glass split view

    /// A system sidebar, which floats over the window as a glass panel, beside the
    /// content pane. Each column is its own `PanelView` on the same state.
    private func makeSplit() -> NSSplitViewController {
        let actions = makeActions()
        let sidebar = NSHostingController(rootView: rootView(.sidebar, actions: actions))
        let content = NSHostingController(rootView: rootView(.content, actions: actions))
        // The split view sizes the columns, not their SwiftUI content.
        sidebar.sizingOptions = []
        content.sizingOptions = []
        let controller = NSSplitViewController()
        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        // Folding is the app's own (to the icons, ⌃⌘S), not the system's collapse.
        sidebarItem.canCollapse = false
        sidebarItem.holdingPriority = .init(NSLayoutConstraint.Priority.defaultLow.rawValue + 10)
        controller.addSplitViewItem(sidebarItem)
        let contentItem = NSSplitViewItem(viewController: content)
        contentItem.minimumThickness = BellLayout.minWindowWidth - BellLayout.collapsedSidebarWidth
        // The pane runs on under the sidebar, which shows it through its glass; without
        // this the sidebar is an opaque column beside the pane. Its rows keep to the safe area.
        if #available(macOS 26, *) { contentItem.automaticallyAdjustsSafeAreaInsets = true }
        controller.addSplitViewItem(contentItem)
        split = controller
        self.sidebarItem = sidebarItem
        hostingView = content.view
        fitSplitSidebar()
        return controller
    }

    /// The sidebar's width follows the window and the fold, as the flat layout's does.
    private func fitSplitSidebar() {
        guard let sidebarItem else { return }
        let windowWidth = panel.frame.width
        let forcedCompact = windowWidth < BellLayout.expandedSidebarMinWindowWidth
        let compact = forcedCompact || UserDefaults.standard.bool(forKey: PanelView.sidebarCollapsedKey)
        if splitSidebar.compact != compact { splitSidebar.compact = compact }
        if splitSidebar.canToggle == forcedCompact { splitSidebar.canToggle = !forcedCompact }
        let width = compact ? BellLayout.collapsedSidebarWidth : BellLayout.sidebarWidth(for: windowWidth)
        guard sidebarItem.minimumThickness != width || sidebarItem.maximumThickness != width else { return }
        // Lower the floor first, so the pair never says min > max.
        sidebarItem.minimumThickness = min(sidebarItem.minimumThickness, width)
        sidebarItem.maximumThickness = width
        sidebarItem.minimumThickness = width
        split?.splitView.setPosition(width, ofDividerAt: 0)
    }

    /// One column (the list style, or no project yet) hides the sidebar's column.
    private func showSplitSidebar(_ shown: Bool) {
        guard let sidebarItem, sidebarItem.isCollapsed == shown else { return }
        sidebarItem.isCollapsed = !shown
    }

    private func presentFilePanel(_ picker: NSSavePanel, complete: @escaping @MainActor () -> Void) {
        let parent = panel.attachedSheet ?? panel
        guard !showingAttachedFilePanel, parent.attachedSheet == nil else { return }
        showingAttachedFilePanel = true
        let finished: @MainActor (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self else { return }
            showingAttachedFilePanel = false
            if presentation == .popover && panel.isVisible { panel.makeKey() }
            if response == .OK { complete() }
        }
        if presentation == .popover && parent === panel {
            picker.level = panel.level
            picker.collectionBehavior.insert(.fullScreenAuxiliary)
            picker.begin(completionHandler: finished)
        } else {
            picker.beginSheetModal(for: parent, completionHandler: finished)
        }
    }

    private func hidePopoverUnlessPresentingSheet() {
        // A prompt such as Touch ID takes the focus, and its password button is a click outside.
        guard !showingAttachedFilePanel, panel.attachedSheet == nil,
              !Features.pages.contains(where: { $0.holdsPanel?() == true }) else { return }
        hide()
    }

    // MARK: - Actions

    private func launchClaude(project: String?) {
        guard launchTask == nil else { return }
        launchTask = Task {
            defer { launchTask = nil }
            guard case .ready(let executable) = store.claude,
                  FileManager.default.isExecutableFile(atPath: executable.path)
            else {
                launchAlert("请在 \(AppBrand.displayName) 设置中选择可用的 Claude Code 可执行文件。")
                return
            }

            let directory: String?
            if let project {
                directory = await chooseNewSessionFolder(project: project, forDevelopment: true)
            } else {
                directory = chooseLaunchFolder()
            }
            guard let directory else { return }
            await launchClaude(executable: executable, directory: directory)
        }
    }

    /// A workspace with no session starts a new one in its directory.
    private func resume(_ workspace: TaskWorkspace) {
        if let live = workspace.sessionID.flatMap({ store.tracker.live[$0] }) {
            activate(live)
            return
        }
        guard launchTask == nil else { return }
        launchTask = Task {
            defer { launchTask = nil }
            guard case .ready(let executable) = store.claude,
                  FileManager.default.isExecutableFile(atPath: executable.path) else {
                launchAlert("请在 \(AppBrand.displayName) 设置中选择可用的 Claude Code 可执行文件。")
                return
            }

            // The branch the session last worked on, else the one it had when linked.
            var expected = workspace.branch
            if let id = workspace.sessionID, let branch = await store.readWorkBranch(of: id, cwd: workspace.cwd) {
                expected = branch
            }
            let original = ProjectInfo.lookup(cwd: workspace.cwd)
            var directory = workspace.cwd
            // A branch checked out in another folder is found below, by `continueDirectory`.
            if !Self.isDirectory(directory) || original.root != workspace.projectRoot {
                let checkouts = await ProjectCheckout.list(root: workspace.projectRoot)
                    .sorted { ($0.branch == expected ? 0 : 1) < ($1.branch == expected ? 0 : 1) }
                guard isShown else { return }
                let reason = "原工作目录已移除。请选择恢复会话的目录。"
                if checkouts.isEmpty {
                    let alert = NSAlert()
                    alert.messageText = "选择恢复目录"
                    alert.informativeText = reason
                    alert.addButton(withTitle: "选择文件夹…")
                    alert.addButton(withTitle: "取消")
                    dismiss()
                    NSApp.activate()
                    Self.showOnCurrentSpace(alert)
                    guard alert.runModal() == .alertFirstButtonReturn,
                          let selected = chooseLaunchFolder(prompt: "恢复会话") else { return }
                    directory = selected
                } else {
                    guard case .checkout(let selected)? = chooseCheckout(
                        checkouts, projectRoot: workspace.projectRoot, title: "继续工作", message: reason, button: "恢复会话"
                    ) else { return }
                    directory = selected
                }
            }
            if let live = workspace.sessionID.flatMap({ store.tracker.live[$0] }) {
                activate(live)
                return
            }
            // A session whose worktree was removed since, as after merging, has no branch
            // to go back to: it resumes where it was launched.
            let worktreeGone = workspace.checkout != nil && !Self.isDirectory(workspace.workDirectory)
            guard let target = await continueDirectory(
                on: worktreeGone ? nil : expected, checkedIn: directory, projectRoot: workspace.projectRoot,
                launchFolder: directory
            ) else { return }
            await launchClaude(executable: executable, directory: target, resumeSessionID: workspace.sessionID)
        }
    }

    private static func resolved(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
    }

    private static func isDirectory(_ path: String) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &directory) && directory.boolValue
    }

    /// True once the terminal took the command.
    @discardableResult
    private func launchClaude(executable: URL, directory: String, resumeSessionID: String? = nil,
                              extraArguments: [String] = []) async -> Bool {
        guard Self.isDirectory(directory) else {
            launchAlert("选定的工作目录已移除，请重新选择。")
            return false
        }
        do {
            try await TerminalJumper.launchClaude(
                in: .current, executable: executable, directory: directory, resumeSessionID: resumeSessionID,
                extraArguments: extraArguments
            ) { dismiss() }
            dismiss()
            store.pollNow()
            // The terminal can open before Claude registers with its session list.
            Task { [store] in
                try? await Task.sleep(for: .seconds(2))
                store.pollNow()
            }
            return true
        } catch {
            launchAlert(error.localizedDescription)
            return false
        }
    }

    /// A session in the tasks folder, with the weekly and review reports added, asked the
    /// question typed in the search.
    private func askRecords(_ question: String) {
        guard launchTask == nil else { return }
        store.tasks.saveNow()
        launchTask = Task {
            defer { launchTask = nil }
            guard case .ready(let executable) = store.claude,
                  FileManager.default.isExecutableFile(atPath: executable.path) else {
                launchAlert("请在 \(AppBrand.displayName) 设置中选择可用的 Claude Code 可执行文件。")
                return
            }
            let root = store.tasks.root
            try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let others = [WeeklyArchive.defaultRoot, ReviewPreference.reportsRoot]
                .filter { FileManager.default.fileExists(atPath: $0.path) }
            await launchClaude(executable: executable, directory: root.path,
                               extraArguments: RecordQuestion.arguments(question: question, taskRoot: root, others: others))
        }
    }

    /// The session that wrote a summary, in the folder it ran in.
    private func continueSummary(_ run: SummaryRun) {
        guard launchTask == nil, let sessionID = run.sessionID else { return }
        launchTask = Task {
            defer { launchTask = nil }
            guard case .ready(let executable) = store.claude,
                  FileManager.default.isExecutableFile(atPath: executable.path) else {
                launchAlert("请在 \(AppBrand.displayName) 设置中选择可用的 Claude Code 可执行文件。")
                return
            }
            guard Self.isDirectory(run.workspace) else {
                launchAlert("写这份小结的会话已经清理了。可以重新生成小结。")
                return
            }
            await launchClaude(executable: executable, directory: run.workspace, resumeSessionID: sessionID)
        }
    }

    // MARK: - Sessions for requirements

    /// A session that writes the requirement's plan, or looks into its bug, in a checkout
    /// of `project` or a folder picked for it. The session id is chosen here, so the
    /// requirement knows it at once.
    private func startAnalysis(_ id: UUID, project: String?, feedback: String?) {
        guard launchTask == nil, store.requirements.requirement(id) != nil else { return }
        launchTask = Task {
            defer { launchTask = nil }
            guard case .ready(let executable) = store.claude,
                  FileManager.default.isExecutableFile(atPath: executable.path) else {
                launchAlert("请在 \(AppBrand.displayName) 设置中选择可用的 Claude Code 可执行文件。")
                return
            }
            let chosen: String? = if let project {
                await chooseNewSessionFolder(project: project)
            } else {
                chooseLaunchFolder(prompt: "开始分析")
            }
            guard let directory = chosen else { return }
            let written: (brief: URL, folder: URL)
            do {
                guard let result = try store.requirements.writeBrief(
                    for: id, directory: directory, branch: ProjectInfo.lookup(cwd: directory).branch, feedback: feedback
                ) else {
                    launchAlert("需求还没写进文件夹，没法写给会话的说明。看看需求页顶部有没有写入失败的提示")
                    return
                }
                written = result
            } catch {
                launchAlert("没能写出给会话的说明：\(error.localizedDescription)")
                return
            }
            let sessionID = UUID().uuidString.lowercased()
            let arguments = AnalysisBrief.arguments(prompt: AnalysisBrief.prompt(briefPath: written.brief.path),
                                                    sessionID: sessionID, folder: written.folder)
            guard await launchClaude(executable: executable, directory: directory, extraArguments: arguments) else { return }
            store.requirements.recordSession(RequirementSession(id: sessionID, directory: directory, startedAt: Date()), of: id)
        }
    }

    // MARK: - Requirements written up by Claude

    /// The Claude Code LUMO runs in the background, or nil after saying it is missing.
    private var backgroundClaude: URL? {
        guard case .ready(let executable) = store.claude,
              FileManager.default.isExecutableFile(atPath: executable.path) else {
            launchAlert("请在 \(AppBrand.displayName) 设置中选择可用的 Claude Code 可执行文件。")
            return nil
        }
        return executable
    }

    /// 整理成需求: the requirement is in the list at once, Claude writes it up behind it.
    private func tidyRequirement(_ words: String) -> UUID? {
        guard let claude = backgroundClaude else { return nil }
        return store.intakes.start(words, requirements: store.requirements, claude: claude).id
    }

    private func retryTidying(_ id: UUID) {
        guard let claude = backgroundClaude else { return }
        store.intakes.retry(id, requirements: store.requirements, claude: claude)
    }

    // MARK: - Questions about a project

    /// False when nothing was asked, so the words stay in the field.
    private func askProject(_ question: String, in project: String) -> Bool {
        // Claude may read all of the folder: never the whole home folder or disk.
        let path = URL(fileURLWithPath: project).standardizedFileURL.path
        guard path != "/", path != URL(fileURLWithPath: NSHomeDirectory()).standardizedFileURL.path else {
            launchAlert("这个「项目」是整个主目录或磁盘，不能让 Claude 读。请在项目目录里开会话后再问")
            return false
        }
        guard let claude = backgroundClaude else { return false }
        store.asks.ask(question, in: project, claude: claude)
        return true
    }

    /// 开会话深入: a new session in the project that starts from the question and answer.
    private func continueAsk(_ ask: ProjectAsks.Ask) {
        guard case .answered(let answer) = ask.state else { return }
        guard launchTask == nil else {
            launchAlert("上一个会话还在打开，稍后再试")
            return
        }
        launchTask = Task {
            defer { launchTask = nil }
            guard let claude = backgroundClaude else { return }
            await launchClaude(executable: claude, directory: ask.project,
                               extraArguments: [ProjectQuestion.followUpPrompt(question: ask.question, answer: answer)])
        }
    }

    /// 转成需求: the question and its answer, written up by Claude like any typed words.
    private func requirement(from ask: ProjectAsks.Ask) {
        guard case .answered(let answer) = ask.state else { return }
        let project = (ask.project as NSString).lastPathComponent
        let words = "问 \(project)：\(ask.question)\n\nClaude 读代码后的回答：\n\(answer)"
        guard let claude = backgroundClaude else { return }
        // Links in the answer are Claude's, not the user's: only the question's are read.
        let made = store.intakes.start(words, linksIn: ask.question, requirements: store.requirements, claude: claude)
        state.openRequirement(made.id, store)
    }

    /// 转成需求: the session's conversation becomes a requirement, its words kept as the
    /// source. LUMO cannot type into a running session, so the line asking it to write the
    /// requirement and plan up is copied for pasting there.
    private func makeRequirement(from session: Session, kind: Requirement.Kind) {
        // A second click while the transcript is read would make a second requirement.
        guard handingOver.insert(session.id).inserted else { return }
        Task {
            defer { handingOver.remove(session.id) }
            let words = await userWords(of: session)
            let requirements = store.requirements
            let first = words.first ?? ""
            let source = RequirementSource(kind: .claudeSession, capturedAt: Date(), capturedBy: RequirementStore.me,
                                           title: session.title,
                                           details: ["sessionID": session.id, "directory": session.cwd])
            let original = words.joined(separator: "\n\n---\n\n")
            let made = requirements.add(RequirementDraft(title: session.title, body: RequirementBody(background: first), kind: kind),
                                        status: .accepted, reporter: nil, source: source, original: original,
                                        actor: RequirementStore.me, event: "从 Claude 会话转成需求")
            handOver(session, to: made.id, origin: .conversation, words: original, event: "关联 Claude 会话")
        }
    }

    /// 加入需求: the session's discussion becomes the plan of a requirement already written.
    private func joinRequirement(_ session: Session, to id: UUID) {
        guard handingOver.insert(session.id).inserted else { return }
        Task {
            defer { handingOver.remove(session.id) }
            let words = await userWords(of: session).joined(separator: "\n\n")
            handOver(session, to: id, origin: .joined, words: words, event: "关联 Claude 会话")
        }
    }

    /// Links the session, adds the documents it was pointed at, writes its brief and copies
    /// the line to paste into it.
    private func handOver(_ session: Session, to id: UUID, origin: IntakeBrief.Origin, words: String, event: String) {
        let requirements = store.requirements
        guard let code = requirements.requirement(id)?.code else { return }
        // Writing its plan is taking it on, as linking a task is.
        if requirements.requirement(id)?.status == .new { requirements.setStatus(.accepted, of: id) }
        requirements.recordSession(RequirementSession(id: session.id, directory: session.cwd, startedAt: session.startedAt),
                                   of: id, event: event)
        let documents = requirements.addDocuments(FeishuDocument.documentURLs(in: words), to: id)
        do {
            guard let written = try requirements.writeIntakeBrief(for: id, origin: origin, documents: documents) else {
                state.showFeedback("已关联 \(code)，但需求还没写进文件夹，没法写给会话的说明", for: session.id, failed: true)
                return
            }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(AnalysisBrief.prompt(briefPath: written.brief.path), forType: .string)
            let what = origin == .joined ? "已关联 \(code)" : "已建需求 \(code)"
            let back = session.isEnded ? "在终端恢复会话后粘贴发送" : "回到会话粘贴发送"
            state.showFeedback("\(what)。给会话的话已复制，\(back)，它会写好需求和方案", for: session.id)
        } catch {
            state.showFeedback("已关联 \(code)，但没能写出给会话的说明：\(error.localizedDescription)", for: session.id, failed: true)
        }
    }

    /// What the user said in the session, oldest first. Read off the main thread: a
    /// transcript can run to megabytes.
    private func userWords(of session: Session) async -> [String] {
        let (id, cwd) = (session.id, session.cwd)
        return await Task.detached {
            guard let url = Transcript.locate(sessionID: id, cwd: cwd) else { return [String]() }
            return Transcript.conversation(url).map { $0.prompt.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }.value
    }

    // MARK: - Sessions for issues

    /// A new session for these issues, handed a brief with the task and the issues.
    private func startIssues(_ id: UUID, numbers: [Int]) {
        guard !numbers.isEmpty else { return }
        let tasks = store.tasks
        // Issues all about one repository are handled there; any about the whole task
        // leave the workspace to be picked.
        let repositories = Set(tasks.task(id)?.issues.filter { numbers.contains($0.number) }.map(\.repository) ?? [])
        let repository = repositories.count == 1 ? repositories.first ?? nil : nil
        startSession(on: id, in: repository) { directory, branch in
            try tasks.writeBrief(for: id, issues: numbers, directory: directory, branch: branch)
        } record: { sessionID, directory in
            tasks.recordStart(of: sessionID, in: directory, for: numbers, of: id)
        }
    }

    /// A new session to work through a review report, handed the report, the commit it
    /// was written against, the summary and the earlier rounds.
    private func startReview(_ id: UUID, number: Int) {
        let tasks = store.tasks
        let repository = tasks.task(id).flatMap { task in
            task.reviews.first { $0.number == number }.flatMap(task.repository(of:))
        }
        let reviewed = tasks.task(id)?.reviews.first { $0.number == number }?.branch
        startSession(on: id, in: repository, branch: reviewed) { directory, branch in
            try tasks.writeReviewBrief(for: id, review: number, directory: directory, branch: branch)
        } record: { sessionID, directory in
            tasks.recordReviewStart(of: sessionID, in: directory, for: number, of: id)
        }
    }

    /// A new session in the task's workspace, in `repository`'s when given, handed a brief
    /// written into the task's folder. `branch`, when known, is the one the work is on, as
    /// a review report's header gives it. The session id is chosen here, so the task knows
    /// it at once.
    private func startSession(
        on id: UUID,
        in repository: String? = nil,
        branch: String? = nil,
        brief: @escaping (_ directory: String, _ branch: String?) throws -> (brief: URL, folder: URL)?,
        record: @escaping (_ sessionID: String, _ directory: String) -> Void
    ) {
        guard launchTask == nil, let task = store.tasks.task(id) else { return }
        // The alerts below hold the main actor, and with it the delayed save.
        store.tasks.saveNow()
        launchTask = Task {
            defer { launchTask = nil }
            guard case .ready(let executable) = store.claude,
                  FileManager.default.isExecutableFile(atPath: executable.path) else {
                launchAlert("请在 \(AppBrand.displayName) 设置中选择可用的 Claude Code 可执行文件。")
                return
            }
            guard let chosen = chooseWorkspace(of: task, in: repository),
                  let workspace = await sessionDirectory(for: chosen, branch: branch) else { return }
            let current = ProjectInfo.lookup(cwd: workspace.directory).branch
            let changes = await GitSnapshot.load(cwd: workspace.directory)?.changes.count ?? 0
            let warnings = StartCheck.warnings(expectedBranch: workspace.branch, currentBranch: current,
                                               changedFiles: changes)
            guard warnings.isEmpty || confirmStart(warnings) else { return }

            let written: (brief: URL, folder: URL)
            do {
                guard let result = try brief(workspace.directory, current) else { return }
                written = result
            } catch {
                launchAlert("没能写出处理说明：\(error.localizedDescription)")
                return
            }
            let sessionID = UUID().uuidString.lowercased()
            let arguments = IssueBrief.arguments(prompt: IssueBrief.prompt(briefPath: written.brief.path),
                                                 sessionID: sessionID, taskFolder: written.folder)
            guard await launchClaude(executable: executable, directory: workspace.directory,
                                     extraArguments: arguments) else { return }
            record(sessionID, workspace.directory)
        }
    }

    // MARK: - Workspace folders

    /// A window of the chosen terminal opened on the folder: what the work there needs
    /// beyond Claude, such as running the app or a test by hand.
    private func openTerminal(in directory: String) {
        let app = TerminalApp.current
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleID) else {
            launchAlert("没有找到\(app.inSentence)，请在 \(AppBrand.displayName) 设置中换一个终端。".trimmingCharacters(in: .whitespaces))
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        dismiss()
        NSWorkspace.shared.open([URL(fileURLWithPath: directory)], withApplicationAt: url,
                                configuration: configuration) { _, error in
            guard let error else { return }
            Task { @MainActor [weak self] in self?.launchAlert("没能在\(app.inSentence)打开这个目录：\(error.localizedDescription)".trimmingCharacters(in: .whitespaces)) }
        }
    }

    /// The session already working in the folder takes the clash: it knows the change.
    /// The request is copied for pasting, as nothing types into a running session. With
    /// none, a new session starts there with the request, linked to the task.
    private func resolveConflicts(of id: UUID?, in directory: String) {
        let prompt = WorkspaceGit.conflictPrompt(directory: directory)
        let here = Self.resolved(directory)
        let linked = id.flatMap { store.tasks.task($0) }?.workspaces
            .first { Self.resolved($0.workDirectory) == here }?.sessionID.flatMap { store.tracker.live[$0] }
        if let live = linked ?? store.tracker.live.values.first(where: { Self.resolved($0.workDirectory) == here }) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(prompt, forType: .string)
            state.showFeedback("解决冲突的说明已复制，粘贴给会话发送", for: live.id)
            activate(live)
            return
        }
        guard launchTask == nil else { return }
        launchTask = Task {
            defer { launchTask = nil }
            guard case .ready(let executable) = store.claude,
                  FileManager.default.isExecutableFile(atPath: executable.path) else {
                launchAlert("请在 \(AppBrand.displayName) 设置中选择可用的 Claude Code 可执行文件。")
                return
            }
            let sessionID = UUID().uuidString.lowercased()
            guard await launchClaude(executable: executable, directory: directory,
                                     extraArguments: [prompt, "--session-id", sessionID]) else { return }
            if let id { store.tasks.recordStart(of: sessionID, in: directory, for: [], of: id) }
        }
    }

    /// For a session whose move into a worktree was not followed: the folder its work is
    /// in, from the project's checkouts on a branch. Review checkouts are left out.
    private func pickCheckout(_ workspace: TaskWorkspace, of id: UUID) {
        guard launchTask == nil else { return }
        launchTask = Task {
            defer { launchTask = nil }
            // A checkout stopped in a rebase is detached too; review and report checkouts are not work.
            let checkouts = await ProjectCheckout.list(root: workspace.projectRoot)
                .filter { let info = ProjectInfo.lookup(cwd: $0.path); return info.review == nil && info.weekly == nil }
                .sorted { ($0.path == workspace.workDirectory ? 0 : 1) < ($1.path == workspace.workDirectory ? 0 : 1) }
            guard !checkouts.isEmpty, isShown else { return }
            guard case .checkout(let selected)? = chooseCheckout(
                checkouts, projectRoot: workspace.projectRoot, title: "指定工作目录",
                message: "会话的改动实际在哪个目录？提交、推送和 MR 都从这里走。", button: "设为工作目录"
            ) else { return }
            store.tasks.pin(selected, for: workspace, in: id)
            state.openTask(id)
        }
    }

    /// A first session for a task with no workspace yet, in a folder picked for it, linked
    /// to the task as it starts.
    private func startFirstSession(_ id: UUID, project: String?) {
        guard launchTask == nil, let task = store.tasks.task(id) else { return }
        launchTask = Task {
            defer { launchTask = nil }
            guard case .ready(let executable) = store.claude,
                  FileManager.default.isExecutableFile(atPath: executable.path) else {
                launchAlert("请在 \(AppBrand.displayName) 设置中选择可用的 Claude Code 可执行文件。")
                return
            }
            let workspace: (directory: String, branch: String?)
            if let project {
                guard let picked = await chooseNewSessionFolder(project: project, forDevelopment: true) else { return }
                workspace = (picked, nil)
            } else {
                guard let chosen = chooseWorkspace(of: task, in: nil),
                      let placed = await sessionDirectory(for: chosen) else { return }
                workspace = placed
            }
            let sessionID = UUID().uuidString.lowercased()
            guard await launchClaude(executable: executable, directory: workspace.directory,
                                     extraArguments: ["--session-id", sessionID]) else { return }
            store.tasks.recordStart(of: sessionID, in: workspace.directory, for: [], of: id)
        }
    }

    /// Asked first, in the words the task's 会话 tab uses: the task's issues and reviews
    /// forget the session too, which joining the task again does not bring back.
    private func confirmUnlink(_ session: Session, from id: UUID) {
        guard panel.attachedSheet == nil else { return }
        let title = store.tasks.task(id).map { $0.title.isEmpty ? "未命名任务" : $0.title } ?? ""
        let alert = NSAlert()
        alert.messageText = "从「\(title)」中移除这个会话？"
        alert.informativeText = "这个会话不再挂在任务下，问题和审查里也不再记它。同一目录的其他会话留着；终端里的会话不受影响。"
        alert.addButton(withTitle: "移除会话")
        alert.addButton(withTitle: "取消")
        alert.buttons.first?.hasDestructiveAction = true
        // A sheet on the panel, so the popover stays open behind it.
        alert.beginSheetModal(for: panel) { [weak self] response in
            MainActor.assumeIsolated {
                guard response == .alertFirstButtonReturn, let self else { return }
                self.store.tasks.unlink(session: session.id, from: id)
                self.state.showFeedback("已移出任务「\(title)」", for: session.id)
            }
        }
    }

    /// The task's only workspace, one picked from several, or a folder picked when it has
    /// none. With a repository, only its workspaces count. Workspaces on one branch lead to
    /// the same place (`sessionDirectory`), so only the latest of them is listed.
    private func chooseWorkspace(of task: DevTask, in repository: String?) -> ChosenWorkspace? {
        let inRepository = repository.map(task.workspaces(in:)) ?? []
        let all = inRepository.isEmpty ? task.workspaces : inRepository
        let workspaces = all.enumerated().filter { index, workspace in
            guard let branch = workspace.branch else { return true }
            return !all[(index + 1)...].contains { $0.projectRoot == workspace.projectRoot && $0.branch == branch }
        }.map(\.element)
        if workspaces.count == 1 { return .workspace(workspaces[0]) }
        if workspaces.isEmpty {
            return chooseLaunchFolder(prompt: "开始处理").map(ChosenWorkspace.folder)
        }
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 400, height: 28))
        for workspace in workspaces {
            let path = (Self.workFolder(workspace) as NSString).abbreviatingWithTildeInPath
            picker.addItem(withTitle: workspace.branch.map { "\($0)  ·  \(path)" } ?? path)
            picker.lastItem?.toolTip = Self.workFolder(workspace)
        }
        let alert = NSAlert()
        alert.messageText = "在哪个工作区处理？"
        alert.informativeText = "新会话会在选定的目录里开始。"
        alert.accessoryView = picker
        alert.addButton(withTitle: "开始处理")
        alert.addButton(withTitle: "取消")
        dismiss()
        NSApp.activate()
        Self.showOnCurrentSpace(alert)
        guard alert.runModal() == .alertFirstButtonReturn,
              workspaces.indices.contains(picker.indexOfSelectedItem) else { return nil }
        return .workspace(workspaces[picker.indexOfSelectedItem])
    }

    private enum ChosenWorkspace {
        case workspace(TaskWorkspace)
        case folder(String)
    }

    /// Where the workspace's work is, or where it was launched once that worktree is gone,
    /// as after merging.
    private static func workFolder(_ workspace: TaskWorkspace) -> String {
        isDirectory(workspace.workDirectory) ? workspace.workDirectory : workspace.cwd
    }

    /// The branch the workspace's work is on now: a moved-to or pinned folder's own, else
    /// the one its session last worked on (it may have switched in place), else the one
    /// recorded when it was linked.
    private func workBranch(of workspace: TaskWorkspace) async -> String? {
        let folder = Self.workFolder(workspace)
        if folder != workspace.cwd { return ProjectInfo.lookup(cwd: folder).branch }
        if let id = workspace.sessionID, let branch = await store.readWorkBranch(of: id, cwd: workspace.cwd) {
            return branch
        }
        return workspace.branch
    }

    /// Where a new session for a task works, never by switching a checkout: the checkout
    /// already on the work's branch, else a worktree made for it, else, with no branch of
    /// its own (none, main, or merged since), a worktree for new work. A detached HEAD, as
    /// mid-rebase, and a folder outside git stay as they are. `branch` overrides the
    /// workspace's. The branch returned is the one the folder should be on, checked before
    /// the session starts.
    private func sessionDirectory(for chosen: ChosenWorkspace,
                                  branch known: String? = nil) async -> (directory: String, branch: String?)? {
        let root: String, folder: String, branch: String?
        switch chosen {
        case .workspace(let workspace):
            (root, folder) = (workspace.projectRoot, Self.workFolder(workspace))
            branch = if let known { known } else { await workBranch(of: workspace) }
        case .folder(let picked):
            let project = ProjectInfo.lookup(cwd: picked)
            (root, folder, branch) = (project.root, picked, known ?? project.branch)
        }
        // A worktree removed since leaves only the project to go by.
        let near = Self.isDirectory(folder) ? folder : root
        switch await BranchCheckout.place(branch: branch, projectRoot: root) {
        case .existing(let path): return (Self.sameSubfolder(of: near, in: path), branch)
        case .newWorktree(let branch):
            guard case .made(let path)? = await branchWorktree(branch, projectRoot: root, purpose: "开始处理") else {
                return nil
            }
            return (Self.sameSubfolder(of: near, in: path), branch)
        case .stay: return (near, nil)
        case .newBranch:
            guard let start = await NewWorktree.startPoint(projectRoot: root) else { return (near, nil) }
            return await createWorktree(project: root, from: start).map { ($0, nil) }
        }
    }

    /// `folder` carried over to `checkout`: a session launched in a subfolder of its
    /// checkout, as in a monorepo, starts in the same subfolder there when it exists.
    private static func sameSubfolder(of folder: String, in checkout: String) -> String {
        let project = ProjectInfo.lookup(cwd: folder)
        let top = resolved(project.worktree ?? project.root), here = resolved(folder)
        guard here.hasPrefix(top + "/") else { return checkout }
        let carried = (checkout as NSString).appendingPathComponent(String(here.dropFirst(top.count + 1)))
        return isDirectory(carried) ? carried : checkout
    }

    private func confirmStart(_ warnings: [String]) -> Bool {
        let alert = NSAlert()
        alert.messageText = "确认在这里开始处理？"
        alert.informativeText = warnings.joined(separator: "\n") + "\n\n\(AppBrand.displayName) 不会切换分支，也不会动这些改动。"
        alert.addButton(withTitle: "仍然开始")
        alert.addButton(withTitle: "取消")
        dismiss()
        NSApp.activate()
        Self.showOnCurrentSpace(alert)
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Over a full-screen terminal too, where the panel was: an accessory app's alert
    /// otherwise opens on another Space, out of sight.
    private static func showOnCurrentSpace(_ alert: NSAlert) {
        alert.window.collectionBehavior.insert([.canJoinAllSpaces, .fullScreenAuxiliary])
    }

    /// Where a new session starts in `project`: one of its checkouts, or a worktree made
    /// for new work. Checkouts on no branch, such as reviews', are left out. Development
    /// offers the new worktree first, so the main checkout is not worked in by default;
    /// sessions that only read and write up, such as a requirement's, offer checkouts first.
    private func chooseNewSessionFolder(project: String, forDevelopment: Bool = false) async -> String? {
        let checkouts = await ProjectCheckout.list(root: project)
        guard isShown else { return nil }
        guard !checkouts.isEmpty else {
            launchAlert("找不到项目目录。可以从「新建会话」菜单重新选择文件夹。")
            return nil
        }
        let root = Self.resolved(project)
        let onBranch = checkouts.filter { !$0.isDetached || Self.resolved($0.path) == root }
        let listed = onBranch.isEmpty ? checkouts : onBranch
        guard let start = await NewWorktree.startPoint(projectRoot: project) else {
            guard listed.count > 1 else { return listed.first?.path }
            guard case .checkout(let path)? = chooseCheckout(listed, projectRoot: project) else { return nil }
            return path
        }
        let message = forDevelopment ? "新功能放在新的 worktree 里，主检出保持不动。也可以选已有的工作目录。"
            : "选择已有的工作目录，或为新功能新建一个 worktree。"
        switch chooseCheckout(listed, projectRoot: project, message: message,
                              offersNewWorktree: true, newWorktreeFirst: forDevelopment) {
        case .checkout(let path)?: return path
        case .newWorktree?: return await createWorktree(project: project, from: start)
        case nil: return nil
        }
    }

    /// Asks for the new branch's name until the worktree is made or the user cancels.
    private func createWorktree(project: String, from start: String) async -> String? {
        let repository = URL(fileURLWithPath: project).lastPathComponent
        var name = ""
        var problem: String?
        while true {
            let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 400, height: 24))
            field.stringValue = name
            field.placeholderString = "例如 feat/voice-cut"
            let alert = NSAlert()
            alert.messageText = "新建 Worktree"
            alert.informativeText = [
                problem,
                "从 \(start) 新建分支。worktree 放在主检出旁边，目录名是「\(repository)-分支名最后一段」。"
            ].compactMap { $0 }.joined(separator: "\n\n")
            alert.accessoryView = field
            alert.addButton(withTitle: "新建并打开 Claude")
            alert.addButton(withTitle: "取消")
            alert.window.initialFirstResponder = field
            dismiss()
            NSApp.activate()
            Self.showOnCurrentSpace(alert)
            guard alert.runModal() == .alertFirstButtonReturn else { return nil }
            name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else {
                problem = "请填写分支名。"
                continue
            }
            do {
                return try await NewWorktree.create(branch: name, from: start, projectRoot: project)
            } catch {
                AppLog("launch").error("new worktree failed: \(error.localizedDescription)")
                problem = error.localizedDescription
            }
        }
    }

    private enum CheckoutChoice {
        case checkout(String)
        case newWorktree
    }

    private func chooseCheckout(
        _ checkouts: [ProjectCheckout],
        projectRoot: String,
        title: String = "新建会话",
        message: String = "选择已有的工作目录。会话将在该目录中的分支上启动。",
        button: String = "打开 Claude",
        offersNewWorktree: Bool = false,
        newWorktreeFirst: Bool = false
    ) -> CheckoutChoice? {
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 400, height: 28))
        let root = URL(fileURLWithPath: projectRoot).resolvingSymlinksInPath()
        for checkout in checkouts {
            let url = URL(fileURLWithPath: checkout.path)
            let kind = url.resolvingSymlinksInPath() == root ? "主检出" : "Worktree"
            let label = "\(kind) · \(url.lastPathComponent)"
            picker.addItem(withTitle: checkout.branch.map { "\(label) · \($0)" } ?? label)
            picker.lastItem?.toolTip = checkout.path
            picker.lastItem?.representedObject = checkout.path
        }
        let newWorktreeItem = NSMenuItem(title: "新建 Worktree…", action: nil, keyEquivalent: "")
        if offersNewWorktree {
            // Added by hand, with no action: kept enabled like the checkouts above.
            picker.autoenablesItems = false
            if newWorktreeFirst {
                picker.menu?.insertItem(.separator(), at: 0)
                picker.menu?.insertItem(newWorktreeItem, at: 0)
            } else {
                picker.menu?.addItem(.separator())
                picker.menu?.addItem(newWorktreeItem)
            }
        }
        picker.selectItem(at: 0)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.accessoryView = picker
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "取消")
        dismiss()
        NSApp.activate()
        Self.showOnCurrentSpace(alert)
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        if picker.selectedItem === newWorktreeItem { return .newWorktree }
        guard let path = picker.selectedItem?.representedObject as? String else { return nil }
        return .checkout(path)
    }

    private func chooseLaunchFolder(prompt: String = "打开 Claude") -> String? {
        dismiss()
        let picker = NSOpenPanel()
        picker.title = "选择 Claude 会话的工作目录"
        picker.prompt = prompt
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        picker.allowsMultipleSelection = false
        picker.collectionBehavior.insert([.canJoinAllSpaces, .fullScreenAuxiliary])
        NSApp.activate()
        return picker.runModal() == .OK ? picker.url?.path : nil
    }

    private func launchAlert(_ message: String) {
        AppLog("launch").error("launch failed: \(message)")
        dismiss()
        let alert = NSAlert()
        alert.messageText = "无法启动 Claude Code"
        alert.informativeText = message
        alert.addButton(withTitle: "好")
        NSApp.activate()
        Self.showOnCurrentSpace(alert)
        alert.runModal()
    }

    /// Back to the session's terminal. An ended session has none, so it opens again in a
    /// new one with `claude --resume <id>`, in the folder it ran in.
    private func activate(_ session: Session) {
        guard !session.isEnded else {
            resumeEnded(session)
            return
        }
        guard jumpTask == nil else { return }
        state.terminalFallback = nil
        jumpTask = Task { [weak self] in
            guard let self else { return }
            let outcome = await TerminalJumper.jump(to: session) { [weak self] in self?.dismiss() }
            self.jumpTask = nil
            switch outcome {
            case .focusedTerminal:
                self.store.markSeen(session.id)
                self.dismiss()
            case .appOnly(let pid):
                self.showTerminalFallback(for: session, pid: pid)
            case .notFound:
                self.showTerminalFallback(for: session, pid: nil)
            }
        }
    }

    private func resumeEnded(_ session: Session) {
        guard launchTask == nil else { return }
        launchTask = Task {
            defer { launchTask = nil }
            guard case .ready(let executable) = store.claude,
                  FileManager.default.isExecutableFile(atPath: executable.path) else {
                launchAlert("请在 \(AppBrand.displayName) 设置中选择可用的 Claude Code 可执行文件。")
                return
            }
            // A session whose worktree was removed since, as after merging, has no branch
            // to go back to.
            var directory = session.cwd
            if session.checkout == nil || Self.isDirectory(session.workDirectory) {
                let branch = await store.readWorkBranch(of: session.id, cwd: session.cwd)
                guard let target = await continueDirectory(on: branch, checkedIn: session.workDirectory,
                                                           projectRoot: session.project.root,
                                                           launchFolder: session.cwd) else { return }
                directory = target
            }
            await launchClaude(executable: executable, directory: directory, resumeSessionID: session.id)
        }
    }

    /// Where a session on `branch` goes on, its work last in `folder` of `projectRoot`: the
    /// launch folder while that is still on the branch, else the checkout on it, else a new
    /// worktree made for it, or the launch folder as the user chooses. No checkout is
    /// switched; nil when the user cancels. `claude --resume` finds the session from any
    /// folder of the repository.
    private func continueDirectory(on branch: String?, checkedIn folder: String, projectRoot: String,
                                   launchFolder: String) async -> String? {
        guard let branch, Self.isDirectory(folder), ProjectInfo.lookup(cwd: folder).branch != branch else {
            return launchFolder
        }
        switch await BranchCheckout.place(branch: branch, projectRoot: projectRoot) {
        case .existing(let path): return Self.sameSubfolder(of: launchFolder, in: path)
        case .newWorktree(let branch):
            switch await branchWorktree(branch, projectRoot: projectRoot, purpose: "继续会话", offersLaunchFolder: true) {
            case .made(let path)?: return Self.sameSubfolder(of: launchFolder, in: path)
            case .launchFolder?: return launchFolder
            case nil: return nil
            }
        case .newBranch, .stay: return launchFolder
        }
    }

    private enum BranchWorktreeChoice {
        case made(String)
        case launchFolder
    }

    /// A worktree for `branch`, which no folder has checked out, once the user agrees.
    /// Going back to a session may stay in its launch folder instead, on whatever branch
    /// that has now, as to read the conversation. Nil on cancel or failure.
    private func branchWorktree(_ branch: String, projectRoot: String, purpose: String,
                                offersLaunchFolder: Bool = false) async -> BranchWorktreeChoice? {
        let state = await BranchCheckout.state(of: branch, projectRoot: projectRoot) ?? BranchCheckout.State()
        guard let free = NewWorktree.freeFolder(for: branch, projectRoot: projectRoot) else {
            launchAlert("\(NewWorktree.folder(for: branch, projectRoot: projectRoot)) 和带编号的同名目录都已经存在。先清理这些目录，再回来继续。")
            return nil
        }
        let folder = (free as NSString).abbreviatingWithTildeInPath
        let root = (projectRoot as NSString).abbreviatingWithTildeInPath
        let message = (["\(branch) 现在没有检出在任何目录。\(AppBrand.displayName) 会在 \(folder) 为它新建 worktree，在那里\(purpose)。\(root) 保持不动。"]
            + BranchCheckout.notes(branch, state)).joined(separator: "\n\n")
        let buttons = ["新建 worktree 并\(purpose)"] + (offersLaunchFolder ? ["不新建，在原目录恢复"] : []) + ["取消"]
        switch branchAlert("在 worktree 里\(purpose)？", message, buttons: buttons) {
        case .alertFirstButtonReturn: break
        case .alertSecondButtonReturn where offersLaunchFolder: return .launchFolder
        default: return nil
        }
        do {
            let made = try await NewWorktree.add(existing: branch, projectRoot: projectRoot)
            store.pollNow()
            return .made(made)
        } catch {
            AppLog("launch").error("branch worktree failed: \(error.localizedDescription)")
            launchAlert(error.localizedDescription)
            return nil
        }
    }

    private func branchAlert(_ title: String, _ message: String, buttons: [String]) -> NSApplication.ModalResponse {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        buttons.forEach { alert.addButton(withTitle: $0) }
        dismiss()
        NSApp.activate()
        Self.showOnCurrentSpace(alert)
        return alert.runModal()
    }

    /// A new session with this one's conversation up to the end of `turn`, opened in a
    /// terminal in the folder the session ran in. This session is only read.
    private func branchSession(_ session: Session, after turn: ConversationTurn) async {
        guard launchTask == nil, let replyUUID = turn.replyUUID else { return }
        let task = Task {
            defer { launchTask = nil }
            guard case .ready(let executable) = store.claude,
                  FileManager.default.isExecutableFile(atPath: executable.path) else {
                launchAlert("请在 \(AppBrand.displayName) 设置中选择可用的 Claude Code 可执行文件。")
                return
            }
            guard Self.isDirectory(session.cwd) else {
                launchAlert("会话的工作目录已移除，无法从这一轮开分支。")
                return
            }
            do {
                let branch = try await SessionBranch.create(
                    claude: executable, sessionID: session.id, replyUUID: replyUUID,
                    name: SessionBranch.name(for: session.title), in: session.cwd
                )
                await launchClaude(executable: executable, directory: session.cwd, resumeSessionID: branch)
            } catch {
                AppLog("launch").error("branch failed: \(error.localizedDescription)")
                guard confirmWholeCopy(because: error.localizedDescription) else { return }
                await launchClaude(executable: executable, directory: session.cwd, resumeSessionID: session.id,
                                   extraArguments: ["--fork-session"])
            }
        }
        launchTask = task
        await task.value
    }

    /// The way left when the cut fails: the whole conversation in a new session, wound
    /// back to the round by hand.
    private func confirmWholeCopy(because reason: String) -> Bool {
        dismiss()
        let alert = NSAlert()
        alert.messageText = "没能从这一轮开分支"
        alert.informativeText = reason + "\n\n可以复制整段对话开一个新会话，进去后按两次 Esc 回到这一轮。原会话不受影响。"
        alert.addButton(withTitle: "复制整段对话")
        alert.addButton(withTitle: "取消")
        NSApp.activate()
        Self.showOnCurrentSpace(alert)
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func showTerminalFallback(for session: Session, pid: pid_t?) {
        if !isShown { showUnprompted() }
        state.selectedID = session.id
        state.detailID = session.id
        state.terminalFallback = (session.id, pid)
    }

    private func openTerminalApp(for session: Session) {
        guard let fallback = state.terminalFallback, fallback.sessionID == session.id, let pid = fallback.pid else { return }
        if TerminalJumper.openTerminalApp(pid: pid) {
            dismiss()
        } else {
            showTerminalFallback(for: session, pid: nil)
        }
    }

    /// The row moves to 已关闭 on the next poll, which this asks for at once.
    private func closeSession(_ session: Session) {
        if SessionStopper.stop(session) {
            state.showFeedback("正在关闭…", for: session.id)
            store.pollNow()
        } else {
            state.showFeedback("没能关闭：找不到这个会话的 Claude 进程", for: session.id, failed: true)
        }
    }

    private func copyResume(_ session: Session, message: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(session.resumeCommand, forType: .string)
        state.showFeedback(message, for: session.id)
    }

    private func explainHooks() {
        dismiss()
        let alert = NSAlert()
        alert.messageText = "连接 Claude Code 会改动什么"
        alert.informativeText = HookController.changesExplained
        alert.addButton(withTitle: "好")
        NSApp.activate()
        Self.showOnCurrentSpace(alert)
        alert.runModal()
    }

    private func revealDirectory(_ path: String) {
        dismiss()
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    // MARK: - Event monitors

    private func installMonitors() {
        removeMonitors()
        // Clicks in other apps close the popover. Clicks on our own status item are
        // handled by its toggle.
        if presentation == .popover {
            outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown]
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.hidePopoverUnlessPresentingSheet()
                }
            }
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // NSEvent is not Sendable; hand only plain values to the main actor.
            let key = KeyPress(
                windowNumber: event.windowNumber,
                keyCode: event.keyCode,
                modifiers: event.modifierFlags.intersection([.command, .shift, .option, .control]),
                characters: event.charactersIgnoringModifiers
            )
            let handled = MainActor.assumeIsolated {
                guard let self, key.windowNumber == self.panel.windowNumber else { return false }
                return self.handleKey(key)
            }
            return handled ? nil : event
        }
    }

    private func removeMonitors() {
        if let outsideClickMonitor { NSEvent.removeMonitor(outsideClickMonitor) }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        outsideClickMonitor = nil
        keyMonitor = nil
    }

    /// UI_DESIGN.md §4.7.
    private func handleKey(_ key: KeyPress) -> Bool {
        let inDetail = state.detailSession(store) != nil
        let editor = panel.firstResponder as? NSTextView
        // A one-line field, or a multi-line box such as the one for a new issue.
        let editingText = editor?.isFieldEditor == true || editor?.isEditable == true
        if key.keyCode == 53 && (!key.modifiers.isEmpty || editor?.hasMarkedText() == true) { return false }
        // A task's next step being edited: ⌘↩ confirms, ↩ starts a line, Esc leaves
        // the field with the edit still waiting, as the page's other fields keep theirs;
        // only ✗ drops it. Not while the input method is composing: ↩ then picks the candidate.
        if let draft = state.focusedDraft, editingText, editor?.hasMarkedText() != true {
            let returnKey = key.keyCode == 36 || key.keyCode == 76
            if key.keyCode == 53 && key.modifiers.isEmpty {
                panel.makeFirstResponder(nil)
                return true
            }
            if returnKey && key.modifiers == .command {
                state.commitDraft(draft, to: store.tasks)
                panel.makeFirstResponder(nil)
                return true
            }
            if returnKey && key.modifiers.isEmpty {
                editor?.insertNewlineIgnoringFieldEditor(nil)
                return true
            }
        }
        let sessionPage = !state.tasksVisible && state.reportPage == nil && state.toolPage == nil
        // Arrows and Return belong to the SwiftUI view that currently has keyboard
        // focus, not the window monitor. Native buttons and editors get those keys.
        switch (key.keyCode, key.command, key.characters) {
        // Esc leaves the detail first, then puts the popover away. A window stays: it
        // closes as windows do, with ⌘W.
        case (53, _, _) where state.renamingID != nil: state.renamingID = nil
        case (53, _, _) where state.renamingTask != nil: state.renamingTask = nil
        case (53, _, _) where state.detailID != nil: state.detailID = nil
        case (53, _, _) where state.addingTask: state.closeTaskCreator()
        case (53, _, _) where state.issueCapture != nil: state.closeIssueCapture()
        case (53, _, _) where state.tasksVisible && state.visibleTaskID.flatMap(store.tasks.task).map(state.cancelTaskForm) == true:
            break
        // In a field on the tasks page, such as a task's title or next step, Esc ends the
        // editing; what was typed is already kept. A second Esc then leaves as before.
        case (53, _, _) where state.tasksVisible && editingText: panel.makeFirstResponder(nil)
        case (53, _, _) where state.tasksVisible && state.dismissTaskTransients(): break
        case (53, _, _) where state.tasksVisible && state.tasksNarrow && state.visibleTaskID != nil: state.showsNarrowTaskDetail = false
        case (53, _, _) where state.tasksVisible: state.showTasks(false)
        case (53, _, _) where state.reportPage != nil && editingText: panel.makeFirstResponder(nil)
        case (53, _, _) where state.showsReportDetail: state.closeReportDetail()
        case (53, _, _) where state.reportPage != nil: state.showReportPage(nil)
        // In a field, Esc first ends the typing, so it never closes the conversation under it.
        case (53, _, _) where state.toolPage != nil && editingText: panel.makeFirstResponder(nil)
        // From a conversation, Esc goes back to the colleagues; what was typed waits there.
        case (53, _, _) where state.toolPage == .messages && state.conversationID != nil: state.conversationID = nil
        // From a requirement, Esc goes back to the list; beside the list it leaves the page.
        case (53, _, _) where state.toolPage == .requirements && state.requirementsNarrow && state.requirementID != nil:
            state.requirementID = nil
        case (53, _, _) where state.toolPage != nil: state.showToolPage(nil, store)
        case (53, _, _) where state.searchVisible: state.closeSearch(restorePage: true)
        case (53, _, _) where state.needsAttentionOnly: state.showAttention(false, store)
        case (53, _, _) where presentation == .popover: hide()
        case (_, true, _) where key.keyCode == 3 && key.modifiers == [.command, .shift]:
            return searchGlobally()
        case (_, true, _) where key.keyCode == 3 && key.modifiers == .command:
            return searchCurrentPage()
        case (_, true, _) where key.keyCode == 37 && key.modifiers == [.command, .control]:
            return focusSessionList()
        // ⌃Tab and ⌃⇧Tab: the detail's tabs, round the end. Caught here as well as in the
        // 显示 menu, because a focused text view would take ⌃Tab before the menu sees it.
        case (48, _, _) where canCycleDetailTab
            && (key.modifiers == .control || key.modifiers == [.control, .shift]):
            cycleDetailTab(by: key.modifiers.contains(.shift) ? -1 : 1)
        case (_, true, _) where key.keyCode == 45 && key.modifiers == [.command, .shift] && canCaptureIssue:
            captureIssue()
        // With text focused (the search field, or selected words of the conversation),
        // ⌘C copies that text, not the resume command. In the detail, any responder other
        // than the content itself may hold selected text, so the key is left to it.
        // The row they act on lights up, so a key never acts on a row nobody can see.
        case (_, true, "c") where sessionPage && editor == nil && key.modifiers == .command
            && (!inDetail || panel.firstResponder === panel || panel.firstResponder === hostingView):
            if state.detailSession(store) == nil, selectedSession() != nil { state.showSelection() }
            (state.detailSession(store) ?? selectedSession()).map {
                copyResume($0, message: "已复制恢复命令")
            }
        case (_, true, "i") where sessionPage && !inDetail && !editingText && key.modifiers == .command:
            return showSelectedDetail()
        case (_, true, "n") where key.modifiers == .command:
            return newOnCurrentPage()
        case (_, true, ","):
            openSettings?()
            dismiss()
        // A picture on the pasteboard goes to the open conversation's tray; words go to the field.
        case (_, true, "v") where key.modifiers == .command && state.toolPage == .messages
            && state.conversationID != nil && ChatPaste.hasImage(.general):
            state.chatPasteRequest &+= 1
        case (_, true, "q"): NSApp.terminate(nil)
        default: return false
        }
        return true
    }

    private func selectedSession() -> Session? {
        state.selectableSessions(store).first { $0.id == state.selectedID }
    }
}

/// The popover body: rounded rect plus an arrow pointing at the status item, filled
/// with the system sidebar material and a faint wash of the content background. The
/// sidebar shows the material through; the content pane lays its own lighter fill on top.
private final class PanelShapeView: NSView {
    static let arrowHeight: CGFloat = 8
    private static let arrowWidth: CGFloat = 18
    private static let radius: CGFloat = 17

    /// Arrow tip, in this view's coordinates.
    var arrowX: CGFloat = BellLayout.width(for: .list) / 2 {
        didSet { needsLayout = true }
    }

    /// Without the arrow, the view fills a regular window, which rounds its own corners.
    private let arrow: Bool
    private let material = NSVisualEffectView()
    private let wash = WashView()
    private let mask = CAShapeLayer()
    private var hosting: NSView?

    init(arrow: Bool) {
        self.arrow = arrow
        super.init(frame: .zero)
        wantsLayer = true
        if arrow { layer?.mask = mask }
        material.material = .sidebar
        // A popover is always in front. A window keeps the inactive look, a steady grey;
        // its sidebar and content pane lay opaque fills over it anyway.
        material.state = arrow ? .active : .inactive
        material.blendingMode = .behindWindow
        addSubview(material)
        // Only the popover's sidebar shows the material, so only it takes the wash.
        if arrow { addSubview(wash) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func install(_ content: NSView) {
        // Glass switched off and on again installs a new content view.
        hosting?.removeFromSuperview()
        hosting = content
        addSubview(content)
    }

    override func layout() {
        super.layout()
        material.frame = bounds
        wash.frame = bounds
        hosting?.frame = NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height - (arrow ? Self.arrowHeight : 0))
        guard arrow else { return }
        mask.frame = bounds
        mask.path = path(in: bounds)
    }

    private func path(in rect: NSRect) -> CGPath {
        let body = NSRect(x: 0, y: 0, width: rect.width, height: rect.height - Self.arrowHeight)
        let path = CGMutablePath()
        path.addRoundedRect(in: body, cornerWidth: Self.radius, cornerHeight: Self.radius)
        let half = Self.arrowWidth / 2
        let tip = min(max(arrowX, Self.radius + half), rect.width - Self.radius - half)
        let base = body.maxY
        path.move(to: CGPoint(x: tip - half, y: base))
        path.addCurve(
            to: CGPoint(x: tip, y: rect.maxY),
            control1: CGPoint(x: tip - half / 2, y: base),
            control2: CGPoint(x: tip - 2, y: rect.maxY)
        )
        path.addCurve(
            to: CGPoint(x: tip + half, y: base),
            control1: CGPoint(x: tip + 2, y: rect.maxY),
            control2: CGPoint(x: tip + half / 2, y: base)
        )
        path.closeSubpath()
        return path
    }
}

/// Re-resolves its color whenever the appearance changes (light, dark, high contrast).
private final class WashView: NSView {
    override var wantsUpdateLayer: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func updateLayer() {
        var color = NSColor.clear
        effectiveAppearance.performAsCurrentDrawingAppearance {
            color = NSColor.controlBackgroundColor.withAlphaComponent(0.25)
        }
        layer?.backgroundColor = color.cgColor
    }
}

/// A click on the panel acts at once, even when the panel is not key yet: it is a
/// menu-like surface, not a document window that a first click should only bring forward.
final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
