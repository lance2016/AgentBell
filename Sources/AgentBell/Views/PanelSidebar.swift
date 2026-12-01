import BellCore
import SwiftUI

extension PanelView {
    /// The pages, the cross-project inbox first, and the project list above the settings
    /// button. Search is in the content header. Folded, each item is its icon alone, a
    /// project its initial, and the name shows on hover.
    var sidebar: some View {
        let compact = sidebarCollapsed
        let projects = state.projects(store)
        let attentionPicked = state.needsAttentionOnly && !state.showsResults
        // A session's detail opened from a task still belongs to the tasks page.
        let tasksPicked = state.tasksVisible
        let reportPicked = state.detailID == nil ? state.reportPage : nil
        let picked = attentionPicked || tasksPicked || reportPicked != nil || (state.showsResults && state.detailID == nil)
            ? nil : state.detailSession(store)?.project.root ?? state.pickedEntry(store)?.id

        return VStack(alignment: .leading, spacing: 0) {
            if inWindow {
                Color.clear.frame(height: BellLayout.headerHeight(inWindow: true))
            }
            VStack(spacing: 2) {
                sidebarAttention(picked: attentionPicked)
                sidebarTasks(picked: tasksPicked)
                sidebarReport(.reviews, picked: reportPicked == .reviews)
                sidebarReport(.weekly, picked: reportPicked == .weekly)
            }
            .padding(.horizontal, 10)
            .padding(.top, inWindow ? 0 : 12)
            // The pages above, the projects below under their own heading, closer to
            // its items than to the pages. Folded, a rule stands in for the heading.
            if compact {
                Divider()
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
            } else {
                Text("项目")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 18)
                    .padding(.top, 16)
                    .padding(.bottom, 4)
                    .accessibilityAddTraits(.isHeader)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(projects) { project in
                            let isPicked = project.id == picked
                            let pinned = store.pinnedProjects.contains(project.id)
                            ProjectPinRow(name: project.name, pinned: pinned,
                                          radius: BellLayout.rowRadius + 2, showsPin: !compact,
                                          toggle: { store.toggleProjectPin(project.id) },
                                          newSession: { actions.launchInProject(project.id) },
                                          newReview: reviewAction(for: project.id),
                                          newIssue: { state.captureIssue(project: project.id) },
                                          handleReview: { state.captureIssue(project: project.id, review: true) },
                                          reveal: { actions.revealProject(project.id) },
                                          remove: project.live.isEmpty ? { store.forgetProject(project.id) } : nil) { hovering in
                                ProjectItem(project: project, picked: isPicked, showCount: true, compact: compact,
                                            pinned: pinned, hovering: hovering) {
                                    state.pick(project: project.id, store)
                                }
                            }
                            .background(isPicked ? BellLayout.selectionFill : .clear,
                                        in: RoundedRectangle(cornerRadius: BellLayout.rowRadius + 2, style: .continuous))
                            .id(project.id)
                        }
                        olderProjects(picked: picked)
                    }
                    .padding(.horizontal, 10)
                }
                .onAppear {
                    if let picked { proxy.scrollTo(picked) }
                }
                .onChange(of: picked) { _, id in
                    if let id { proxy.scrollTo(id) }
                }
                .onChange(of: store.pinnedProjects) { previous, current in
                    if let id = current.first, !previous.contains(id) { proxy.scrollTo(id, anchor: .top) }
                }
            }
            .accessibilityLabel("项目")
            Divider().padding(.horizontal, 16)
            Group {
                if compact {
                    VStack(spacing: 4) {
                        toolButton("设置", symbol: "gearshape", note: "打开设置（⌘,）", action: actions.openSettings)
                        sidebarToggle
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

    /// Folds the sidebar to its icons and back, as ⌃⌘S does in Finder and Mail.
    private var sidebarToggle: some View {
        let title = sidebarCollapsed ? "展开侧边栏" : "收起侧边栏"
        return toolButton(title, symbol: "sidebar.left", note: "\(title)（⌃⌘S）") {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { sidebarCollapsed.toggle() }
        }
        .keyboardShortcut("s", modifiers: [.control, .command])
    }

    /// Projects with only older sessions, folded under the rest; open while one is picked.
    @ViewBuilder private func olderProjects(picked: String?) -> some View {
        let older = state.olderProjects(store)
        if !older.isEmpty {
            let expanded = state.olderProjectsExpanded || older.contains { $0.id == picked }
            let compact = sidebarCollapsed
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
            .accessibilityValue(expanded ? "已展开" : "已折叠")
            if expanded {
                ForEach(older) { project in
                    ProjectItem(project: project, picked: project.id == picked, showCount: false, compact: compact,
                                hovers: true) {
                        state.pick(project: project.id, store)
                    }
                    .background(project.id == picked ? BellLayout.selectionFill : .clear,
                                in: RoundedRectangle(cornerRadius: BellLayout.rowRadius + 2, style: .continuous))
                    .contextMenu {
                        Button("新建会话", systemImage: "plus") { actions.launchInProject(project.id) }
                        Button("在访达中显示", systemImage: "folder") { actions.revealProject(project.id) }
                        Divider()
                        Button("从列表中移除", systemImage: "minus.circle", role: .destructive) {
                            store.forgetProject(project.id)
                        }
                    }
                    .id(project.id)
                }
            }
        }
    }

    private func sidebarAttention(picked: Bool) -> some View {
        let count = state.attentionSessions(store).count
        return sidebarPage("待处理", symbol: "tray", count: count, picked: picked,
                           asksForYou: true, note: "查看所有项目中待确认或出错的会话") {
            state.showAttention(true, store)
        }
        .accessibilityValue("\(count) 个待处理会话")
    }

    /// Nothing to ask about without tasks, weekly reports or reviews.
    var hasRecords: Bool {
        !store.tasks.tasks.isEmpty || !weekly.records.isEmpty || !reviews.records.isEmpty
    }

    /// The count is what is not done yet.
    private func sidebarTasks(picked: Bool) -> some View {
        let count = store.tasks.tasks.count { $0.status != .done }
        return sidebarPage("开发任务", symbol: "checklist", count: count, picked: picked,
                           note: "记下做到哪、在哪个分支和会话，回来时一键恢复") {
            state.showTasks(true)
        }
        .accessibilityValue("\(count) 个未完成任务")
    }

    /// The count is what still runs; a failed one waits on the page, not as a badge.
    private func sidebarReport(_ page: ReportPage, picked: Bool) -> some View {
        let count = runningCount(page)
        return sidebarPage(page.title, symbol: page.symbol, count: count, picked: picked, note: page.note) {
            state.showReportPage(page)
        }
        .accessibilityValue("\(count) 个进行中")
    }

    /// 新建审查 in a project's menu, only where there is a Git repository to review.
    func reviewAction(for project: String) -> (() -> Void)? {
        guard ReviewPreference.canReview(project) else { return nil }
        return { actions.newReview(project) }
    }

    /// A page above the projects, such as 待处理: picked like a project, with a count.
    /// A count that asks for you is a red badge, as System Settings marks an update.
    private func sidebarPage(_ title: String, symbol: String, count: Int, picked: Bool,
                             asksForYou: Bool = false, note: String, action: @escaping () -> Void) -> some View {
        let compact = sidebarCollapsed
        return Button(action: action) {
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
            .frame(height: 34)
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
        VStack(spacing: 10) {
            if !project.live.isEmpty {
                sessionCards(project.live, now: now)
            }
            closedCard(project, now: now)
        }
        .frame(maxWidth: .infinity)
    }
}

private struct ProjectItem: View {
    let project: ProjectEntry
    let picked: Bool
    let showCount: Bool
    /// In the folded sidebar: the project's initial, its lamp on the corner.
    var compact = false
    /// On where no surrounding row draws the hover, as under 更早的项目.
    var hovers = false
    /// The pin after the name: a quiet mark when pinned, the pin button's place on hover.
    var pinned = false
    var hovering = false
    let onPick: () -> Void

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
            .frame(height: 34)
            .contentShape(Rectangle())
        }
        .buttonStyle(BellButtonStyle(radius: BellLayout.rowRadius + 2, hovers: hovers))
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
                if let lamp {
                    Circle().fill(lamp.color).frame(width: 7, height: 7).offset(x: 2, y: -2)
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
            PinSlot(pinned: pinned, hovering: hovering)
            Spacer(minLength: 0)
            if let lamp {
                LampView(kind: lamp)
            }
            if showCount && !project.live.isEmpty {
                SidebarCount(count: project.live.count, picked: picked)
            }
        }
        .padding(.horizontal, 8)
    }
}


/// A sidebar item's count: plain text, in the accent once picked, or a red badge when it
/// asks for you.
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
                    .foregroundStyle(picked ? Color.bellAccent : .secondary)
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

/// Where the pin sits after a project's name: `PinMark` while pinned, and on hover the
/// clear room `ProjectPinRow` lays its pin button over, so mark and button share a place.
struct PinSlot: View {
    let pinned: Bool
    let hovering: Bool

    var body: some View {
        if hovering {
            Color.clear
                .frame(width: BellLayout.inlineControlSize, height: BellLayout.inlineControlSize)
                .anchorPreference(key: PinSlotKey.self, value: .bounds) { $0 }
        } else if pinned {
            PinMark()
        }
    }
}

struct PinSlotKey: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
    }
}

