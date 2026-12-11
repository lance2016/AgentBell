import BellCore
import BellUI
import SwiftUI

extension PanelView {
    /// The pages, the cross-project inbox first, then the tools and the projects, all in
    /// one scrolling column as in Finder's sidebar, so a short window still reaches every
    /// one; settings stay at the bottom. The 工具 and 项目 headings fold their groups.
    /// Search is in the content header. Folded, each item is its icon alone, a project its
    /// initial, and the name shows on hover.
    func sidebar(compact: Bool, canToggle: Bool) -> some View {
        let projectGroups = state.sidebarProjectGroups(store)
        let attentionPicked = state.needsAttentionOnly && !state.showsResults
        // A session's detail opened from a task still belongs to the tasks page.
        let tasksPicked = state.tasksVisible
        let reportPicked = state.detailID == nil ? state.reportPage : nil
        // A detail opened from search results goes back to them, so no project is picked.
        let picked = attentionPicked || tasksPicked || reportPicked != nil || state.toolPage != nil
            || state.showsResults
            ? nil : state.detailSession(store)?.project.root ?? state.pickedEntry(store)?.id
        let visibleProjects = projectGroups.visible(olderExpanded: state.olderProjectsExpanded)
        let keyboardProject = visibleProjects.first { $0.id == picked }?.id ?? visibleProjects.first?.id
        // Folded to icons the headings are rules: nothing to click, so every group shows.
        let showsTools = compact || !toolsFolded
        let showsProjects = compact || !projectsFolded
        let canFocusProjects = state.canNavigateSidebarProjects && keyboardProject != nil && showsProjects

        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    VStack(spacing: 2) {
                        sidebarAttention(picked: attentionPicked, compact: compact)
                        sidebarTasks(picked: tasksPicked, compact: compact)
                        sidebarRequirements(picked: state.toolPage == .requirements, compact: compact)
                        sidebarReport(.reviews, picked: reportPicked == .reviews, compact: compact)
                        sidebarReport(.weekly, picked: reportPicked == .weekly, compact: compact)
                        sidebarPage(ToolPage.stats.title, symbol: ToolPage.stats.symbol, count: 0,
                                    picked: state.toolPage == .stats, compact: compact, note: ToolPage.stats.note) {
                            state.showToolPage(.stats, store)
                        }
                        sidebarMessages(picked: state.toolPage == .messages, compact: compact)
                    }
                    .padding(.horizontal, 10)
                    .padding(.top, 12)
                    // The tools apart from the pages about work, then the projects,
                    // each under its own heading.
                    let tools = ToolVisibility.shared.visibleTools
                    if !tools.isEmpty { sidebarHeading("工具", compact: compact, folded: $toolsFolded) }
                    if showsTools {
                        VStack(spacing: 2) {
                            ForEach(tools, id: \.self) { page in
                                sidebarPage(page.title, symbol: page.symbol, count: 0, picked: state.toolPage == page,
                                            compact: compact, note: page.note) {
                                    state.showToolPage(page, store)
                                }
                            }
                        }
                        .padding(.horizontal, 10)
                        .accessibilityElement(children: .contain)
                        .accessibilityLabel("工具")
                    }
                    sidebarHeading("项目", compact: compact, folded: $projectsFolded)
                    if showsProjects {
                        VStack(spacing: 2) {
                            ForEach(projectGroups.active) { project in
                                sidebarProject(project, picked: picked, keyboardProject: keyboardProject,
                                               compact: compact, showCount: true)
                            }
                            olderProjects(projectGroups.older, picked: picked, keyboardProject: keyboardProject, compact: compact)
                        }
                        .padding(.horizontal, 10)
                        .accessibilityElement(children: .contain)
                        .accessibilityLabel("项目")
                    }
                }
                .padding(.bottom, 8)
            }
            .background(alignment: .topLeading) {
                ListKeyboardTarget(enabled: canFocusProjects)
                    .focused($listFocus, equals: .sidebar)
                    .accessibilityLabel("项目列表")
                    .accessibilityHint("用上下方向键切换项目")
                    .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
                        guard press.modifiers.isEmpty, listFocus == .sidebar else { return .ignored }
                        return state.pickAdjacentProject(by: press.key == .upArrow ? -1 : 1, store) ? .handled : .ignored
                    }
            }
            .onChange(of: picked, initial: true) { _, id in
                guard let id else { return }
                if projectGroups.older.contains(where: { $0.id == id }) && !state.olderProjectsExpanded {
                    state.olderProjectsExpanded = true
                } else {
                    proxy.scrollTo(id)
                }
            }
            .onChange(of: state.olderProjectsExpanded) { _, expanded in
                if expanded, let picked, projectGroups.older.contains(where: { $0.id == picked }) {
                    proxy.scrollTo(picked)
                }
            }
            .onChange(of: listFocus) { _, focus in
                if focus == .sidebar, let keyboardProject { proxy.scrollTo(keyboardProject) }
            }
            .onChange(of: canFocusProjects) { _, enabled in
                if !enabled && listFocus == .sidebar { listFocus = nil }
            }
            .onChange(of: store.pinnedProjects) { previous, current in
                if let id = current.first, !previous.contains(id) { proxy.scrollTo(id, anchor: .top) }
            }
        }
        .sidebarFooter {
            Group {
                if compact {
                    VStack(spacing: 4) {
                        toolButton("设置", symbol: "gearshape", note: "打开设置（⌘,）", action: actions.openSettings)
                        if canToggle { sidebarToggle }
                    }
                    .padding(.vertical, 10)
                } else {
                    HStack(spacing: 4) {
                        settingsButton
                        Spacer(minLength: 0)
                        sidebarToggle
                    }
                    .frame(height: 48)
                }
            }
            .font(.rowDetail)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
        }
    }

    /// A group's name, closer to its items than to the group above; a click folds the
    /// group under it, as a Finder sidebar section does, and the arrow says which way it
    /// is. With the sidebar folded to icons, a rule stands in for it.
    @ViewBuilder private func sidebarHeading(_ title: String, compact: Bool, folded: Binding<Bool>) -> some View {
        if compact {
            Divider()
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
        } else {
            Button {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { folded.wrappedValue.toggle() }
            } label: {
                HStack(spacing: 4) {
                    Text(title)
                        .font(.system(size: 11, weight: .semibold))
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .rotationEffect(.degrees(folded.wrappedValue ? 0 : 90))
                        .accessibilityHidden(true)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .frame(height: 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(BellButtonStyle(radius: BellLayout.rowRadius))
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .padding(.bottom, 2)
            .accessibilityLabel(title)
            .accessibilityValue(folded.wrappedValue ? "已收起" : "已展开")
            .accessibilityHint(folded.wrappedValue ? "展开\(title)" : "收起\(title)")
            .accessibilityAddTraits(.isHeader)
            .help(folded.wrappedValue ? "展开\(title)" : "收起\(title)")
        }
    }

    /// Folds the sidebar to its icons and back, as ⌃⌘S does in Finder and Mail.
    private var sidebarToggle: some View {
        let title = sidebarCollapsed ? "展开侧栏" : "收起侧栏"
        return toolButton(title, symbol: "sidebar.left", note: "\(title)（⌃⌘S）") {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { sidebarCollapsed.toggle() }
        }
        .keyboardShortcut("s", modifiers: [.control, .command])
    }

    /// Projects with only older sessions, folded under the rest.
    @ViewBuilder private func olderProjects(_ older: [ProjectEntry], picked: String?, keyboardProject: String?, compact: Bool) -> some View {
        if !older.isEmpty {
            let expanded = state.olderProjectsExpanded
            Button { state.olderProjectsExpanded.toggle() } label: {
                HStack(spacing: 8) {
                    if compact {
                        disclosure(expanded).frame(maxWidth: .infinity)
                    } else {
                        Text("更早的项目")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        Text("\(older.count)")
                            .font(.rowTime)
                            .foregroundStyle(.secondary)
                        disclosure(expanded)
                    }
                }
                .padding(.horizontal, 8)
                .frame(height: 30)
                .contentShape(Rectangle())
            }
            .buttonStyle(BellButtonStyle(radius: BellLayout.rowRadius + 2))
            .padding(.top, 10)
            .help(compact ? "更早的项目（\(older.count) 个）" : "30 天内有会话、但最近没打开过的项目")
            // Folded, the chevron alone says nothing.
            .accessibilityLabel("更早的项目")
            .accessibilityValue(expanded ? "已展开" : "已折叠")
            if expanded {
                ForEach(older) { project in
                    sidebarProject(project, picked: picked, keyboardProject: keyboardProject, compact: compact, showCount: false)
                }
            }
        }
    }

    private func sidebarProject(_ project: ProjectEntry, picked: String?, keyboardProject: String?,
                                compact: Bool, showCount: Bool) -> some View {
        let isPicked = project.id == picked
        let pinned = store.pinnedProjects.contains(project.id)
        return ProjectPinRow(pinned: pinned, radius: BellLayout.rowRadius + 2,
                             toggle: { store.toggleProjectPin(project.id) },
                             newSession: { actions.launchInProject(project.id) },
                             newReview: reviewAction(for: project.id),
                             newIssue: { state.captureIssue(project: project.id) },
                             handleReview: { state.captureIssue(project: project.id, review: true) },
                             reveal: { actions.revealProject(project.id) },
                             remove: project.live.isEmpty ? { store.forgetProject(project.id) } : nil,
                             menuLabel: compact ? nil : "更多项目操作：\(project.name)",
                             overlaysMenu: true) {
            ProjectItem(project: project, picked: isPicked, showCount: showCount,
                        compact: compact, pinned: pinned) {
                state.pick(project: project.id, store)
            }
        }
        .background(isPicked ? BellLayout.selectionFill : .clear,
                    in: RoundedRectangle(cornerRadius: BellLayout.rowRadius + 2, style: .continuous))
        .modifier(ListRowFocus(focused: listFocus == .sidebar && project.id == keyboardProject, radius: BellLayout.rowRadius + 2))
        .id(project.id)
    }

    private func sidebarAttention(picked: Bool, compact: Bool) -> some View {
        let count = state.attentionSessions(store).count
        return sidebarPage("待处理", symbol: "tray", count: count, picked: picked,
                           compact: compact, asksForYou: true, note: "查看所有项目中等你或出错的会话") {
            state.showAttention(true, store)
        }
        .accessibilityValue("\(count) 个待处理会话")
    }

    /// Nothing to ask about without tasks, weekly reports or reviews.
    var hasRecords: Bool {
        !store.tasks.tasks.isEmpty || !weekly.records.isEmpty || !reviews.records.isEmpty
    }

    /// The count is what is to do or in progress: not paused, done or cancelled.
    private func sidebarTasks(picked: Bool, compact: Bool) -> some View {
        let count = store.tasks.tasks.count { $0.status.isActive }
        return sidebarPage("开发任务", symbol: "checklist", count: count, picked: picked,
                           compact: compact, note: "记下做到哪、在哪个分支和会话，回来时一键恢复") {
            state.showTasks(true)
        }
        .accessibilityValue("\(count) 个待开始或进行中的任务")
    }

    /// The count is what waits to be looked at: it asks for the user, so it is red.
    private func sidebarRequirements(picked: Bool, compact: Bool) -> some View {
        let page = ToolPage.requirements
        let count = store.requirements.newCount
        return sidebarPage(page.title, symbol: page.symbol, count: count, picked: picked, compact: compact,
                           asksForYou: count > 0, note: page.note) {
            state.showToolPage(.requirements, store)
        }
        .accessibilityValue(count > 0 ? "\(count) 条待评估" : "")
    }

    /// The count is what still runs; a failed one waits on the page, not as a badge. What
    /// waits on the user, such as an MR to review, is a red badge instead.
    private func sidebarReport(_ page: ReportPage, picked: Bool, compact: Bool) -> some View {
        let running = runningCount(page)
        let waiting = waitingCount(page)
        return sidebarPage(page.title, symbol: page.symbol, count: waiting > 0 ? waiting : running, picked: picked,
                           compact: compact, asksForYou: waiting > 0, note: page.note) {
            state.showReportPage(page)
        }
        .accessibilityValue(Self.reportValue(running: running, waiting: waiting))
    }

    /// 消息, with how many messages are unread: they ask for the user, so the count is red.
    private func sidebarMessages(picked: Bool, compact: Bool) -> some View {
        let page = ToolPage.messages
        let unread = store.chat.unreadCount
        return sidebarPage(page.title, symbol: page.symbol, count: unread, picked: picked, compact: compact,
                           asksForYou: unread > 0, note: page.note) {
            state.showToolPage(.messages, store)
        }
        .accessibilityValue(unread > 0 ? "\(unread) 条未读" : "")
    }

    /// 新建审查 in a project's menu, only where there is a Git repository to review.
    func reviewAction(for project: String) -> (() -> Void)? {
        guard ReviewPreference.canReview(project) else { return nil }
        return { actions.newReview(project) }
    }

    /// A page above the projects, such as 待处理: picked like a project, with a count.
    /// A count that asks for you is a red badge, as System Settings marks an update.
    private func sidebarPage(_ title: String, symbol: String, count: Int, picked: Bool,
                             compact: Bool, asksForYou: Bool = false, note: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if compact {
                    // Folded, only what asks for you is marked, as a dot on the icon.
                    SidebarIcon(symbol: symbol)
                        .overlay(alignment: .topTrailing) {
                            if asksForYou && count > 0 {
                                Circle().fill(Color(nsColor: .systemRed)).frame(width: 7, height: 7).offset(x: 2, y: -1)
                            }
                        }
                        .frame(maxWidth: .infinity)
                } else {
                    SidebarIcon(symbol: symbol)
                    Text(title)
                        .font(.system(size: 13))
                    Spacer(minLength: 0)
                    if count > 0 {
                        SidebarCount(count: count, picked: picked, asksForYou: asksForYou)
                    }
                }
            }
            .padding(.horizontal, compact ? 0 : 8)
            .frame(height: 30)
            .contentShape(Rectangle())
            .background(picked ? BellLayout.selectionFill : .clear,
                        in: RoundedRectangle(cornerRadius: BellLayout.rowRadius + 2, style: .continuous))
        }
        .buttonStyle(BellButtonStyle(radius: BellLayout.rowRadius + 2))
        .accessibilityLabel(title)
        .accessibilityAddTraits(picked ? .isSelected : [])
        // Folded, the tooltip is the only place the name is left.
        .help(compact ? "\(title)：\(note)" : note)
    }

    /// One project in the content pane: its sessions on a card, and the closed ones
    /// folded away on a card under it. Its name and how it stands are the pane's title.
    func projectPage(_ project: ProjectEntry, now: Date) -> some View {
        let live = project.live.filter { state.matches($0) }
        return VStack(spacing: BellLayout.cardGap) {
            if !live.isEmpty {
                sessionCards(live, now: now)
            }
            if state.isFiltering && live.isEmpty && state.closedItems(project, store).isEmpty {
                ContentUnavailableView("没有匹配的项目会话", systemImage: "magnifyingglass",
                                       description: Text("全局搜索按 ⇧⌘F"))
                    .fillsPane()
            } else {
                closedCard(project, now: now)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

/// Pinned historical projects are still projects: promote them into the same ordered
/// list while leaving unpinned history under the fold.
struct SidebarProjectGroups {
    let active: [ProjectEntry]
    let older: [ProjectEntry]

    func visible(olderExpanded: Bool) -> [ProjectEntry] {
        olderExpanded ? active + older : active
    }

    init(current: [ProjectEntry], historical: [ProjectEntry], pinned: [String]) {
        let known = Dictionary((current + historical).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let pinnedIDs = Set(pinned)
        let primaryIDs = Set(current.map(\.id))
        active = pinned.compactMap { known[$0] } + current.filter { !pinnedIDs.contains($0.id) }
        older = historical.filter { !pinnedIDs.contains($0.id) && !primaryIDs.contains($0.id) }
    }
}

extension PanelState {
    func sidebarProjectGroups(_ store: SessionStore) -> SidebarProjectGroups {
        SidebarProjectGroups(current: projects(store), historical: olderProjects(store), pinned: store.pinnedProjects)
    }

    var canNavigateSidebarProjects: Bool {
        !needsAttentionOnly && !tasksVisible && reportPage == nil && toolPage == nil && !searchVisible && detailID == nil
    }

    /// ↑↓ move between projects while the project list has keyboard focus.
    func pickAdjacentProject(by offset: Int, _ store: SessionStore) -> Bool {
        guard canNavigateSidebarProjects else { return false }
        let current = pickedEntry(store)?.id
        let ids = sidebarProjectGroups(store).visible(olderExpanded: olderProjectsExpanded).map(\.id)
        guard let target = Self.adjacent(in: ids, from: current, by: offset) else { return false }
        // At either end the key is still taken, so it does not beep.
        if target == current { return true }
        pick(project: target, store)
        return true
    }

    /// The id `offset` rows from `current`, held at the ends; the first when `current` is not listed.
    nonisolated static func adjacent(in ids: [String], from current: String?, by offset: Int) -> String? {
        guard let index = ids.firstIndex(where: { $0 == current }) else { return ids.first }
        return ids[min(max(index + offset, 0), ids.count - 1)]
    }
}

private struct ProjectItem: View {
    let project: ProjectEntry
    let picked: Bool
    let showCount: Bool
    /// In the folded sidebar: the project's initial, its lamp on the corner.
    var compact = false
    /// A quiet pin mark after the name when pinned.
    var pinned = false
    let onPick: () -> Void
    @Environment(\.rowHovered) private var hovered

    /// What wants you most: an answer, a failure, a finished round to read, then work
    /// still running. An idle project has no lamp, its count says the rest.
    private var lamp: LampKind? {
        let states = Set(project.live.map(\.state))
        if states.contains(.waiting) { return .waiting }
        if states.contains(.failed) { return .failed }
        if states.contains(.completed) { return .completed }
        if states.contains(.working) || states.contains(.background) { return .working }
        return nil
    }

    var body: some View {
        Button(action: onPick) {
            Group {
                if compact { initial } else { row }
            }
            // As tall as the pages above it.
            .frame(height: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(BellButtonStyle(radius: BellLayout.rowRadius + 2, hovers: false))
        .help(compact ? project.name : project.id)
        .accessibilityLabel(project.name)
        .accessibilityValue(Copy.header(project.live) ?? "\(project.live.count) 个打开的会话")
        .accessibilityAddTraits(picked ? .isSelected : [])
    }

    /// The first letter on a quiet tile, dimmed like the name when nothing is open.
    private var initial: some View {
        Text(project.name.first.map { String($0).uppercased() } ?? "?")
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(project.live.isEmpty ? .secondary : .primary)
            .frame(width: 22, height: 22)
            .background(BellLayout.controlFill, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(alignment: .topTrailing) {
                // The same lamp as a session row, so its shape (or, with "Differentiate
                // without colour", its symbol) says the state, not only its colour.
                if let lamp {
                    LampView(kind: lamp).scaleEffect(0.8).offset(x: 4, y: -4)
                }
            }
            .frame(maxWidth: .infinity)
    }

    private var row: some View {
        HStack(spacing: 8) {
            SidebarIcon(symbol: "folder")
            Text(project.name)
                .font(.system(size: 13))
                .foregroundStyle(project.live.isEmpty ? .secondary : .primary)
                .lineLimit(1)
                .truncationMode(.middle)
            if pinned { PinMark() }
            Spacer(minLength: 0)
            let counted = showCount && !project.live.isEmpty
            if lamp != nil || counted || hovered {
                HStack(spacing: 8) {
                    if let lamp {
                        LampView(kind: lamp)
                    }
                    if counted {
                        // Hidden, not removed, under the ···, so nothing moves on hover.
                        SidebarCount(count: project.live.count, picked: picked)
                            .opacity(hovered ? 0 : 1)
                    }
                }
                // On hover at least the ···'s room, so it never lies over the name; a row
                // with a count already has it.
                .frame(minWidth: hovered ? Self.menuRoom : 0, alignment: .trailing)
            }
        }
        .padding(.horizontal, 8)
    }

    /// The ··· over the row's end, its trailing padding included, less the row's own.
    private static let menuRoom = BellLayout.inlineControlSize + 4 - 8
}


/// A sidebar item's count: plain text, primary once picked (the row's wash already holds
/// the accent), or a red badge when it asks for you.
private struct SidebarCount: View {
    let count: Int
    let picked: Bool
    var asksForYou = false

    var body: some View {
        Group {
            if asksForYou {
                FilledBadge(count: count, color: Color(nsColor: .systemRed))
            } else {
                Text("\(count)")
                    .font(.rowTime)
                    .foregroundStyle(picked ? .primary : .secondary)
                    .frame(minWidth: 20)
            }
        }
        .accessibilityHidden(true)
    }
}

/// A pinned project's mark after its name: not a control, so the count stays in line
/// with the other rows' counts.
struct PinMark: View {
    var body: some View {
        Image(systemName: "pin.fill")
            .font(.system(size: 9))
            .foregroundStyle(.tertiary)
            .accessibilityLabel("已置顶")
    }
}

/// One set of project commands used by the context menu, optional visible menu and VoiceOver.
struct ProjectPinRow<Content: View>: View {
    let pinned: Bool
    var radius = BellLayout.rowRadius
    let toggle: () -> Void
    let newSession: () -> Void
    /// Nil where the project is no Git repository.
    let newReview: (() -> Void)?
    /// Records an issue as a new task for this project.
    let newIssue: () -> Void
    /// Takes a review report in, then starts a session on it in this project.
    let handleReview: () -> Void
    let reveal: () -> Void
    /// Takes the project off the list; nil while it has open sessions.
    var remove: (() -> Void)? = nil
    var menuLabel: String? = nil
    /// The ··· lies over the row's end, where its count is, instead of keeping room of
    /// its own: a sidebar row is too narrow to give a project's name less.
    var overlaysMenu = false
    @ViewBuilder let content: () -> Content
    @ViewState private var hovering = false

    private var title: String { pinned ? "取消置顶" : "置顶项目" }
    private var symbol: String { pinned ? "pin.fill" : "pin" }

    var body: some View {
        Group {
            if let menuLabel, overlaysMenu {
                content()
                    .environment(\.rowHovered, hovering)
                    .overlay(alignment: .trailing) { moreMenu(menuLabel) }
                    .accessibilityElement(children: .contain)
            } else if let menuLabel {
                HStack(spacing: 0) {
                    content()
                    moreMenu(menuLabel)
                }
                .accessibilityElement(children: .contain)
            } else {
                content()
            }
        }
            .background(Color.primary.opacity(hovering ? BellLayout.hoverOpacity : 0),
                        in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .contextMenu { menu }
            .accessibilityAction(named: Text(title), toggle)
            .accessibilityAction(named: Text("新建会话"), newSession)
            .accessibilityAction(named: Text("记问题"), newIssue)
            .accessibilityAction(named: Text("处理评审意见"), handleReview)
            .accessibilityActions {
                if let newReview { Button("新建代码审查", action: newReview) }
            }
            .accessibilityAction(named: Text("在访达中显示"), reveal)
            .accessibilityActions {
                if let remove { Button("从列表中移除", action: remove) }
            }
    }

    private func moreMenu(_ label: String) -> some View {
        MoreMenu(help: label, label: label) { menu }
            .padding(.trailing, 4)
        // Shown on hover, as a Mac sidebar shows a row's extras; the same
        // commands are in the context menu and VoiceOver's actions.
        .opacity(hovering ? 1 : 0)
        .help(label)
        .accessibilityLabel(label)
    }

    @ViewBuilder private var menu: some View {
        Section("从项目开始") {
            Button("新建会话", systemImage: "plus", action: newSession)
            if let newReview {
                Button("新建代码审查…", systemImage: "text.magnifyingglass", action: newReview)
            }
            Button("记问题…", systemImage: "exclamationmark.bubble", action: newIssue)
            Button("处理评审意见…", systemImage: "text.badge.checkmark", action: handleReview)
        }
        Section("项目") {
            Button(title, systemImage: symbol, action: toggle)
            Button("在访达中显示", systemImage: "folder", action: reveal)
        }
        if let remove {
            Divider()
            // Not undone here: the project's next session puts it back, as the tooltip says.
            Button("从列表中移除", systemImage: "minus.circle", role: .destructive, action: remove)
                .help("从侧栏移除这个项目，不删除任何文件；有新会话时会重新出现")
        }
    }
}

/// Whether the pointer is over a sidebar project's row, whose ··· then covers its count.
private struct RowHoveredKey: EnvironmentKey {
    static let defaultValue = false
}

private extension EnvironmentValues {
    var rowHovered: Bool {
        get { self[RowHoveredKey.self] }
        set { self[RowHoveredKey.self] = newValue }
    }
}

private extension View {
    /// Settings and the sidebar's toggle under the list. With glass the list scrolls on
    /// under them and the system fades its edge, so the last project never ends on a cut
    /// line; before macOS 26 they stack below the list behind a rule.
    @ViewBuilder func sidebarFooter(@ViewBuilder _ footer: () -> some View) -> some View {
        if #available(macOS 26, *) {
            safeAreaBar(edge: .bottom, spacing: 0, content: footer)
                .scrollEdgeEffectStyle(.soft, for: .bottom)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                self
                Divider().padding(.horizontal, 16)
                footer()
            }
        }
    }
}
