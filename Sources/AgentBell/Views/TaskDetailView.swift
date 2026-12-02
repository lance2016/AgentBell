import AppKit
import BellCore
import SwiftUI

/// One task, to pick it back up: its projects, the title with the step that moves it on,
/// when it last changed, then the next step, the workspaces with the way back to them,
/// and one card for the rest: note, memos, milestones, summary, issues and reviews. The title,
/// next step and note are saved only when confirmed (`ConfirmableField`).
struct TaskDetailView: View {
    let task: DevTask
    let store: SessionStore
    let state: PanelState
    let actions: TaskActions
    /// Just made from a session: its title is the session's, likely worth renaming.
    let focusTitle: Bool
    let didFocusTitle: () -> Void
    let onDelete: () -> Void

    @ViewState private var confirmingDelete = false
    @ViewState private var removingWorkspace: TaskWorkspace?
    /// The workspace whose 推送前检查 is being set.
    @ViewState private var settingCheck: String?

    private var tasks: TaskStore { store.tasks }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            heading
            nextStep
            workspaces
            records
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
        .sheet(isPresented: Binding(get: { settingCheck != nil }, set: { if !$0 { settingCheck = nil } })) {
            if let settingCheck {
                ProjectCheckSheet(cwd: settingCheck) { self.settingCheck = nil }
            }
        }
        .onChange(of: focusTitle, initial: true) { _, focus in
            guard focus else { return }
            editTitle()
            didFocusTitle()
        }
    }

    private func draftKey(_ field: TaskDraftKey.Field) -> TaskDraftKey {
        TaskDraftKey(task: task.id, field: field)
    }

    private func editTitle() {
        state.renamingTask = task.id
    }

    private func setStatus(_ status: DevTask.Status) {
        tasks.update(task.id) { current in
            var next = current
            next.status = status
            return next
        }
    }

    // MARK: - Heading

    /// Its projects, then the title with the step that moves it on and ··· at its end (the
    /// list already shows where it stands), then the facts in quiet text.
    private var heading: some View {
        VStack(alignment: .leading, spacing: 6) {
            context
            HStack(alignment: .center, spacing: 12) {
                title
                Spacer(minLength: 8)
                HStack(spacing: 4) {
                    let next = task.status.nextStep
                    Button { setStatus(next.status) } label: { controlLabel(next.title, symbol: next.symbol) }
                        .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius, filled: true))
                        .fixedSize()
                    moreMenu
                }
            }
            facts
        }
    }

    /// Where the task lives, above its title.
    private var context: some View {
        let projects = projectNames
        return Label(projects.isEmpty ? "未关联项目" : projects.joined(separator: "、"), systemImage: "folder")
            .labelStyle(TightLabelStyle())
            .font(.rowDetail)
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }

    /// The label of every button in the heading and the workspace rows.
    private func controlLabel(_ title: String, symbol: String) -> some View {
        Label(title, systemImage: symbol)
            .font(.rowDetail)
            .padding(.horizontal, 8)
            .frame(height: BellLayout.inlineControlSize)
    }

    /// Named and renamed as a session is in its detail: the name with a faint pencil, the
    /// pencil opening `RenameField`.
    @ViewBuilder private var title: some View {
        if state.renamingTask == task.id {
            RenameField(title: task.title, size: .heading, placeholder: "任务名称", help: "改任务的名字",
                        onSave: { name in
                            tasks.update(task.id) { current in
                                var next = current
                                next.title = name
                                return next
                            }
                            state.renamingTask = nil
                        },
                        onCancel: { state.renamingTask = nil })
        } else {
            HStack(alignment: .center, spacing: 6) {
                Text(task.title.isEmpty ? "未命名任务" : task.title)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(task.title.isEmpty ? .secondary : .primary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .accessibilityAddTraits(.isHeader)
                RenameButton(title: task.title, action: editTitle)
            }
        }
    }

    /// Where it stands, which picks another status, then the last change and the coming
    /// milestone. The status is here as well as in the list: a narrow page shows no list.
    private var facts: some View {
        HStack(spacing: 12) {
            statusMenu
            TimelineView(.everyMinute) { context in
                Text("\(context.date.relativeLabel(since: task.updatedAt))更新"
                     + (task.lastChange.map { " · \($0)" } ?? ""))
                    .lineLimit(1)
            }
            .help(task.updatedAt.formatted(.dateTime.year().month().day().hour().minute()))
            if let milestone = task.headlineMilestone(now: Date()) {
                let overdue = milestone.daysLeft(from: Date()) < 0
                Text("\(milestone.name) \(milestone.countdown(from: Date()))")
                    .foregroundStyle(overdue ? Color.bellRed : .secondary)
                    .fixedSize()
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
    }

    /// A pop-up of the three statuses, the current one ticked (HIG: a pop-up button for
    /// mutually exclusive choices).
    private var statusMenu: some View {
        Menu {
            Picker("状态", selection: Binding(get: { task.status }, set: { setStatus($0) })) {
                ForEach(DevTask.Status.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            TaskStatusTag(status: task.status)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
        .help("修改状态")
        .accessibilityLabel("状态：\(task.status.title)")
        .accessibilityHint("修改状态")
    }

    private var projectNames: [String] {
        var names: [String] = []
        for name in task.workspaces.map(\.projectName) where !names.contains(name) { names.append(name) }
        return names
    }

    private var addMilestoneMenu: some View {
        Menu {
            AddMilestoneItems(task: task, tasks: tasks)
        } label: {
            controlLabel("添加", symbol: "plus")
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
        .foregroundStyle(.secondary)
        .fixedSize()
        .help("添加时间节点")
    }

    /// The rare commands; other statuses are in the status pop-up under the title.
    private var moreMenu: some View {
        Menu {
            if let folder = tasks.folder(of: task.id) {
                Button("在访达中显示", systemImage: "folder") { actions.reveal(folder.path) }
                Divider()
            }
            Button("删除任务…", systemImage: "trash", role: .destructive) { confirmingDelete = true }
        } label: {
            Image(systemName: "ellipsis")
                .frame(width: BellLayout.inlineControlSize, height: BellLayout.inlineControlSize)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
        .foregroundStyle(.secondary)
        .fixedSize()
        .help("更多")
        .accessibilityLabel("更多操作")
    }

    // MARK: - Next step

    /// The next step in a tinted box, the one thing on the page that stands out, as tall
    /// as its text.
    private var nextStep: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("下一步")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.bellAccent)
                .accessibilityAddTraits(.isHeader)
            ConfirmableField(key: draftKey(.nextStep), text: task.nextStep, placeholder: "回来后第一件要做的事",
                             font: .system(size: 15), state: state, tasks: tasks)
        }
        .padding(.leading, 14)
        .padding(.trailing, 10)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.bellAccent.opacity(0.06),
                    in: RoundedRectangle(cornerRadius: BellLayout.groupRadius, style: .continuous))
        .overlay(alignment: .leading) {
            Capsule().fill(Color.bellAccent).frame(width: 3).padding(.vertical, 10)
        }
    }

    // MARK: - Records

    /// The note, memos, milestones, summary, issues and reviews as rows of one card: an empty one
    /// is a single line with its hint and its action, a full one opens under its line.
    private var records: some View {
        TaskSection {
            SectionTitle(title: "记录与跟进")
            Spacer(minLength: 0)
        } content: {
            CardDivider()
            TaskRecordRow(title: "说明") {
                ConfirmableField(key: draftKey(.note), text: task.note, placeholder: "背景、链接、注意事项",
                                 font: .system(size: 13), state: state, tasks: tasks)
            } actions: {
                EmptyView()
            } content: {
                EmptyView()
            }
            CardDivider()
            TaskMemosView(task: task, tasks: tasks, state: state)
            CardDivider()
            TaskRecordRow(title: "时间节点") {
                if task.milestones.isEmpty {
                    Text("联调、提测、上线这类日子，快到时提醒你")
                }
            } actions: {
                addMilestoneMenu
            } content: {
                if !task.milestones.isEmpty {
                    TaskMilestonesView(task: task, tasks: tasks)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 10)
                }
            }
            CardDivider()
            TaskSummaryView(task: task, store: store, actions: actions)
            CardDivider()
            TaskIssuesView(task: task, store: store, state: state, actions: actions)
            CardDivider()
            TaskReviewsView(task: task, tasks: tasks, actions: actions, state: state)
        }
    }

    // MARK: - Workspaces

    private var workspaces: some View {
        TaskSection {
            SectionTitle(title: "工作区")
            if !task.workspaces.isEmpty {
                Text("\(task.workspaces.count)").font(.rowDetail.monospacedDigit()).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        } content: {
            if task.workspaces.isEmpty {
                CardDivider()
                Text("还没有关联工作区。在会话详情里点「加入任务」，会带上项目、目录、分支和会话。")
                    .font(.rowDetail)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(12)
            }
            ForEach(task.workspaces) { workspace in
                CardDivider(leading: workspace.id == task.workspaces.first?.id ? 0 : 12)
                workspaceRow(workspace)
            }
        }
    }

    private func workspaceRow(_ workspace: TaskWorkspace) -> some View {
        let live = workspace.sessionID.flatMap { store.tracker.live[$0] }
        return VStack(alignment: .leading, spacing: 10) {
            workspaceSummary(workspace, live: live)
            WorkspaceGitBar(cwd: workspace.cwd, live: live, actions: actions)
        }
        .padding(12)
        .contentShape(Rectangle())
        .contextMenu { workspaceCommands(workspace, live: live) }
        .accessibilityElement(children: .contain)
    }

    /// The path is what you look for here, so it is never cut: when it does not fit
    /// beside the status and button, those move under it.
    private func workspaceSummary(_ workspace: TaskWorkspace, live: Session?) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                workspaceFacts(workspace, live: live, fullPath: true)
                Spacer(minLength: 8)
                sessionStatus(live, hasSession: workspace.sessionID != nil)
                    .fixedSize()
                HStack(spacing: 4) {
                    workspaceButton(workspace, live: live).fixedSize()
                    workspaceMenu(workspace, live: live)
                }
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
    }

    /// Everything else a workspace offers, the same in its ··· menu and its context menu.
    @ViewBuilder private func workspaceCommands(_ workspace: TaskWorkspace, live: Session?) -> some View {
        if let live {
            Button("回到终端", systemImage: "terminal") { actions.activate(live) }
        }
        if let session = workspace.sessionID.flatMap({ state.session($0, in: store) }) {
            // Back from it goes to this task.
            Button("查看会话详情", systemImage: "info.circle") { state.detailID = session.id }
        }
        if let command = workspace.resumeCommand {
            Button("复制恢复命令", systemImage: "doc.on.doc") { copy(command) }
        }
        Button("复制目录路径", systemImage: "doc.on.clipboard") { copy(workspace.cwd) }
        Button("在访达中显示", systemImage: "folder") { actions.reveal(workspace.cwd) }
        Button("推送前检查…", systemImage: "checklist") { settingCheck = workspace.cwd }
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
            Image(systemName: "ellipsis")
                .frame(width: BellLayout.inlineControlSize, height: BellLayout.inlineControlSize)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
        .foregroundStyle(.secondary)
        .fixedSize()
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
            let earlier = task.earlierSessions(in: workspace.cwd)
            if !earlier.isEmpty {
                // The count is the way to them: a click lists them, a pick resumes one.
                Menu {
                    ForEach(earlier, id: \.sessionID) { session in
                        Button(earlierSessionTitle(session)) { actions.resume(session) }
                    }
                } label: {
                    HStack(spacing: 2) {
                        metaLine("之前还有 \(earlier.count) 个会话", symbol: "clock.arrow.circlepath", monospaced: false)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.trailing, 4)
                }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
                .fixedSize()
                .help("选一个在原目录恢复")
            }
        }
    }

    /// A green dot and how long it has run while the session is up; a ring once it is not.
    private func sessionStatus(_ live: Session?, hasSession: Bool) -> some View {
        TimelineView(.everyMinute) { context in
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if live != nil {
                        Circle().fill(Color.greenLamp).frame(width: 8, height: 8).frame(width: 12, height: 12)
                    } else {
                        LampView(kind: .faint)
                    }
                    Text(live != nil ? "会话仍在运行" : hasSession ? "会话已关闭" : "还没有会话")
                        .font(.rowDetail)
                }
                if let live {
                    Text("运行时长：\(Copy.roundLength(context.date.timeIntervalSince(live.startedAt)))")
                        .font(.rowDetail.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder private func workspaceButton(_ workspace: TaskWorkspace, live: Session?) -> some View {
        let style = BellButtonStyle(radius: BellLayout.controlRadius, filled: true)
        if let live {
            Button { actions.activate(live) } label: { controlLabel("回到终端", symbol: "terminal") }
                .buttonStyle(style)
        } else if workspace.sessionID == nil {
            Button { actions.resume(workspace) } label: { controlLabel("新建会话", symbol: "plus") }
                .buttonStyle(style)
                .help("在这个目录开一个新的 Claude Code 会话")
        } else {
            Button { actions.resume(workspace) } label: { controlLabel("在终端恢复", symbol: "arrow.uturn.forward") }
                .buttonStyle(style)
                .help("在原工作区恢复 Claude Code 会话")
        }
    }

    private func metaLine(_ text: String, symbol: String, lines: Int = 1, monospaced: Bool = true) -> some View {
        Label {
            Text(text).lineLimit(lines).truncationMode(.middle)
        } icon: {
            Image(systemName: symbol).font(.system(size: 11)).frame(width: 14)
        }
        .labelStyle(TightLabelStyle())
        .font(.system(size: 12, design: monospaced ? .monospaced : .default))
        .foregroundStyle(.secondary)
    }

    /// Its title while the session is still known, when it was linked, and its branch
    /// when that differs from the latest session's.
    private func earlierSessionTitle(_ session: TaskWorkspace) -> String {
        let time = session.linkedAt.formatted(.dateTime.month().day().hour().minute())
        let title = session.sessionID.flatMap { state.session($0, in: store)?.title }
        let latestBranch = task.workspaces.first { $0.cwd == session.cwd }?.branch
        let branch = session.branch.flatMap { $0 == latestBranch ? nil : $0 }
        return [title, time, branch].compactMap { $0 }.joined(separator: " · ")
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// A section of a task's detail: its title and actions above, its rows in a box below,
/// as System Settings sets its groups.
struct TaskSection<Heading: View, Content: View>: View {
    @ViewBuilder let heading: Heading
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) { heading }
                .frame(height: BellLayout.controlHeight)
                // The buttons' text ends at the box's edge; their hover reaches past it.
                .padding(.leading, 2)
                .padding(.trailing, -6)
                .accessibilityElement(children: .contain)
            VStack(alignment: .leading, spacing: 0) { content }
                // Each box's rows start with a divider, as they once did under a heading in
                // the box; starting 1 pt up lets the box's clip hide that first one.
                .padding(.top, -1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .modifier(SessionGroupSurface())
        }
    }
}

/// One row of 记录与跟进: its name in a column of its own, a hint or a count beside it, its
/// actions at the end, and what it holds under that line.
struct TaskRecordRow<Detail: View, Actions: View, Content: View>: View {
    let title: String
    @ViewBuilder let detail: Detail
    @ViewBuilder let actions: Actions
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 56, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                // A stack even when there is no detail, so the actions stay at the end.
                HStack(spacing: 0) { detail }
                    .font(.rowDetail)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 4) { actions }
                    .fixedSize()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(minHeight: 44)
            content
        }
        .accessibilityElement(children: .contain)
    }
}

/// A section's title.
struct SectionTitle: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 13, weight: .semibold))
            .accessibilityAddTraits(.isHeader)
    }
}