/// On hover the pin button appears after the name, over the row's `PinSlot`, where a
/// pinned row shows its mark; the count keeps the row's end. Every project action is also
/// in the context menu. The row draws the hover itself so the fill runs under the pin too.
/// The pin is laid over the row's own button, so its pressed fill runs under the pin as well.
struct ProjectPinRow<Content: View>: View {
    let name: String
    let pinned: Bool
    var radius = BellLayout.rowRadius
    /// Off in the folded sidebar, too narrow for it; the context menu still pins.
    var showsPin = true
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
    /// Whether the pointer is in the row; the label puts a `PinSlot` after the name.
    @ViewBuilder let content: (_ hovering: Bool) -> Content
    @ViewState private var hovering = false

    private var title: String { pinned ? "取消置顶" : "置顶项目" }
    private var symbol: String { pinned ? "pin.fill" : "pin" }

    var body: some View {
        content(hovering)
            .overlayPreferenceValue(PinSlotKey.self) { slot in
                GeometryReader { proxy in
                    if showsPin, hovering, let slot {
                        let frame = proxy[slot]
                        pin.position(x: frame.midX, y: frame.midY)
                    }
                }
            }
            .background(Color.primary.opacity(hovering ? BellLayout.hoverOpacity : 0),
                        in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .contextMenu { menu }
            .accessibilityAction(named: Text(title), toggle)
            .accessibilityAction(named: Text("新建会话"), newSession)
            .accessibilityAction(named: Text("记一条问题"), newIssue)
            .accessibilityAction(named: Text("处理评审意见"), handleReview)
            .accessibilityActions {
                if let newReview { Button("新建审查", action: newReview) }
            }
            .accessibilityAction(named: Text("在访达中显示"), reveal)
            .accessibilityActions {
                if let remove { Button("从列表中移除", action: remove) }
            }
    }

    private var pin: some View {
        Button(action: toggle) {
            Image(systemName: symbol)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(width: BellLayout.inlineControlSize, height: BellLayout.inlineControlSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
        .accessibilityLabel("\(title)：\(name)")
        .help(title)
    }

    @ViewBuilder private var menu: some View {
        Button("新建会话", systemImage: "plus", action: newSession)
        if let newReview {
            Button("新建审查", systemImage: "text.magnifyingglass", action: newReview)
        }
        Button("记一条问题…", systemImage: "exclamationmark.bubble", action: newIssue)
        Button("处理评审意见…", systemImage: "text.badge.checkmark", action: handleReview)
        Button(title, systemImage: symbol, action: toggle)
        Button("在访达中显示", systemImage: "folder", action: reveal)
        if let remove {
            Divider()
            Button("从列表中移除", systemImage: "minus.circle", role: .destructive, action: remove)
        }
    }
}
