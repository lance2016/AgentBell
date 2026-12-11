import AppKit
import BellCore
import BellUI
import SwiftUI

/// 会话: a task's sessions by directory. Each directory shows its latest session with the
/// way back to it and where its branch stands; the sessions before it fold under it,
/// each with what it was for and the way to resume it.
struct TaskSessionsView: View {
    let task: DevTask
    let store: SessionStore
    let state: PanelState
    let actions: TaskActions

    @ViewState private var removingWorkspace: TaskWorkspace?
    /// A session added by mistake, about to come off the task.
    @ViewState private var removingSession: TaskWorkspace?
    /// The workspace whose 推送前检查 is being set.
    @ViewState private var settingCheck: String?
    /// The directories whose earlier sessions are unfolded.
    @ViewState private var unfolded: Set<String> = []
    /// "已复制…" for a moment in the heading, after a copy from a menu.
    @ViewState private var copiedNote: String?

    /// A project first, as the header's 新建会话 offers them; a folder only when none fits.
    private var newSessionMenu: some View {
        let pinned = store.pinnedProjects
        let recent = state.projects(store).map(\.id).filter { !pinned.contains($0) }
        return Menu {
            if !pinned.isEmpty {
                Section("置顶项目") { projectButtons(pinned) }
            }
            if !recent.isEmpty {
                Section("最近项目") { projectButtons(Array(recent.prefix(8))) }
            }
            Button("选择文件夹…", systemImage: "folder") { actions.startSession(task.id, nil) }
        } label: {
            Label("新建会话", systemImage: "plus")
                .font(.rowDetail)
                .padding(.horizontal, 6)
                .frame(height: BellLayout.inlineControlSize)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
        .fixedSize()
        .help("选一个项目开一个 Claude Code 会话，并加入这个任务；列表里没有时再选文件夹")
    }

    private func projectButtons(_ paths: [String]) -> some View {
        ForEach(paths, id: \.self) { path in
            let name = (path as NSString).lastPathComponent
            let duplicated = paths.contains { $0 != path && ($0 as NSString).lastPathComponent == name }
            Button(duplicated ? (path as NSString).abbreviatingWithTildeInPath : name) {
                actions.startSession(task.id, path)
            }
        }
    }

    var body: some View {
        TaskRecordRow(title: "工作区") {
            if let copiedNote {
                Text(copiedNote)
            } else if !task.workspaces.isEmpty {
                Text(summary)
            }
        } actions: {
            // Also once there is a workspace: the next session may be in another repository.
            newSessionMenu
        } content: {
            if task.workspaces.isEmpty {
                Text("新建一个会话，或在会话详情、右键菜单里选择「加入任务」。")
                    .font(.rowDetail)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
            }
            ForEach(task.workspaces) { workspace in
                CardDivider(leading: workspace.id == task.workspaces.first?.id ? 0 : 12)
                workspaceRow(workspace)
            }
        }
        .confirmationDialog("从任务中移除这个工作区？",
                            isPresented: Binding(get: { removingWorkspace != nil }, set: { if !$0 { removingWorkspace = nil } }),
                            presenting: removingWorkspace) { workspace in
            Button("移除工作区", role: .destructive) { store.tasks.unlink(workspace: workspace.cwd, from: task.id) }
            Button("取消", role: .cancel) {}
        } message: { workspace in
            Text("\((workspace.cwd as NSString).abbreviatingWithTildeInPath) 和它的会话记录不再挂在这个任务下。目录和终端里的会话不受影响。")
        }
        .confirmationDialog("从任务中移除这个会话？",
                            isPresented: Binding(get: { removingSession != nil }, set: { if !$0 { removingSession = nil } }),
                            presenting: removingSession) { session in
            Button("移除会话", role: .destructive) {
                if let id = session.sessionID { store.tasks.unlink(session: id, from: task.id) }
            }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("这个会话不再挂在任务下，问题和审查里也不再记它。同一目录的其他会话留着；终端里的会话不受影响。")
        }
        .task(id: copiedNote) {
            guard copiedNote != nil else { return }
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { copiedNote = nil }
        }
        .sheet(isPresented: Binding(get: { settingCheck != nil }, set: { if !$0 { settingCheck = nil } })) {
            if let settingCheck {
                ProjectCheckSheet(cwd: settingCheck) { self.settingCheck = nil }
            }
        }
    }

    private var summary: String {
        let count = task.sessions.count { $0.sessionID != nil }
        let running = task.workspaces.count { live($0) != nil }
        return "\(task.workspaces.count) 个目录，\(count) 个会话" + (running > 0 ? "，\(running) 个在运行" : "")
    }

    private func live(_ workspace: TaskWorkspace) -> Session? {
        workspace.sessionID.flatMap { store.tracker.live[$0] }
    }

    // MARK: - Workspace

    private func workspaceRow(_ workspace: TaskWorkspace) -> some View {
        let live = live(workspace)
        let earlier = task.earlierSessions(in: workspace.cwd)
        return VStack(alignment: .leading, spacing: 10) {
            workspaceFacts(workspace, live: live)
            latestSession(workspace, live: live)
            WorkspaceGitBar(cwd: workspace.workDirectory, live: live, actions: actions,
                            handOff: { actions.resolveConflicts(task.id, workspace.workDirectory) })
            if !earlier.isEmpty { earlierSessions(earlier, in: workspace.cwd) }
        }
        .padding(12)
        .contentShape(Rectangle())
        .contextMenu { workspaceCommands(workspace, live: live) }
        .accessibilityElement(children: .contain)
    }

    /// Project, branch and the folder the work is in, with ··· at the end. A worktree says
    /// so, with the folder the session was started in under it. The path is what you look
    /// for here, so it wraps rather than being cut; 在终端打开 goes straight there.
    private func workspaceFacts(_ workspace: TaskWorkspace, live: Session?) -> some View {
        let branch = branch(of: workspace)
        let elsewhere = workspace.workDirectory != workspace.cwd
        // Another session sharing the checkout may have switched it since. A folder picked
        // by hand is not the session's, so its branch says nothing about it.
        let movedTo = workspace.pinnedCheckout != nil ? nil
            : live.flatMap { $0.project.branch == branch ? nil : $0.project.branch ?? "游离 HEAD" }
        let path = (workspace.workDirectory as NSString).abbreviatingWithTildeInPath
        return HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 10) {
                    Text(workspace.projectName)
                        .font(.sessionTitle)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let branch { BranchTag(branch: branch) }
                    if elsewhere { PurposeTag(text: "worktree") }
                }
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    metaLine(path, symbol: "folder")
                        .help(workspace.workDirectory)
                        .accessibilityLabel("目录 \(workspace.workDirectory)")
                    Spacer(minLength: 8)
                    Button { actions.openTerminal(workspace.workDirectory) } label: {
                        controlLabel("在终端打开", symbol: "apple.terminal")
                    }
                    .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
                    .fixedSize()
                    .help("在 \(path) 开一个新的终端窗口")
                }
                if elsewhere {
                    Text("会话从 \((workspace.cwd as NSString).abbreviatingWithTildeInPath) 启动"
                         + (workspace.pinnedCheckout != nil ? "，工作目录是手动指定的" : ""))
                        .font(.rowMeta)
                        .foregroundStyle(.secondary)
                        .padding(.leading, 18)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let movedTo, let branch {
                    Label("目录现在检出的是 \(movedTo)", systemImage: "exclamationmark.triangle")
                        .labelStyle(TightLabelStyle())
                        .font(.rowMeta)
                        .foregroundStyle(Color.amberText)
                        .fixedSize(horizontal: false, vertical: true)
                        .help("会话最后在 \(branch) 上工作。回到会话时会提示切回。")
                }
            }
            Spacer(minLength: 8)
            workspaceMenu(workspace, live: live)
        }
    }

    /// The session the directory was last worked in: a green dot and how long it has run
    /// while it is up, what it was for, and the way back to it.
    private func latestSession(_ workspace: TaskWorkspace, live: Session?) -> some View {
        HStack(alignment: .center, spacing: 10) {
            if live != nil {
                Circle().fill(Color.greenLamp).frame(width: 8, height: 8).frame(width: 12, height: 12)
            } else {
                LampView(kind: .faint)
            }
            VStack(alignment: .leading, spacing: 2) {
                sessionTitle(workspace)
                TimelineView(.everyMinute) { context in
                    Text(sessionCaption(workspace, live: live, now: context.date))
                        .font(.rowMeta.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            workspaceButton(workspace, live: live)
        }
    }

    private func sessionCaption(_ workspace: TaskWorkspace, live: Session?, now: Date) -> String {
        if let live { return "运行中，已经 \(Copy.roundLength(now.timeIntervalSince(live.startedAt)))" }
        if workspace.sessionID == nil { return "还没有会话" }
        return "已关闭，" + workspace.linkedAt.formatted(.dateTime.month().day().hour().minute()) + " 加入"
    }

    /// The session's title while it is still known, and what it was for.
    @ViewBuilder private func sessionTitle(_ session: TaskWorkspace) -> some View {
        let title = session.sessionID.flatMap { state.session($0, in: store)?.title }
        let purpose = session.sessionID.flatMap { task.purpose(ofSession: $0) }
        HStack(spacing: 6) {
            Text(title ?? (session.sessionID == nil ? "只关联了目录" : "会话"))
                .font(.rowTitle)
                .lineLimit(1)
            if let purpose { PurposeTag(text: purpose) }
        }
    }

    /// The sessions before the latest, newest first, folded under a line that counts them.
    private func earlierSessions(_ earlier: [TaskWorkspace], in cwd: String) -> some View {
        let open = unfolded.contains(cwd)
        return VStack(alignment: .leading, spacing: 6) {
            Button {
                if open { unfolded.remove(cwd) } else { unfolded.insert(cwd) }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .rotationEffect(.degrees(open ? 90 : 0))
                    Text("较早的 \(earlier.count) 个会话")
                }
                .font(.rowDetail)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
                .frame(height: BellLayout.inlineControlSize)
            }
            .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
            .fixedSize()
            .accessibilityValue(open ? "已展开" : "已折叠")
            if open {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(earlier, id: \.sessionID) { earlierRow($0) }
                }
                .padding(.leading, 12)
                .overlay(alignment: .leading) {
                    Rectangle().fill(BellLayout.hairline).frame(width: 1)
                }
                .padding(.leading, 6)
            }
        }
    }

    private func earlierRow(_ session: TaskWorkspace) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                sessionTitle(session)
                Text(earlierCaption(session))
                    .font(.rowMeta)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            Button { actions.resume(session) } label: { controlLabel("在终端恢复", symbol: "arrow.uturn.forward") }
                .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
                .fixedSize()
                .help("在原目录恢复这个会话")
            moreMenu(label: "更多操作：较早的会话") { earlierCommands(session) }
        }
        .contentShape(Rectangle())
        .contextMenu { earlierCommands(session) }
    }

    @ViewBuilder private func earlierCommands(_ session: TaskWorkspace) -> some View {
        if let command = session.resumeCommand {
            Button("复制恢复命令", systemImage: "doc.on.doc") { copy(command, note: "已复制恢复命令") }
        }
        Divider()
        Button("从任务中移除这个会话…", systemImage: "minus.circle", role: .destructive) {
            removingSession = session
        }
    }

    /// When it was linked, and its branch when that differs from the latest session's.
    private func earlierCaption(_ session: TaskWorkspace) -> String {
        let time = session.linkedAt.formatted(.dateTime.month().day().hour().minute()) + " 加入"
        let latestBranch = task.workspaces.first { $0.cwd == session.cwd }.flatMap(branch(of:))
        let branch = branch(of: session).flatMap { $0 == latestBranch ? nil : "分支 \($0)" }
        return [time, branch].compactMap { $0 }.joined(separator: "，")
    }

    /// The branch the session last worked on, read from its transcript; the branch it was
    /// linked on when that is gone, and for a directory with no session.
    private func branch(of workspace: TaskWorkspace) -> String? {
        // Picked by hand: the session's own stamps are about another folder.
        if workspace.pinnedCheckout != nil, let branch = ProjectInfo.lookup(cwd: workspace.workDirectory).branch {
            return branch
        }
        return workspace.sessionID.flatMap { store.workBranch(of: $0, cwd: workspace.cwd) } ?? workspace.branch
    }

    // MARK: - Commands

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
            Button("复制恢复命令", systemImage: "doc.on.doc") { copy(command, note: "已复制恢复命令") }
        }
        Button("在终端打开", systemImage: "apple.terminal") { actions.openTerminal(workspace.workDirectory) }
        Button("复制目录路径", systemImage: "doc.on.clipboard") { copy(workspace.workDirectory, note: "已复制目录路径") }
        Button("在访达中显示", systemImage: "folder") { actions.reveal(workspace.workDirectory) }
        Button("指定工作目录…", systemImage: "arrow.triangle.branch") { actions.pickCheckout(task.id, workspace) }
            .help("会话在别的 worktree 里改代码，这里却没认出来时，手动选它")
        if workspace.pinnedCheckout != nil {
            Button("改回跟随会话", systemImage: "arrow.uturn.backward") {
                store.tasks.pin(nil, for: workspace, in: task.id)
            }
        }
        Button("推送前检查…", systemImage: "checklist") { settingCheck = workspace.workDirectory }
        Divider()
        // With one session, removing it and removing the directory are the same.
        if workspace.sessionID != nil, !task.earlierSessions(in: workspace.cwd).isEmpty {
            Button("从任务中移除最近的会话…", systemImage: "minus.circle", role: .destructive) {
                removingSession = workspace
            }
        }
        Button("移除工作区…", systemImage: "minus.circle", role: .destructive) {
            removingWorkspace = workspace
        }
    }

    /// The way to the context menu's commands for those who never right-click.
    private func workspaceMenu(_ workspace: TaskWorkspace, live: Session?) -> some View {
        moreMenu(label: "更多操作：\(workspace.projectName)") { workspaceCommands(workspace, live: live) }
    }

    private func moreMenu(label: String, @ViewBuilder _ commands: () -> some View) -> some View {
        MoreMenu(label: label, items: commands)
    }

    /// Quiet: the one prominent button on the page is in the focus above.
    @ViewBuilder private func workspaceButton(_ workspace: TaskWorkspace, live: Session?) -> some View {
        let style = BellButtonStyle(radius: BellLayout.controlRadius, filled: true)
        Group {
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
        .fixedSize()
    }

    private func controlLabel(_ title: String, symbol: String) -> some View {
        Label(title, systemImage: symbol)
            .font(.rowDetail)
            .padding(.horizontal, 8)
            .frame(height: BellLayout.inlineControlSize)
    }

    private func metaLine(_ text: String, symbol: String) -> some View {
        Label {
            Text(text).lineLimit(3).truncationMode(.middle)
        } icon: {
            Image(systemName: symbol).font(.system(size: 11)).frame(width: 14)
        }
        .labelStyle(TightLabelStyle())
        .font(.system(size: 12, design: .monospaced))
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func copy(_ text: String, note: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copiedNote = note
        AccessibilityNotification.Announcement(note).post()
    }
}

/// What a session was for, beside its title: quiet text on a faint fill.
struct PurposeTag: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .frame(height: 18)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
    }
}
