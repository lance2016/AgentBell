import BellCore
import BellUI
import QuickLinksFeature
import SwiftUI

struct PanelActions {
    let activate: (Session) -> Void
    let copyResume: (Session) -> Void
    /// Ends the session's `claude` process; asked for only after it was confirmed.
    let closeSession: (Session) -> Void
    let reveal: (Session) -> Void
    /// A new session with the conversation up to the end of this round, in a terminal;
    /// returns once it opened or failed.
    let branch: (Session, ConversationTurn) async -> Void
    let revealProject: (String) -> Void
    let launchInProject: (String) -> Void
    let launchInFolder: () -> Void
    /// Opens a review in the review window.
    let openReview: (String) -> Void
    /// The form for a new review, in the given repository or matching one.
    let newReview: (String?) -> Void
    /// Opens a weekly report in the weekly window.
    let openWeekly: (String) -> Void
    /// The form for a new weekly report.
    let newWeekly: () -> Void
    let openWorkflowSettings: (WorkflowSettingsDestination) -> Void
    let chooseClaude: () -> Void
    let refreshSessions: () -> Void
    let openTerminalApp: (Session) -> Void
    let connectHooks: () -> Void
    let explainHooks: () -> Void
    let openSettings: () -> Void
    /// Settings › 导入与导出: where tool settings come in from and go out to files.
    let openTransferSettings: () -> Void
    /// Starts installing the newer release, in Settings › 关于.
    let installUpdate: () -> Void
    /// A Claude session in the records folder, asked this question about past work.
    let askRecords: (String) -> Void
    /// 问 <项目>: Claude reads the project's code on this Mac and answers below the list;
    /// false when nothing was asked.
    let askProject: (_ question: String, _ project: String) -> Bool
    /// A new session in the project, starting from the question and answer.
    let continueAsk: (ProjectAsks.Ask) -> Void
    /// The question and answer, handed to Claude to write up as a requirement.
    let askToRequirement: (ProjectAsks.Ask) -> Void
    let tasks: TaskActions
    let requirements: RequirementActions
}

struct PanelView: View {
    let store: SessionStore
    let reviews: ReviewStore
    let weekly: WeeklyStore
    let state: PanelState
    let actions: PanelActions
    /// The standalone window and the menu-bar panel use different header heights.
    let inWindow: Bool
    /// In the glass window each column of the system split view is its own `PanelView`.
    var part: PanelPart = .whole
    /// The split view's word on the sidebar's width, for both of its columns.
    var split: SplitSidebarState?
    /// Told by the content column whether the layout has a sidebar, so the split view
    /// shows or hides its column.
    var sidebarShown: ((Bool) -> Void)?

    @AppStorage(PanelStyle.key) private var style = PanelStyle.defaultStyle
    /// The sidebar folded to its icons, kept across launches; ⌃⌘S in the menu flips it too.
    static let sidebarCollapsedKey = "sidebarCollapsed"
    @AppStorage(PanelView.sidebarCollapsedKey) var sidebarCollapsed = false
    /// The sidebar's 工具 and 项目 groups folded under their headings, kept across launches.
    @AppStorage("sidebar.toolsFolded") var toolsFolded = false
    @AppStorage("sidebar.projectsFolded") var projectsFolded = false
    @AppStorage(ReviewBadge.key) private var showsReviewBadge = true
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @FocusState private var searchFocused: Bool
    enum ListFocus: Hashable { case sessionList, sidebar }
    @FocusState var listFocus: ListFocus?
    /// The session list's own width, which decides how much a row says.
    @State private var listWidth: CGFloat = 0
    /// The one-column panel's width, so its header can line up with the page's column.
    @State private var paneWidth: CGFloat = 0

    /// As in System Settings: the sidebar stays put while the content pane moves between
    /// a project's sessions, search results and a session's detail.
    private var showsSidebar: Bool { style == .sidebar && state.canBrowse(store) }

    /// Glass header over the list: only in the split view's content column, beside the
    /// sidebar. One column keeps the flat header.
    private var glass: Bool { part == .content && showsSidebar }

    var body: some View {
        if part == .sidebar {
            // The split view draws the floating glass behind it, and the safe area keeps
            // the first rows below the traffic lights.
            sidebar(compact: split?.compact ?? false, canToggle: split?.canToggle ?? true)
        } else {
            panel
                // A tool page turned off in Settings while open goes back to the sessions.
                .onChange(of: ToolVisibility.shared.hiddenPages) {
                    if let page = state.toolPage, !ToolVisibility.shared.isShown(page) { state.showToolPage(nil, store) }
                }
        }
    }

