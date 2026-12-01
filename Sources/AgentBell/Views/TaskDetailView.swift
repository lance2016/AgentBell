import AppKit
import BellCore
import SwiftUI

/// One task, to pick it back up: the next step first, then each workspace with the way
/// back to it, then the rest. Every field edits in place and saves as you type.
struct TaskDetailView: View {
    let task: DevTask
    let store: SessionStore
    let state: PanelState
    let actions: TaskActions
    /// Just made from a session: its title is the session's, likely worth renaming.
    let focusTitle: Bool
    let didFocusTitle: () -> Void
    let onDelete: () -> Void

    @FocusState private var titleFocused: Bool
    @FocusState private var nextStepFocused: Bool
    @FocusState private var noteFocused: Bool
    /// The note's field is shown while empty only after 添加说明, until it loses focus.
    @ViewState private var showsNote = false
    @ViewState private var confirmingDelete = false
    @ViewState private var removingWorkspace: TaskWorkspace?

    private var tasks: TaskStore { store.tasks }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading
            nextStep
            workspaces
            note
            TaskSummaryView(task: task, store: store, actions: actions)
            TaskIssuesView(task: task, store: store, state: state, actions: actions)
            TaskReviewsView(task: task, tasks: tasks, actions: actions, state: state)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .confirmationDialog("删除「\(task.title.isEmpty ? "未命名任务" : task.title)」？", isPresented: $confirmingDelete) {
            Button("删除任务", role: .destructive, action: onDelete)
            Button("取消", role: .cancel) {}
        } message: {
            Text("任务文件夹会移到废纸篓，里面的下一步、说明、问题和关联的会话一起移走。终端里的会话不受影响。")
        }
        .confirmationDialog("从任务中移除这个工作区？",
                            isPresented: Binding(get: { removingWorkspace != nil }, set: { if !$0 { removingWorkspace = nil } }),
                            presenting: removingWorkspace) { workspace in
            Button("移除工作区", role: .destructive) { tasks.unlink(workspace: workspace.cwd, from: task.id) }
            Button("取消", role: .cancel) {}
        } message: { workspace in
            Text("\((workspace.cwd as NSString).abbreviatingWithTildeInPath) 和它的会话记录不再挂在这个任务下。目录和终端里的会话不受影响。")
        }
        .onChange(of: focusTitle, initial: true) { _, focus in
            guard focus else { return }
            // After the field is on screen, or the focus is lost.
            Task { @MainActor in
                titleFocused = true
                didFocusTitle()
            }
        }
    }

    private func binding(_ keyPath: WritableKeyPath<DevTask, String>) -> Binding<String> {
        Binding(
            get: { task[keyPath: keyPath] },
            set: { value in
                tasks.update(task.id) { current in
                    var next = current
                    next[keyPath: keyPath] = value
                    return next
                }
            }
        )
    }

    private var status: Binding<DevTask.Status> {
        Binding(
            get: { task.status },
            set: { value in
                tasks.update(task.id) { current in
                    var next = current
                    next.status = value
                    return next
                }
            }
        )
    }

    // MARK: - Heading

    private var heading: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                TextField("任务标题", text: binding(\.title))
                    .textFieldStyle(.plain)
                    .font(.system(size: 17, weight: .semibold))
                    .focused($titleFocused)
                    .modifier(EditableFieldSurface(focused: titleFocused))
                    .accessibilityLabel("任务标题")
                moreMenu
            }
            HStack(spacing: 8) {
                statusMenu
                AddMilestoneMenu(task: task, tasks: tasks)
                Spacer(minLength: 8)
                TimelineView(.everyMinute) { context in
                    Text("\(context.date.relativeLabel(since: task.updatedAt))更新")
                        .font(.rowDetail)
                        .foregroundStyle(.secondary)
                }
                .help(task.updatedAt.formatted(.dateTime.month().day().hour().minute()))
            }
            TaskMilestonesView(task: task, tasks: tasks)
        }
    }

    /// A pop-up button, which HIG gives to a flat list of mutually exclusive states: it
    /// shows the current one and reads as a value, not as commands (a pull-down `Menu`)
    /// or as switching views (a segmented control, like the session detail's tabs).
    private var statusMenu: some View {
        Picker("状态", selection: status) {
            ForEach(DevTask.Status.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        .pickerStyle(.menu)
        .fixedSize()
        .help("任务状态")
    }

    private var moreMenu: some View {
        Menu {
            if let folder = tasks.folder(of: task.id) {
                Button("在访达中显示", systemImage: "folder") { actions.reveal(folder.path) }
                Divider()
            }
            Button("删除任务…", systemImage: "trash", role: .destructive) { confirmingDelete = true }
        } label: {
            Image(systemName: "ellipsis")
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.bordered)
        .fixedSize()
        .help("更多")
        .accessibilityLabel("更多操作")
    }

    // MARK: - Next step and note

    /// The one line to read when coming back, set off by an accent bar. Not green: green
    /// means done.
    private var nextStep: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("下一步").font(.groupName).accessibilityAddTraits(.isHeader)
            TextField("回来后第一件要做的事", text: binding(\.nextStep), axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 15))
                .lineLimit(1...8)
                .focused($nextStepFocused)
                .modifier(EditableFieldSurface(focused: nextStepFocused))
                .accessibilityLabel("下一步")
        }
        .padding(.leading, 12)
        .overlay(alignment: .leading) {
            Capsule().fill(Color.bellAccent).frame(width: 3)
        }
    }

    /// Folded to one button while empty, so an empty task is not a page of blank fields.
    @ViewBuilder private var note: some View {
        if task.note.isEmpty && !showsNote && !noteFocused {
            Button {
                showsNote = true
                // After the field is on screen, or the focus is lost.
                Task { @MainActor in noteFocused = true }
            } label: {
                Label("添加说明", systemImage: "plus")
                    .font(.rowDetail)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .frame(height: BellLayout.inlineControlSize)
            }
            .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
            .padding(.leading, -6)
            .help("背景、链接、注意事项")
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Text("说明").font(.groupName).accessibilityAddTraits(.isHeader)
                TextField("背景、链接、注意事项", text: binding(\.note), axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .lineLimit(1...12)
                    .focused($noteFocused)
                    .modifier(EditableFieldSurface(focused: noteFocused))
                    .accessibilityLabel("说明")
            }
            .onChange(of: noteFocused) { _, focused in
                if !focused { showsNote = false }
            }
        }
    }

    // MARK: - Workspaces

    private var workspaces: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("工作区").font(.groupName)
                if !task.workspaces.isEmpty {
                    Text("\(task.workspaces.count)").font(.rowDetail.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 40)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            if !task.workspaces.isEmpty { CardDivider() }
            if task.workspaces.isEmpty {
                Text("还没有关联工作区。在会话详情里点「加入任务」，会带上项目、目录、分支和会话。")
                    .font(.rowDetail)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
            }
            ForEach(Array(task.workspaces.enumerated()), id: \.element.id) { index, workspace in
                if index > 0 { CardDivider(leading: 12) }
                workspaceRow(workspace)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(SessionGroupSurface())
    }

    private func workspaceRow(_ workspace: TaskWorkspace) -> some View {
        let live = workspace.sessionID.flatMap { store.tracker.live[$0] }
        // The path is what you look for here, so it is never cut: when it does not fit
        // beside the status and button, those move under it.
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 12) {
                workspaceFacts(workspace, live: live, fullPath: true)
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 8) {
                    sessionStatus(live, hasSession: workspace.sessionID != nil)
                    HStack(spacing: 4) {
                        workspaceButton(workspace, live: live)
                        workspaceMenu(workspace, live: live)
                    }
                }
                .fixedSize()
            }
            VStack(alignment: .leading, spacing: 10) {
                workspaceFacts(workspace, live: live, fullPath: false)
                HStack(spacing: 8) {
                    sessionStatus(live, hasSession: workspace.sessionID != nil)
                    Spacer(minLength: 8)
                    workspaceButton(workspace, live: live).fixedSize()
                    workspaceMenu(workspace, live: live)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .contextMenu { workspaceCommands(workspace, live: live) }
        .accessibilityElement(children: .contain)
    }

    /// Everything else a workspace offers, the same in its ··· menu and its context menu.
    @ViewBuilder private func workspaceCommands(_ workspace: TaskWorkspace, live: Session?) -> some View {
        if let live {
            Button("回到终端", systemImage: "terminal") { actions.activate(live) }
        }
        if let command = workspace.resumeCommand {
            Button("复制恢复命令", systemImage: "doc.on.doc") { copy(command) }
        }
        Button("复制目录路径", systemImage: "doc.on.clipboard") { copy(workspace.cwd) }
        Button("在访达中显示", systemImage: "folder") { actions.reveal(workspace.cwd) }
        let earlier = task.earlierSessions(in: workspace.cwd)
        if !earlier.isEmpty {
            Menu("较早的会话") {
                ForEach(earlier, id: \.sessionID) { session in
                    Button(earlierSessionTitle(session)) { actions.resume(session) }
                }
            }
        }
        Divider()
        Button("移除工作区…", systemImage: "minus.circle", role: .destructive) {
            removingWorkspace = workspace
        }
    }

    /// The way to the context menu's commands for those who never right-click.
    private func workspaceMenu(_ workspace: TaskWorkspace, live: Session?) -> some View {
        Menu { workspaceCommands(workspace, live: live) } label: {
            Image(systemName: "ellipsis").font(.system(size: 13))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .foregroundStyle(.secondary)
        .frame(width: BellLayout.inlineControlSize, height: BellLayout.inlineControlSize)
        .help("更多")
        .accessibilityLabel("更多操作：\(workspace.projectName)")
    }

    /// Project, branch and directory. `fullPath` keeps the path whole so a row that
    /// would cut it does not fit.
    private func workspaceFacts(_ workspace: TaskWorkspace, live: Session?, fullPath: Bool) -> some View {
        // While the session runs, its branch is the one checked out now.
        let branch = live?.project.branch ?? workspace.branch
        let path = (workspace.cwd as NSString).abbreviatingWithTildeInPath
        return VStack(alignment: .leading, spacing: 4) {
            Text(workspace.projectName)
                .font(.sessionTitle)
                .lineLimit(1)
                .truncationMode(.middle)
            if let branch {
                metaLine(branch, symbol: "arrow.triangle.branch")
                    .accessibilityLabel("分支 \(branch)")
            }
            metaLine(path, symbol: "folder", lines: fullPath ? 1 : 3)
                .fixedSize(horizontal: fullPath, vertical: false)
                .help(workspace.cwd)
                .accessibilityLabel("目录 \(workspace.cwd)")
            let earlier = task.earlierSessions(in: workspace.cwd).count
            if earlier > 0 {
                metaLine("之前还有 \(earlier) 个会话", symbol: "clock.arrow.circlepath")
                    .help("在 ··· 里可以恢复较早的会话")
            }
        }
    }

    /// The lamp and word the session list uses, and how long it has run.
    private func sessionStatus(_ live: Session?, hasSession: Bool) -> some View {
        TimelineView(.everyMinute) { context in
            HStack(spacing: 6) {
                LampView(kind: live.map(LampKind.init) ?? .faint)
                Text(live.map { runningText($0, now: context.date) } ?? (hasSession ? "会话已关闭" : "还没有会话"))
                    .font(.rowDetail.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// "空闲 · 已运行 32 分", or "在工作 · 刚开始" in its first minute.
    private func runningText(_ session: Session, now: Date) -> String {
        let elapsed = Copy.elapsed(now.timeIntervalSince(session.startedAt))
        return "\(Copy.statusWord(session)) · " + (elapsed == "刚刚" ? "刚开始" : "已运行 \(elapsed)")
    }

    @ViewBuilder private func workspaceButton(_ workspace: TaskWorkspace, live: Session?) -> some View {
        if let live {
            Button("回到终端", systemImage: "terminal") { actions.activate(live) }
                .buttonStyle(.bordered)
        } else if workspace.sessionID == nil {
            Button("新建会话", systemImage: "plus") { actions.resume(workspace) }
                .buttonStyle(.bordered)
                .help("在这个目录开一个新的 Claude Code 会话")
        } else {
            Button("在终端恢复", systemImage: "arrow.uturn.forward") { actions.resume(workspace) }
                .buttonStyle(.bordered)
                .help("在原工作区恢复 Claude Code 会话")
        }
    }

    private func metaLine(_ text: String, symbol: String, lines: Int = 1) -> some View {
        Label {
            Text(text).lineLimit(lines).truncationMode(.middle)
        } icon: {
            Image(systemName: symbol).font(.system(size: 11)).frame(width: 14)
        }
        .labelStyle(TightLabelStyle())
        .font(.system(size: 12, design: .monospaced))
        .foregroundStyle(.secondary)
    }

    /// When it was linked, and its branch when that differs from the latest session's.
    private func earlierSessionTitle(_ session: TaskWorkspace) -> String {
        let time = session.linkedAt.formatted(.dateTime.month().day().hour().minute())
        let latestBranch = task.workspaces.first { $0.cwd == session.cwd }?.branch
        guard let branch = session.branch, branch != latestBranch else { return time }
        return "\(time) · \(branch)"
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// A plain field that shows it can be edited: a faint fill on hover, the control fill and
/// an accent ring while typing. Drawn outside the text, so the layout does not move.
private struct EditableFieldSurface: ViewModifier {
    let focused: Bool

    @ViewState private var hovered = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: BellLayout.controlRadius, style: .continuous)
        content
            .background {
                shape
                    .fill(focused ? BellLayout.controlFill : Color.primary.opacity(hovered ? BellLayout.hoverOpacity : 0))
                    .overlay {
                        shape.strokeBorder(focused ? BellLayout.focusRing : .clear, lineWidth: 2)
                    }
                    .padding(.horizontal, -6)
                    .padding(.vertical, -3)
                    .allowsHitTesting(false)
            }
            .onHover { hovered = $0 }
    }
}