    private var panel: some View {
        let detailSession = state.detailSession(store)
        return Group {
            if showsSidebar && part == .content {
                // The split view holds the sidebar; the header sits at the window's top
                // edge beside it, below the traffic lights when it is folded under them.
                GeometryReader { geometry in
                    contentColumn(detail: detailSession, width: geometry.size.width,
                                  atTopEdge: !(split?.compact ?? false))
                }
                .background(BellLayout.contentFill)
            } else if showsSidebar {
                // The sidebar runs the full height on the material; the content pane,
                // its header included, is a solid layer beside it.
                GeometryReader { geometry in
                    // The popover keeps its fixed width and its open sidebar.
                    let sidebarForcedCompact = inWindow && geometry.size.width < BellLayout.expandedSidebarMinWindowWidth
                    let compact = sidebarCollapsed || sidebarForcedCompact
                    let sidebarWidth = compact ? BellLayout.collapsedSidebarWidth : BellLayout.sidebarWidth(for: geometry.size.width)
                    // Folded, the sidebar is narrower than the window's buttons: its fill
                    // starts under the title bar, so the edge between the two fills does not
                    // run through them.
                    let foldedInWindow = inWindow && compact
                    HStack(spacing: 0) {
                        sidebar(compact: compact, canToggle: !sidebarForcedCompact)
                            .frame(width: sidebarWidth)
                            .background(inWindow ? BellLayout.sidebarFill : .clear,
                                        ignoresSafeAreaEdges: foldedInWindow ? [] : .all)
                        contentColumn(detail: detailSession, width: geometry.size.width - sidebarWidth,
                                      atTopEdge: inWindow && !foldedInWindow)
                    }
                    .background(foldedInWindow ? BellLayout.contentFill : .clear)
                }
            } else {
                VStack(spacing: 0) {
                    listHeader(detail: detailSession)
                    contentPane
                    if detailSession == nil {
                        Divider()
                        footer
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { paneWidth = $0 }
            }
        }
        .alert(closingTitle, isPresented: closing, presenting: closingSession) { session in
            Button("关闭会话", role: .destructive) { actions.closeSession(session) }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("会结束这个会话的 Claude 进程，正在进行的这一轮会中断。对话会保留，之后可以用 claude --resume 恢复。")
        }
        .onChange(of: showsSidebar, initial: true) { _, shown in sidebarShown?(shown) }
        .onChange(of: style) { _, style in state.preserveSelection(afterSwitchTo: style, store) }
        // A field that stays in the header beside the sidebar keeps the keyboard when its
        // search ends; one that goes away takes the focus with it.
        .onChange(of: state.searchVisible) { _, visible in if visible { searchFocused = true } }
        .onChange(of: state.searchFocusRequest) { _, _ in searchFocused = true }
        .onChange(of: state.detailID) { _, id in
            if let id { store.markSeen(id) }
            searchFocused = id == nil && state.searchVisible
            // Back from a detail, the list takes the keyboard again, so ↑↓ and ↩ carry on.
            if id == nil && !state.searchVisible { state.requestSessionListFocus() }
            if state.renamingID != id { state.renamingID = nil }
        }
    }

    private var closingSession: Session? {
        state.closingID.flatMap { id in store.liveSessions.first { $0.id == id } }
    }

    private var closingTitle: String {
        closingSession.map { "关闭「\($0.title)」？" } ?? "关闭会话？"
    }

    /// Asked before ending a process: the round in progress is lost (HIG: confirm a
    /// destructive action whose result is hard to take back).
    private var closing: Binding<Bool> {
        Binding(get: { closingSession != nil }, set: { if !$0 { state.closingID = nil } })
    }

    /// One column: the app's name and search on top, or the way back from a detail. In
    /// the window it sits below the native title bar.
    private func listHeader(detail: Session?) -> some View {
        HStack(spacing: 10) {
            if let detail {
                detailBar(detail)
            } else if state.tasksVisible {
                pageBar("开发任务") { state.showTasks(false) }
            } else if let page = state.reportPage {
                pageBar(page.title) { state.showReportPage(nil) }
            } else if state.toolPage == .messages && state.conversationID != nil && paneWidth < MessagesPage.splitWidth {
                // The conversation in place of the list: one way back at a time, to the
                // colleagues, then from there to the sessions.
                pageBar(back: { state.conversationID = nil }, backTo: "消息") { EmptyView() }
            } else if let page = state.toolPage, !page.isTool {
                pageBar(page.title) { state.showToolPage(nil, store) }
            } else if state.toolPage != nil {
                // One column has no sidebar: the tools switch here instead.
                pageBar(back: { state.showToolPage(nil, store) }, iconOnly: true) { toolPicker }
            } else if state.searchVisible {
                BellAppIcon(size: 28)
                searchField
            } else {
                BellAppIcon(size: 28)
                Text(AppBrand.displayName).font(.panelHeader)
                Spacer(minLength: 0)
                searchButton
            }
            if detail != nil { QuickLinksButton(project: state.currentProject(store)) }
            // As beside the sidebar: a narrow header gives the open field the new session's room.
            if detail == nil && (state.toolPage == nil || state.toolPage == .requirements)
                && !(state.searchVisible && paneWidth < BellLayout.headerSearchWidth) {
                headerAction
            }
        }
        .padding(.leading, BellLayout.inset)
        .padding(.trailing, trailingInset(paneWidth: paneWidth))
        .modifier(PanelHeaderSurface(inWindow: inWindow))
        .background(BellLayout.contentFill)
    }

    /// The width of the page's column, so the header's actions sit over its trailing edge;
    /// nil when the page fills the pane, as the task list beside its detail does. Every
    /// page starts at the same leading inset, so only this edge can differ.
    private var pageColumnWidth: CGFloat? {
        // A session's rounds read as running text: the header keeps to them.
        if state.detailSession(store) != nil { return BellLayout.readingWidth }
        if let toolPage = state.toolPage {
            // A list beside its detail fills the pane, as the tasks page does.
            if toolPage == .requirements || toolPage == .messages { return nil }
            return BellLayout.workspaceWidth
        }
        if state.tasksVisible { return nil }
        return BellLayout.workspaceWidth
    }

    private func trailingInset(paneWidth: CGFloat) -> CGFloat {
        pageColumnWidth.map { BellLayout.trailingInset(paneWidth: paneWidth, maxWidth: $0) } ?? BellLayout.inset
    }

    /// The pane beside the sidebar, its header on top. With glass the header floats and
    /// the list scrolls under it.
    /// - Parameter atTopEdge: the traffic lights are over the sidebar, so the header sits
    ///   at the window's top edge instead of under an empty title bar.
    private func contentColumn(detail: Session?, width: CGFloat, atTopEdge: Bool) -> some View {
        contentPane
            .floatingHeader(glass) {
                contentHeader(detail: detail, width: width)
                    .environment(\.glassChrome, glass)
            }
            .ignoresSafeArea(.container, edges: atTopEdge ? .top : [])
            .background(BellLayout.contentFill)
    }

    private func contentHeader(detail: Session?, width: CGFloat) -> some View {
        let sessionPage = state.toolPage == nil && !state.tasksVisible && state.reportPage == nil
        // Wide enough for the field beside the title; narrower, a button opens it.
        let roomy = width >= BellLayout.headerSearchWidth
        return HStack(spacing: 10) {
            if let detail {
                detailBar(detail)
            } else if state.tasksVisible {
                pageTitle("开发任务")
            } else if let page = state.reportPage {
                pageTitle(page.title)
            } else if let page = state.toolPage {
                pageTitle(page.title)
            } else if state.showsResults {
                pageTitle("全局搜索")
            } else if state.needsAttentionOnly {
                pageTitle("待处理")
            } else if let project = state.pickedEntry(store) {
                projectTitle(project.name)
                if let branch = store.rootBranches[project.id] {
                    // Only shown: switching it would check out under the open sessions.
                    BranchTag(branch: branch)
                }
                if let caption = Copy.header(project.live) {
                    Text(caption)
                        .font(.rowDetail)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .layoutPriority(-1)
                }
                Spacer(minLength: 0)
            } else {
                // No project yet: search and 新建会话 still keep to the trailing edge.
                Spacer(minLength: 0)
            }
            if detail == nil {
                if !sessionPage || state.showsResults || state.needsAttentionOnly {
                    Spacer(minLength: 0)
                }
                if sessionPage {
                    if roomy {
                        searchBox(alwaysShown: true).frame(width: BellLayout.headerSearchFieldWidth)
                    } else if state.searchVisible {
                        searchBox().frame(maxWidth: .infinity)
                    } else {
                        searchButton
                    }
                }
            }
            if detail != nil { QuickLinksButton(project: state.currentProject(store)) }
            // A narrow header gives the open field the new session's room.
            if detail == nil && (state.toolPage == nil || state.toolPage == .requirements)
                && (roomy || !(sessionPage && state.searchVisible)) {
                askButton(sessionPage: sessionPage)
                headerAction
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassGroup(glass)
        .padding(.leading, BellLayout.inset)
        .padding(.trailing, trailingInset(paneWidth: width))
        // Over the list, the system's soft edge parts it from the header, not a rule.
        .modifier(PanelHeaderSurface(inWindow: inWindow, divided: !glass))
    }

    private func pageTitle(_ title: String) -> some View {
        Text(title).font(.panelHeader).accessibilityAddTraits(.isHeader)
    }

    /// One column: the way back to the sessions, then the page's name.
    private func pageBar(_ title: String, back: @escaping () -> Void) -> some View {
        pageBar(back: back) { pageTitle(title) }
    }

    private func pageBar<Title: View>(
        back: @escaping () -> Void, backTo: String = "会话", iconOnly: Bool = false, @ViewBuilder title: () -> Title
    ) -> some View {
        Group {
            Button(action: back) {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left").font(.system(size: 13, weight: .medium))
                    if !iconOnly { Text(backTo) }
                }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .frame(minWidth: BellLayout.controlHeight)
                .frame(height: BellLayout.controlHeight)
            }
            .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
            .accessibilityLabel("返回\(backTo)")
            .help("返回\(backTo)（Esc）")
            title()
            Spacer(minLength: 0)
        }
    }

    /// The three tools side by side, as a view switcher in the page's header.
    private var toolPicker: some View {
        Picker("工具", selection: Binding(get: { state.toolPage ?? state.lastToolPage },
                                          set: { state.showToolPage($0, store) })) {
            ForEach(ToolVisibility.shared.visibleTools, id: \.self) { page in
                Text(page.title).tag(page)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }

    /// The header's way to make something: a session, or on its own page a task (or an
    /// issue that becomes one), a review or a weekly report.
    @ViewBuilder private var headerAction: some View {
        // Wider apart than the header's glass group blends, so the pair stays two shapes.
        if state.tasksVisible {
            HStack(spacing: 10) {
                newIssueButton
                newTaskButton
            }
        } else if state.toolPage == .requirements {
            newRequirementButton
        } else if let page = state.reportPage {
            newReportButton(page)
        } else {
            HStack(spacing: 10) {
                newSessionMenu
                moreMenu
            }
        }
    }

    /// Words handed to Claude, beside the page's ＋: 问 <项目> on a project's sessions,
    /// 整理成需求 on the 需求 page.
    @ViewBuilder private func askButton(sessionPage: Bool) -> some View {
        if state.toolPage == .requirements {
            AskButton(title: "整理成需求", symbol: "text.bubble",
                      note: "几句话加飞书链接，交给 Claude 整理成一条需求") { close in
                RequirementAskPanel(intakes: store.intakes) { words in
                    guard let id = actions.requirements.tidy(words) else { return false }
                    if !state.requirementList.scope.includes(.new) { state.requirementList.scope = .open }
                    state.requirementID = id
                    close()
                    return true
                }
            }
        } else if sessionPage, showsSidebar, !state.showsResults, !state.needsAttentionOnly,
                  let picked = state.pickedEntry(store) {
            ProjectAskButton(project: picked, asks: store.asks, actions: actions)
        }
    }

    private func newReportButton(_ page: ReportPage) -> some View {
        let (title, note, action) = switch page {
        case .reviews: ("新建代码审查", "填写要审查的 MR 或分支", { actions.newReview(nil) })
        case .weekly: ("生成周报", "选本周、上周或一个月，整理这段时间的工作", actions.newWeekly)
        }
        return Button(action: action) {
            Label(title, systemImage: "plus")
                .padding(.horizontal, 10)
        }
        .buttonStyle(PrimarySegmentStyle())
        .modifier(PrimaryActionSurface(glass: glass))
        .help(note)
    }

    private var newIssueButton: some View {
        Button { state.captureIssue(project: nil) } label: {
            Label("记问题", systemImage: "exclamationmark.bubble")
                .padding(.horizontal, 6)
                .frame(height: BellLayout.controlHeight)
        }
        .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
        .fixedSize()
        .help("记一条不属于任何任务的问题，它会建成一个新任务（⇧⌘N）")
    }

    private var newTaskButton: some View {
        Button { state.openTaskCreator() } label: {
            Label("新建任务", systemImage: "plus")
                .padding(.horizontal, 10)
        }
        .buttonStyle(PrimarySegmentStyle())
        .modifier(PrimaryActionSurface(glass: glass))
        .help("记一条任务，只填标题也行（⌘N）")
    }

    private var newRequirementButton: some View {
        Button { state.requestRequirementComposer() } label: {
            Label("新建需求", systemImage: "plus")
                .padding(.horizontal, 10)
        }
        .buttonStyle(PrimarySegmentStyle())
        .modifier(PrimaryActionSurface(glass: glass))
        .help("手动填写一条需求（⌘N）；粘贴文字和导入文件在列表上方的「新建」里")
    }

    private func tasksButton(compact: Bool) -> some View {
        Button { state.showTasks(true) } label: {
            Label("任务", systemImage: "checklist")
                .labelStyle(TightLabelStyle())
                .font(.rowDetail)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, compact ? 4 : 8)
                .frame(height: BellLayout.controlHeight)
        }
        .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
        .help("开发任务：记下做到哪、在哪个分支和会话")
    }

    /// What still runs on a report page: the sidebar's count, the footer button's number.
    func runningCount(_ page: ReportPage) -> Int {
        switch page {
        case .reviews: reviews.jobs.count(where: \.running)
        case .weekly: weekly.jobs.count(where: \.running)
        }
    }

    /// What waits on the user on a report page: the MRs to review and what colleagues sent.
    func waitingCount(_ page: ReportPage) -> Int {
        switch page {
        case .reviews: ReviewBadge.count(assigned: reviews.assigned.waitingCount,
                                         incoming: store.peers.waitingCount, shown: showsReviewBadge)
        case .weekly: 0
        }
    }

    /// The page's short name and icon, and a number while something runs; a red badge
    /// instead when something waits on the user.
    private func reportButton(_ page: ReportPage, compact: Bool) -> some View {
        let running = runningCount(page)
        let waiting = waitingCount(page)
        return Button { state.showReportPage(page) } label: {
            HStack(spacing: 4) {
                Label(page.shortTitle, systemImage: page.symbol).labelStyle(TightLabelStyle())
                if waiting > 0 {
                    FilledBadge(count: waiting, color: Color(nsColor: .systemRed))
                } else if running > 0 {
                    Text("\(running)").monospacedDigit()
                }
            }
            .font(.rowDetail)
            .fixedSize()
            .padding(.horizontal, compact ? 4 : 8)
            .frame(height: BellLayout.controlHeight)
        }
        .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
        .accessibilityLabel(page.title)
        .accessibilityValue(Self.reportValue(running: running, waiting: waiting))
        .help(page.note)
    }

    /// 消息 in the one-column footer, with the unread count in red.
    private func messagesButton(compact: Bool) -> some View {
        let unread = store.chat.unreadCount
        return pageButton(.messages, count: unread, value: unread > 0 ? "\(unread) 条未读" : "", compact: compact)
    }

    private func requirementsButton(compact: Bool) -> some View {
        let count = store.requirements.newCount
        return pageButton(.requirements, count: count, value: count > 0 ? "\(count) 条待评估" : "", compact: compact)
    }

    /// 消息 or 需求 in the footer, with a red count of what waits on the user.
    private func pageButton(_ page: ToolPage, count: Int, value: String, compact: Bool) -> some View {
        Button { state.showToolPage(page, store) } label: {
            HStack(spacing: 4) {
                Label(page.title, systemImage: page.symbol).labelStyle(TightLabelStyle())
                if count > 0 { FilledBadge(count: count, color: Color(nsColor: .systemRed)) }
            }
            .font(.rowDetail)
            .fixedSize()
            .padding(.horizontal, compact ? 4 : 8)
            .frame(height: BellLayout.controlHeight)
            .background(state.toolPage == page ? BellLayout.selectionFill : .clear,
                        in: RoundedRectangle(cornerRadius: BellLayout.controlRadius))
        }
        .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
        .accessibilityLabel(page.title)
        .accessibilityValue(value)
        .help(page.note)
    }

    /// What a report page's button reads out: what waits, then what runs.
    static func reportValue(running: Int, waiting: Int) -> String {
        [waiting > 0 ? "\(waiting) 项等你处理" : nil, running > 0 ? "\(running) 个进行中" : nil]
            .compactMap { $0 }.joined(separator: "，")
    }

    /// A click starts a session in the current project; the arrow picks another one.
    /// Where no one project is shown, a click opens the list.
    /// Built from a button and a menu side by side: a `Menu` with a primary action is
    /// drawn by AppKit as a grey pull-down and ignores the accent fill.
    private var newSessionMenu: some View {
        let current = state.currentProject(store)
        let label = Label("新建会话", systemImage: "plus")
        let chevron = Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
        return HStack(spacing: 0) {
            if let current {
                Button { actions.launchInProject(current) } label: {
                    label.padding(.leading, 10).padding(.trailing, 8)
                }
                .help("在 \((current as NSString).lastPathComponent) 里新建会话（⌘N）")
                Rectangle()
                    .fill(.white.opacity(0.35))
                    .frame(width: 1, height: 14)
                    .accessibilityHidden(true)
                Menu { launchPlaces } label: { chevron.padding(.horizontal, 8) }
                    .help("换个项目新建会话")
                    .accessibilityLabel("换个项目新建会话")
            } else {
                Menu { launchPlaces } label: {
                    HStack(spacing: 6) { label; chevron }.padding(.horizontal, 10)
                }
                .help("选一个项目新建 Claude 会话")
            }
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(PrimarySegmentStyle())
        .modifier(PrimaryActionSurface(glass: glass))
    }

    @ViewBuilder private var launchPlaces: some View {
        let pinned = store.pinnedProjects
        // A folder since deleted or moved cannot start a session.
        let recent = Array(state.projects(store).lazy.map(\.id)
            .filter { !pinned.contains($0) && FileManager.default.fileExists(atPath: $0) }.prefix(8))
        if !pinned.isEmpty {
            Section("置顶项目") { launchProjectButtons(pinned) }
        }
        if !recent.isEmpty {
            Section("最近项目") { launchProjectButtons(recent) }
        }
        Button("选择文件夹…", systemImage: "folder", action: actions.launchInFolder)
    }

    /// What else starts from the header, kept out of 新建会话 so it only makes sessions.
    private var moreMenu: some View {
        MoreMenu(size: BellLayout.controlHeight, label: "更多操作") {
            Button("处理审查意见…", systemImage: "text.badge.checkmark") {
                state.captureIssue(project: nil, review: true)
            }
            Divider()
            Button("新建代码审查…", systemImage: "text.magnifyingglass") { actions.newReview(nil) }
        }
    }

    private func launchProjectButtons(_ paths: [String]) -> some View {
        ForEach(paths, id: \.self) { path in
            let name = (path as NSString).lastPathComponent
            let duplicated = paths.contains { $0 != path && ($0 as NSString).lastPathComponent == name }
            Button(duplicated ? (path as NSString).abbreviatingWithTildeInPath : name) {
                actions.launchInProject(path)
            }
        }
    }

    /// The picked project's name. Only a title: its actions are on the project's row.
    private func projectTitle(_ name: String) -> some View {
        Text(name)
            .font(.panelHeader)
            .lineLimit(1)
            .truncationMode(.middle)
            .accessibilityAddTraits(.isHeader)
            .help(name)
    }

    /// "‹ 项目名": the way back says where it goes, as in a navigation bar. Opened from a
    /// task's workspace, search results or 待处理, it goes back there.
    private func detailBar(_ detail: Session) -> some View {
        let back = state.tasksVisible ? "开发任务" : state.showsResults ? "全局搜索"
            : state.needsAttentionOnly ? "待处理" : detail.project.name
        return Group {
            Button { state.detailID = nil } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left").font(.system(size: 13, weight: .medium))
                    Text(back).lineLimit(1).truncationMode(.middle)
                }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .frame(height: BellLayout.controlHeight)
            }
            .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
            .accessibilityLabel("返回 \(back)")
            .help("返回（Esc）")
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private var searchButton: some View {
        if state.canBrowse(store) {
            toolButton(searchPrompt, symbol: "magnifyingglass", note: "搜索当前页面（⌘F）；全局搜索（⇧⌘F）") {
                state.showSearch(global: false)
            }
        }
    }

    private var attentionButton: some View {
        let count = state.attentionSessions(store).count
        return Button { state.showAttention(!state.needsAttentionOnly, store) } label: {
            Label(count > 0 ? "待处理 \(count)" : "待处理", systemImage: "tray")
                .labelStyle(TightLabelStyle())
                .font(.rowDetail)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 8)
                .frame(height: BellLayout.controlHeight)
                .background(state.needsAttentionOnly ? BellLayout.selectionFill : .clear,
                            in: RoundedRectangle(cornerRadius: BellLayout.controlRadius))
        }
        .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
        .accessibilityAddTraits(state.needsAttentionOnly ? .isSelected : [])
        .help("跨项目查看等你和出错的会话")
    }

    /// What a feature page is told: the tools' project, the projects to offer for it, and
    /// the host's requests.
    private func featureContext(for page: FeaturePage) -> FeatureContext {
        // Only a page that saves items for projects offers a picker; the others leave
        // every page's store unread.
        let projects = page.storedProjects == nil ? [] : (state.projects(store) + state.olderProjects(store)).map(\.id)
            + Features.pages.flatMap { $0.storedProjects?() ?? [] }
        return FeatureContext(
            openTransferSettings: { actions.openTransferSettings() }, visit: state.pageVisit,
            searchFocusRequest: state.pageSearchFocusRequest, project: state.toolProject,
            projects: projects, selectProject: { state.selectToolProject($0) }
        )
    }

    private var contentPane: some View {
        let session = state.detailSession(store)
        return Group {
            if let page = state.toolPage {
                VStack(spacing: 0) {
                    switch page {
                    case let .feature(id):
                        if let feature = Features.page(id) {
                            // Each page its own view, so one page's scroll position never carries to the next.
                            FeaturePageView(page: feature, context: featureContext(for: feature)).id(id)
                        }
                    case .requirements:
                        RequirementsPage(requirements: store.requirements, intakes: store.intakes, tasks: store.tasks,
                                         chat: store.feishu.chat, state: state, selection: Bindable(state).requirementID,
                                         openTask: { state.openTask($0) },
                                         actions: actions.requirements, projects: state.projects(store),
                                         isLive: { store.tracker.live[$0] != nil })
                    case .stats:
                        StatsPage(stats: store.stats, tasks: store.tasks, reviews: reviews)
                    case .messages:
                        MessagesPage(chat: store.chat, stickers: store.stickers, conversationID: Bindable(state).conversationID,
                                     drafts: Bindable(state).chatDrafts,
                                     openSettings: store.peers.openSettings, pasteRequest: state.chatPasteRequest,
                                     backInHeader: !showsSidebar)
                    }
                }
            } else if state.tasksVisible || state.canBrowse(store) || session != nil {
                ZStack {
                    browser
                        .opacity(session == nil ? 1 : 0)
                        .allowsHitTesting(session == nil)
                        .disabled(session != nil)
                        .accessibilityHidden(session != nil)
                    if let session {
                        detail(session)
                    }
                }
            } else {
                ScrollView {
                    // In the middle of the pane, as the empty states are.
                    setup.fillsPane()
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(BellLayout.contentFill)
    }

    private var browserID: String? {
        if state.showsResults { return nil }
        if state.needsAttentionOnly { return "attention" }
        return showsSidebar ? state.pickedEntry(store)?.id : nil
    }

    private var browser: some View {
        VStack(spacing: 0) {
            notice
            if state.tasksVisible {
                TasksPage(store: store, state: state, actions: actions.tasks)
            } else if state.reportPage == .reviews {
                ReviewsPage(reviews: reviews, store: store, state: state, detach: actions.openReview,
                            openTask: { state.openTask($0) }, openSettings: { actions.openWorkflowSettings(.review) },
                            searchFocusRequest: state.reportSearchFocusRequest)
            } else if state.reportPage == .weekly {
                WeeklyPage(weekly: weekly, store: store, state: state, detach: actions.openWeekly,
                           openSettings: { actions.openWorkflowSettings(.weekly) },
                           searchFocusRequest: state.reportSearchFocusRequest)
            } else {
                sessionBrowser
            }
        }
    }

    @ViewBuilder private var sessionBrowser: some View {
        if !showsSidebar && !state.searchVisible {
            HStack {
                statusSummary
                Spacer(minLength: 4)
                attentionButton
            }
            .pageColumn()
            .padding(.top, 8)
        }
        sessionScroll {
            TimelineView(.periodic(from: .now, by: 15)) { context in
                if state.awaitsFirstPoll(store) {
                    ProgressView().controlSize(.small).fillsPane()
                } else if state.needsAttentionOnly && !state.showsResults {
                    attentionPage(now: context.date)
                } else if showsSidebar && !state.showsResults {
                    if let picked = state.pickedEntry(store) {
                        projectPage(picked, now: context.date)
                    } else {
                        emptySessions
                    }
                } else {
                    listContent(now: context.date)
                }
            }
            // The rows' own width, inside the column's insets, decides how much a row says.
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { listWidth = $0 }
            .workspaceColumn()
        }
        .id(browserID)
    }

    private func attentionPage(now: Date) -> some View {
        let all = state.attentionSessions(store)
        let shown = state.shownAttentionSessions(store).filter { state.matches($0) }
        return VStack(alignment: .leading, spacing: BellLayout.cardGap) {
            if all.isEmpty {
                ContentUnavailableView("没有待处理会话", systemImage: "checkmark.circle")
                    .fillsPane()
            } else {
                if PanelState.canFilter(all) { attentionFilters(all) }
                if shown.isEmpty {
                    ContentUnavailableView("没有匹配的待处理会话", systemImage: "magnifyingglass")
                        .workspaceEmptyState()
                } else {
                    sessionCards(shown, now: now, showProject: true)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// 全部, 等你 and 出错 with their counts, only while both kinds are waiting.
    private func attentionFilters(_ all: [Session]) -> some View {
        let filter = state.attentionFilter
        return HStack(spacing: 4) {
            FilterPill(title: "全部", count: all.count, picked: filter == nil) { state.attentionFilter = nil }
            FilterPill(title: "等你", count: all.count { $0.state == .waiting }, picked: filter == .waiting) {
                state.attentionFilter = .waiting
            }
            FilterPill(title: "出错", count: all.count { $0.state == .failed }, picked: filter == .failed) {
                state.attentionFilter = .failed
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            searchBox()
            Button("取消") { state.closeSearch(restorePage: true) }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("关闭搜索（Esc）")
        }
    }

    private var searchPrompt: String {
        if state.isGlobalSearch { return "全局搜索会话或项目" }
        if state.needsAttentionOnly { return "搜索待处理会话" }
        if showsSidebar { return "搜索当前项目的会话" }
        return "搜索会话"
    }

    /// The field itself. Beside the sidebar it stays in the header when there is room
    /// (`alwaysShown`): typing starts the search, emptying it or Esc ends it.
    func searchBox(alwaysShown: Bool = false) -> some View {
        HStack(spacing: 6) {
            SearchFieldIcon()
            TextField(searchPrompt, text: Bindable(state).query)
                .textFieldStyle(.plain)
                .focused($searchFocused)
                // Beside the sidebar the header's field keeps to the picked project.
                .help(state.isGlobalSearch || !showsSidebar
                      ? "搜索会话、Worktree 分支或代码审查范围"
                      : "\(searchPrompt)；全局搜索按 ⇧⌘F")
                .accessibilityLabel(searchPrompt)
                .onChange(of: state.query) { _, query in
                    if showsSidebar && !query.isEmpty && !state.searchVisible { state.showSearch(global: false) }
                    // An emptied field that stays in place is no search: the sidebar's arrows
                    // work again and one Esc puts the popover away.
                    if alwaysShown && query.isEmpty && state.searchVisible && !state.isGlobalSearch {
                        state.closeSearch()
                    }
                    if state.searchVisible { state.selectedID = nil }
                }
                // ⌘F, type, ↩: on into the results without the mouse.
                .onSubmit { _ = state.enterSessionList(visible: state.selectableSessions(store)) }
                .onKeyPress(.downArrow) {
                    // While the input method composes, ↓ moves through its candidates.
                    if (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() == true { return .ignored }
                    return state.enterSessionList(visible: state.selectableSessions(store)) ? .handled : .ignored
                }
            if !state.query.isEmpty {
                SearchClearButton {
                    state.query = ""
                    searchFocused = true
                }
            }
        }
        .modifier(SearchFieldSurface(focused: searchFocused, glass: glass))
    }

    var statusSummary: some View {
        let sessions = store.liveSessions
        let waiting = sessions.count { $0.state == .waiting }
        let working = sessions.count { $0.state == .working || $0.state == .background }
        let failed = sessions.count { $0.state == .failed }
        return HStack(spacing: 14) {
            if waiting > 0 { status("\(waiting) 个等你", kind: .waiting) }
            if working > 0 { status("\(working) 个在工作", kind: .working) }
            if failed > 0 { status("\(failed) 个出错", kind: .failed) }
            if waiting == 0 && working == 0 && failed == 0 {
                Text(sessions.isEmpty ? "没有打开的会话" : "\(sessions.count) 个会话")
                    .font(.rowDetail)
                    .foregroundStyle(.secondary)
            }
        }
    }

    func status(_ title: String, kind: LampKind) -> some View {
        HStack(spacing: 6) {
            LampView(kind: kind)
            Text(title).font(.rowDetail).monospacedDigit()
        }
    }

    @ViewBuilder private var notice: some View {
        let connection = store.hooks.connection
        if store.listFailed {
            let message = store.liveSessions.isEmpty ? "无法读取当前会话" : "会话刷新失败，正在显示上次结果"
            noticeRow(message, actionTitle: "重试", action: actions.refreshSessions)
        } else if store.listIncomplete {
            noticeRow("部分会话数据无法识别", actionTitle: "重试", action: actions.refreshSessions)
        } else if !store.hooks.isReady {
            let stale = connection == .stale
            noticeRow(
                store.hooks.problem ?? store.hooks.listenerProblem
                    ?? (stale ? "Claude Code 连接已失效" : "连接 Claude Code 以接收会话通知"),
                actionTitle: connection == .notConnected ? "连接" : "重试",
                action: actions.connectHooks
            )
        } else if let outdated = state.outdatedTerminal, let page = outdated.app.downloadPage {
            // New sessions cannot open and jumps lose the exact pane until it is updated.
            noticeRow(outdated.app.outdatedNote(outdated.version), actionTitle: "更新", symbol: "arrow.down.circle") {
                NSWorkspace.shared.open(page)
            }
        } else if !store.notifier.hasEnabledDeliveryChannel && store.notifier.permission != .unknown {
            // Nothing would reach the user: say so, with the one step most likely to fix it.
            if !Notifier.isOn(Notifier.Key.system) {
                noticeRow("系统通知和气泡都关着，不会提醒", actionTitle: "打开系统通知", symbol: "bell.slash") {
                    UserDefaults.standard.set(true, forKey: Notifier.Key.system)
                }
            } else if store.notifier.permission == .notAsked {
                noticeRow("系统通知和气泡都关着，不会提醒", actionTitle: "允许通知", symbol: "bell.slash") {
                    Task { await store.notifier.requestPermission() }
                }
            } else {
                noticeRow("系统通知和气泡都关着，不会提醒", actionTitle: "打开系统设置", symbol: "bell.slash") {
                    if let url = Notifier.settingsURL { NSWorkspace.shared.open(url) }
                }
            }
        } else if store.notifier.permission == .notAsked {
            noticeRow("允许通知后，会话等你或做完时会提醒你", actionTitle: "允许通知") {
                Task { await store.notifier.requestPermission() }
            }
        } else if let release = store.updates.available {
            noticeRow("\(AppBrand.displayName) \(release.version) 已发布", actionTitle: "安装", symbol: "arrow.down.circle",
                      action: actions.installUpdate)
        }
    }

    private func noticeRow(
        _ message: String,
        actionTitle: String,
        symbol: String = "exclamationmark.circle",
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 7) {
            PanelSymbol(name: symbol)
            Text(message)
                .font(.rowDetail)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            Spacer(minLength: 4)
            Button(actionTitle, action: action).buttonStyle(.link).fixedSize()
        }
        .padding(10)
        .modifier(SessionGroupSurface())
        .pageColumn()
        .padding(.top, BellLayout.inset)
    }

    func sessionScroll<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        let rows = content()
        let visible = state.selectableSessions(store)
        let canFocusSessions = !visible.isEmpty && state.detailSession(store) == nil
        let focusID = visible.first { $0.id == state.selectedID }?.id ?? visible.first?.id
        return ScrollViewReader { proxy in
            ScrollView { rows }
                .background(alignment: .topLeading) {
                    ListKeyboardTarget(enabled: canFocusSessions)
                        .focused($listFocus, equals: .sessionList)
                        .accessibilityLabel("会话列表")
                        .accessibilityHint("用上下方向键选择会话，回车回到对应终端")
                        .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
                            guard press.modifiers.isEmpty else { return .ignored }
                            let key: SessionListKey = press.key == .upArrow ? .previous : .next
                            let handled = state.handleSessionListKey(key, focused: listFocus == .sessionList,
                                                                      visible: visible, using: actions.activate)
                            return handled ? .handled : .ignored
                        }
                        .onKeyPress(keys: [.return], phases: .down) { press in
                            guard press.modifiers.isEmpty else { return .ignored }
                            let handled = state.handleSessionListKey(.open, focused: listFocus == .sessionList,
                                                                      visible: visible, using: actions.activate)
                            return handled ? .handled : .ignored
                        }
                }
                .onChange(of: state.sessionListFocusRequest) { _, _ in
                    if canFocusSessions { listFocus = .sessionList }
                }
                .onChange(of: listFocus) { _, focus in
                    if focus == .sessionList {
                        // The list has the keyboard: the row ↩, ⌘C and ⌘I act on shows it.
                        state.selectedID = focusID
                        state.showSelection()
                        if let focusID { proxy.scrollTo(focusID) }
                    } else {
                        state.hideSessionKeyboardSelection()
                    }
                }
                .onChange(of: canFocusSessions) { _, enabled in
                    if !enabled && listFocus == .sessionList { listFocus = nil }
                }
                .onChange(of: focusID) { _, id in
                    if listFocus == .sessionList, let id, id != state.selectedID {
                        state.hideSessionKeyboardSelection()
                        state.selectedID = id
                    }
                }
                .onDisappear { state.hideSessionKeyboardSelection() }
                .onAppear {
                    if let id = state.selectedID { proxy.scrollTo(id) }
                }
                .onChange(of: state.selectedID) { _, id in
                    if let id { proxy.scrollTo(id) }
                }
                .onChange(of: store.pinnedProjects) { previous, current in
                    guard (!showsSidebar || state.showsResults),
                          let id = current.first, !previous.contains(id) else { return }
                    proxy.scrollTo(id, anchor: .top)
                }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func listContent(now: Date) -> some View {
        let groups = PanelLayout.groups(store.liveSessions.filter { state.matches($0) }, pinned: store.pinnedProjects)
        let recent = state.showsResults ? state.closedResults(store)
            : PanelLayout.listed(store.tracker.recent).filter { state.matches($0) }
        // Global search reads Claude Code's own saved sessions too, each file once.
        let saved = state.showsResults && state.isFiltering ? state.searchableHistory(store) : []
        let asksRecords = state.isGlobalSearch && state.highlightTerm != nil && hasRecords
        return VStack(spacing: BellLayout.cardGap) {
            if groups.isEmpty && recent.isEmpty {
                if store.history.isLoading(saved) {
                    ProgressView().controlSize(.small).workspaceEmptyState()
                } else if asksRecords {
                    // Not the full pane: the way to ask Claude below has to stay in sight.
                    ContentUnavailableView("没有匹配的会话", systemImage: "magnifyingglass")
                        .workspaceEmptyState()
                } else {
                    emptySessions
                }
            }
            ForEach(groups) { group in
                let expanded = state.isExpanded(group.id)
                VStack(spacing: 0) {
                    let pinned = store.pinnedProjects.contains(group.id)
                    ProjectPinRow(pinned: pinned,
                                  toggle: { store.toggleProjectPin(group.id) },
                                  newSession: { actions.launchInProject(group.id) },
                                  newReview: reviewAction(for: group.id),
                                  newIssue: { state.captureIssue(project: group.id) },
                                  handleReview: { state.captureIssue(project: group.id, review: true) },
                                  reveal: { actions.revealProject(group.id) },
                                  // As in the sidebar: the project's commands not only on a right-click.
                                  menuLabel: "更多项目操作：\(group.name)") {
                        let heading = projectHeading(group.name, pinned: pinned,
                                                     count: group.sessions.count,
                                                     expanded: state.searchVisible ? nil : expanded)
                        if state.searchVisible {
                            heading
                        } else {
                            Button { state.toggle(group.id) } label: { heading }
                                .buttonStyle(BellButtonStyle(hovers: false))
                                .accessibilityValue(expanded ? "已展开" : "已折叠")
                        }
                    }
                    if expanded {
                        CardDivider()
                        sessionRows(group.sessions, now: now)
                    }
                }
                .modifier(SessionGroupSurface())
                .id(group.id)
            }
            if !recent.isEmpty {
                historySection(recent, now: now, expanded: state.recentExpanded || state.searchVisible,
                               onToggle: state.searchVisible ? nil : { state.recentExpanded.toggle() })
                    .modifier(SessionGroupSurface())
            }
            if asksRecords, let question = state.highlightTerm {
                askRecordsRow(question)
            }
        }
        .frame(maxWidth: .infinity)
        .task(id: saved.count) { store.history.load(saved) }
    }

    /// Below the results, found or not: the same words asked of Claude over the task,
    /// weekly and review records, for what a session title cannot answer.
    private func askRecordsRow(_ question: String) -> some View {
        Button { actions.askRecords(question) } label: {
            HStack(spacing: BellLayout.rowGap) {
                Image(systemName: "arrow.up.forward.app")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(width: 12)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("在开发记录里问 Claude")
                        .font(.rowTitle)
                    Text("「\(question)」")
                        .font(.rowDetail)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, BellLayout.rowInset + BellLayout.rowLeading)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(BellButtonStyle(radius: BellLayout.groupRadius))
        .modifier(SessionGroupSurface())
        .help("在终端开一个 Claude 会话，查开发任务、周报和审查记录来回答")
    }

    /// The system's empty state, as on every other page, in the middle of the pane.
    var emptySessions: some View {
        Group {
            if state.isFiltering {
                ContentUnavailableView("没有匹配的会话", systemImage: "magnifyingglass")
            } else {
                ContentUnavailableView("还没有会话", systemImage: "terminal",
                                       description: Text("在终端运行 Claude Code 后，会话会显示在这里"))
            }
        }
        .fillsPane()
    }

    private func projectHeading(_ name: String, pinned: Bool, count: Int?, expanded: Bool?) -> some View {
        HStack(spacing: 8) {
            SidebarIcon(symbol: "folder")
            Text(SearchHighlight.text(name, term: state.highlightTerm))
                .font(.groupName).lineLimit(1).truncationMode(.middle)
            if pinned { PinMark() }
            Spacer(minLength: 4)
            if let count { CountBadge(count: count).accessibilityLabel("\(count) 个会话") }
            disclosure(expanded)
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .contentShape(Rectangle())
        .help(name)
    }

    private func historyHeading(count: Int, expanded: Bool?) -> some View {
        HStack(spacing: 8) {
            PanelSymbol(name: "clock")
            Text("已关闭").font(.groupName)
            Spacer(minLength: 4)
            CountBadge(count: count).accessibilityLabel("\(count) 个会话")
            disclosure(expanded)
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .contentShape(Rectangle())
    }

    @ViewBuilder func disclosure(_ expanded: Bool?) -> some View {
        if let expanded {
            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .rotationEffect(.degrees(expanded ? 90 : 0))
                .frame(width: 16)
                .accessibilityHidden(true)
        }
    }

    func historySection(_ sessions: [Session], now: Date, expanded: Bool, onToggle: (() -> Void)?) -> some View {
        VStack(spacing: 0) {
            if let onToggle {
                Button(action: onToggle) {
                    historyHeading(count: sessions.count, expanded: expanded)
                }
                .buttonStyle(BellButtonStyle())
                .accessibilityValue(expanded ? "已展开" : "已折叠")
            } else {
                historyHeading(count: sessions.count, expanded: nil)
            }
            if expanded {
                CardDivider()
                // Search mixes every project's closed sessions: each says whose it is.
                sessionRows(sessions, now: now, compact: true, showProject: state.searchVisible)
            }
        }
    }

    func sessionRows(_ sessions: [Session], now: Date, compact: Bool = false,
                     showProject: Bool = false) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(sessions) { session in
                if session.id != sessions.first?.id {
                    CardDivider(leading: BellLayout.rowTextLeading)
                }
                row(session, now: now, compact: compact, showProject: showProject)
            }
        }
        .padding(.vertical, BellLayout.rowInset)
        // A row that changes place moves there, as UI_DESIGN.md §9 asks.
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: sessions.map(\.id))
    }

    /// A group of peer sessions scans as a list, without a full card for every row.
    func sessionCards(_ sessions: [Session], now: Date, showProject: Bool = false) -> some View {
        sessionRows(sessions, now: now, showProject: showProject)
            .modifier(SessionGroupSurface())
    }

    private func row(_ session: Session, now: Date, compact: Bool, showProject: Bool,
                     fillsCard: Bool = false) -> some View {
        SessionRowView(
            session: session,
            now: now,
            showProject: showProject,
            compact: compact,
            wide: listWidth >= BellLayout.wideRowWidth,
            selected: state.selectionShown && state.selectedID == session.id,
            keyboardFocused: listFocus == .sessionList && state.selectedID == session.id,
            highlight: state.highlightTerm,
            feedback: state.feedbackText(for: session.id),
            statusPending: store.tracker.isPendingClosure(session.id),
            onActivate: {
                state.selectedID = session.id
                actions.activate(session)
            },
            onCopy: { actions.copyResume(session) },
            onReveal: { actions.reveal(session) },
            onClose: session.isEnded ? nil : { state.closingID = session.id },
            onDetail: {
                state.selectedID = session.id
                state.detailID = session.id
            },
            // In the row while the list shows; the hidden list under a detail never edits.
            renaming: Binding(
                get: { state.renamingID == session.id && state.detailID == nil },
                set: {
                    if $0 { state.selectedID = session.id }
                    state.renamingID = $0 ? session.id : nil
                }
            ),
            onRename: { try store.rename(session, to: $0) },
            tasks: store.tasks,
            taskActions: actions.tasks,
            fillsCard: fillsCard,
            host: store.hosts[session.id],
            workBranch: store.workBranch(of: session.id, cwd: session.cwd),
            feedbackFailed: state.feedbackFailed(for: session.id),
            // Beside the sidebar a project's page has its branch in the header.
            headerBranch: showsSidebar && !state.showsResults && !state.needsAttentionOnly
                ? store.rootBranches[session.project.root] : nil,
            onToggleSeen: seenToggle(for: session),
            onAllSeen: store.liveSessions.contains { $0.state == .completed && $0.id != session.id }
                ? { store.markAllSeen() } : nil
        )
        .id(session.id)
    }

    private func seenToggle(for session: Session) -> (() -> Void)? {
        guard !session.isEnded else { return nil }
        switch session.state {
        case .completed: return { store.markSeen(session.id) }
        case .idle: return { store.markUnseen(session.id) }
        default: return nil
        }
    }

    private func detail(_ session: Session) -> some View {
        let fallback = state.terminalFallback.flatMap { $0.sessionID == session.id ? $0 : nil }
        return ScrollView {
            TimelineView(.periodic(from: .now, by: 15)) { context in
                SessionDetailView(
                    session: session,
                    now: context.date,
                    feedback: state.feedbackText(for: session.id),
                    statusPending: store.tracker.isPendingClosure(session.id),
                    terminalUnavailable: fallback != nil && !session.isEnded,
                    openTerminalApp: fallback?.pid == nil ? nil : { actions.openTerminalApp(session) },
                    loadWorkspace: { cwd, force in await store.workspaceSnapshot(cwd: cwd, force: force) },
                    onActivate: { actions.activate(session) },
                    onCopy: { actions.copyResume(session) },
                    onReveal: { actions.reveal(session) },
                    onClose: session.isEnded ? nil : { state.closingID = session.id },
                    onBranch: { await actions.branch(session, $0) },
                    renaming: Binding(
                        get: { state.renamingID == session.id },
                        set: { state.renamingID = $0 ? session.id : nil }
                    ),
                    onRename: { try store.rename(session, to: $0) },
                    tasks: store.tasks,
                    taskActions: actions.tasks,
                    requirements: store.requirements,
                    requirementActions: actions.requirements,
                    host: store.hosts[session.id],
                    workBranch: store.workBranch(of: session.id, cwd: session.cwd),
                    feedbackFailed: state.feedbackFailed(for: session.id),
                    tabCycle: state.sessionTabCycle
                )
                .workspaceColumn(maxWidth: BellLayout.readingWidth, top: 12)
            }
        }
        .id(session.id)
    }

    @ViewBuilder private var setup: some View {
        switch store.claude {
        case .locating:
            ProgressView("正在查找 Claude Code…").controlSize(.small)
        case .notFound:
            setupMessage("找不到 Claude Code", symbol: "terminal",
                         description: "请选择 Claude Code 的可执行文件。") {
                Button("选择文件…", action: actions.chooseClaude).buttonStyle(.bordered)
            }
        case .ready:
            if state.awaitsFirstPoll(store) {
                ProgressView("正在读取会话…").controlSize(.small)
            } else if store.listFailed {
                setupMessage("无法读取会话", symbol: "exclamationmark.circle",
                             description: "请确认 Claude Code 支持 claude agents --json。") {
                    Button("重试", action: actions.refreshSessions).buttonStyle(.bordered)
                }
            } else {
                setupMessage("连接 Claude Code", symbol: "bell",
                             description: "连接后，\(AppBrand.displayName) 可在会话需要确认、完成或出错时提醒你。") {
                    HStack {
                        Button("连接", action: actions.connectHooks).buttonStyle(.bordered)
                        Button("查看连接说明", action: actions.explainHooks).buttonStyle(.link)
                    }
                    if let problem = store.hooks.problem ?? store.hooks.listenerProblem {
                        Text(problem).font(.rowDetail).foregroundStyle(Color.bellRed)
                    }
                }
            }
        }
    }

    private func setupMessage<Actions: View>(_ title: String, symbol: String, description: String,
                                              @ViewBuilder actions: () -> Actions) -> some View {
        VStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 24, weight: .light))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(title).font(.headline)
            Text(description).font(.rowDetail).foregroundStyle(.secondary)
            actions()
        }
        .multilineTextAlignment(.center)
        .padding(20)
        .frame(maxWidth: 340)
        .modifier(SessionGroupSurface())
        .padding(BellLayout.inset)
    }

    /// Settings with its key on the left, the other pages on the right. Quitting is in
    /// the menu bar icon's and the desktop icon's menus, and on ⌘Q.
    private var footer: some View {
        ViewThatFits(in: .horizontal) {
            footerItems(compact: false)
            footerItems(compact: true)
        }
        .font(.rowDetail)
        .foregroundStyle(.secondary)
        // On the page's column, as the header is; the buttons' own padding makes up the 8.
        .padding(.leading, BellLayout.inset - 8)
        .padding(.trailing, trailingInset(paneWidth: paneWidth) - 8)
        .frame(height: 40)
    }

    /// The pages that carry a count stay in the row; the rest are behind 更多, so the
    /// row fits the narrow panel however many pages there are.
    private func footerItems(compact: Bool) -> some View {
        HStack(spacing: 4) {
            if compact {
                toolButton("设置", symbol: "gearshape", note: "打开设置（⌘,）", action: actions.openSettings)
            } else {
                settingsButton.fixedSize()
            }
            Spacer(minLength: 4)
            tasksButton(compact: compact)
            requirementsButton(compact: compact)
            reportButton(.reviews, compact: compact)
            messagesButton(compact: compact)
            footerMore(compact: compact)
        }
    }

    /// 周报, 数据 and the tools. A weekly report being written shows as a number beside
    /// it, as on 周报's own button before; the button is marked while one of them is open.
    private func footerMore(compact: Bool) -> some View {
        let tools = ToolVisibility.shared.visibleTools
        let running = runningCount(.weekly)
        let onPage = state.reportPage == .weekly || state.toolPage == .stats || state.toolPage?.isTool == true
        return Menu {
            Button(ReportPage.weekly.title, systemImage: ReportPage.weekly.symbol) { state.showReportPage(.weekly) }
            Button(ToolPage.stats.title, systemImage: ToolPage.stats.symbol) { state.showToolPage(.stats, store) }
            if !tools.isEmpty {
                Section("工具") {
                    ForEach(tools, id: \.self) { page in
                        Button(page.title, systemImage: page.symbol) { state.showToolPage(page, store) }
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Label("更多", systemImage: "ellipsis.circle").labelStyle(TightLabelStyle())
                if running > 0 { Text("\(running)").monospacedDigit() }
            }
            .font(.rowDetail)
            .fixedSize()
            .padding(.horizontal, compact ? 4 : 8)
            .frame(height: BellLayout.controlHeight)
            .background(onPage ? BellLayout.selectionFill : .clear,
                        in: RoundedRectangle(cornerRadius: BellLayout.controlRadius))
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
        .fixedSize()
        .accessibilityLabel("更多页面")
        .accessibilityValue(running > 0 ? "周报 \(running) 个进行中" : "")
        .accessibilityAddTraits(onPage ? .isSelected : [])
        .help("周报、数据和工具")
    }

    /// The way into Settings, its shortcut shown as a keycap rather than in a tooltip.
    var settingsButton: some View {
        Button(action: actions.openSettings) {
            HStack(spacing: 6) {
                Label("设置", systemImage: "gearshape")
                KeyCap(keys: "⌘,")
            }
            .padding(.horizontal, 8)
            .frame(height: BellLayout.controlHeight)
        }
        .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
        .accessibilityLabel("设置")
        .help("打开设置（⌘,）")
    }

    func toolButton(_ title: String, symbol: String, note: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .frame(width: BellLayout.controlHeight, height: BellLayout.controlHeight)
        }
        .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
        .accessibilityLabel(title)
        .help(note ?? title)
    }
}

/// The red count on 代码审查 in the sidebar and on its footer button: what waits on the
/// user, until they review it or mark it handled; opening it does not clear it. A switch
/// in Settings › 通知 turns it off; the page itself still shows what waits.
enum ReviewBadge {
    static let key = "review.badge"

    static func count(assigned: Int, incoming: Int, shown: Bool) -> Int {
        shown ? assigned + incoming : 0
    }
}
