import BellCore
import BellUI
import SwiftUI

/// What a task page and the session menus can do with tasks.
struct TaskActions {
    /// A new task named after the session, with its workspace linked.
    let newTask: (Session) -> Void
    let link: (Session, UUID) -> Void
    /// Takes a session that was added by mistake off the task, once confirmed.
    let unlink: (Session, UUID) -> Void
    /// A new session in a task with no workspace yet: in a project (a checkout of it is
    /// picked when it has several), or nil for a folder picked for it.
    let startSession: (UUID, String?) -> Void
    let open: (UUID) -> Void
    /// Back to a workspace's session while it still runs.
    let activate: (Session) -> Void
    let resume: (TaskWorkspace) -> Void
    /// A new session in the task's workspace to deal with these issues.
    let startIssues: (UUID, [Int]) -> Void
    /// A new session in the task's workspace to work through a review report.
    let startReview: (UUID, Int) -> Void
    /// A summary of the session's task, made from the session when it is in none.
    let summarize: (Session) -> Void
    /// The session that wrote a summary, resumed in a terminal.
    let continueSummary: (SummaryRun) -> Void
    /// A repository's summary in a window of its own, to read and edit beside a terminal.
    let openSummary: (DeliveryKey) -> Void
    let reveal: (String) -> Void
    /// A new terminal window in the folder, with a plain shell.
    let openTerminal: (String) -> Void
    /// A rebase stopped on clashes in the folder, handed to Claude: the session working
    /// there gets the request to paste, else a new session starts with it. The task, when
    /// given, takes in a new session.
    let resolveConflicts: (UUID?, String) -> Void
    /// 指定工作目录: one of the project's checkouts, picked by hand.
    let pickCheckout: (UUID, TaskWorkspace) -> Void
}

/// 开发任务: the tasks on the left, the picked one on the right. Too narrow for that, it
/// is the list, and a task's detail in its place once one is picked.
struct TasksPage: View {
    let store: SessionStore
    let state: PanelState
    let actions: TaskActions

    @FocusState private var addFocused: Bool
    @FocusState private var searchFocused: Bool
    @FocusState private var listFocused: Bool
    @Environment(\.presentOpenPanel) private var presentOpenPanel
    /// The list's width, dragged at the divider and kept across launches.
    @AppStorage("tasks.listWidth") private var listWidth: Double = TaskSplitLayout.defaultWidth
    /// The width when the drag began; nil while not dragging.
    @ViewState private var dragStartWidth: Double?
    @ViewState private var hoveringDivider = false
    /// Whether this page pushed the resize cursor and still owes its pop.
    @ViewState private var dividerCursorPushed = false
    private var statusFilter: DevTask.Status? {
        get { state.taskStatusFilter }
        nonmutating set { state.taskStatusFilter = newValue }
    }
    private var projectFilter: String? {
        get { state.taskProjectFilter }
        nonmutating set { state.taskProjectFilter = newValue }
    }
    /// The task whose 删除任务… was picked in the list's context menu.
    @ViewState private var deleting: DevTask?

    private static let twoColumnWidth: CGFloat = 640
    private static let noProject = ""

    private var tasks: TaskStore { store.tasks }

    /// Searched and narrowed to the project, before the status tab: what the tabs count.
    private var matching: [DevTask] {
        tasks.tasks.filter { task in
            guard task.matches(state.taskQuery) else { return false }
            guard let projectFilter else { return true }
            return projectFilter == Self.noProject
                ? task.workspaces.isEmpty
                : task.workspaces.contains { $0.projectName == projectFilter }
        }
    }

    private var shown: [DevTask] {
        DevTask.listOrder(matching.filter { statusFilter == nil || $0.status == statusFilter })
    }

    var body: some View {
        VStack(spacing: 0) {
            if let failure = tasks.saveFailure { saveFailureBar(failure) }
            columns
        }
    }

    /// A write to the task folders that failed, said where the tasks are, with the way to
    /// try again: until then the edits are only in memory.
    private func saveFailureBar(_ failure: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            InlineError(failure)
            Spacer(minLength: 8)
            Button("重试") { tasks.retrySave() }
                .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.bellRed.opacity(0.08))
    }

    private var columns: some View {
        GeometryReader { geometry in
            let narrow = geometry.size.width < Self.twoColumnWidth
            Group {
                if !narrow {
                    HStack(spacing: 0) {
                        list(splitWidth: geometry.size.width)
                            .frame(width: clampedListWidth(listWidth, total: geometry.size.width))
                        divider(total: geometry.size.width)
                        if let capture = state.issueCapture {
                            capturePane(capture)
                        } else {
                            detailColumn(picked(in: shown), back: false)
                        }
                    }
                } else if let capture = state.issueCapture {
                    capturePane(capture)
                } else if let id = state.visibleTask(in: shown.map(\.id), narrow: true), let task = tasks.task(id) {
                    detailColumn(task, back: true)
                } else {
                    list(splitWidth: nil)
                }
            }
            .onChange(of: narrow, initial: true) { _, narrow in state.tasksNarrow = narrow }
            .onChange(of: shown.map(\.id)) { _, ids in
                if let taskID = state.taskID, !ids.contains(taskID) {
                    // Keep the remembered row, but don't reopen it on a later resize or search.
                    state.showsNarrowTaskDetail = false
                }
            }
        }
    }

    private func clampedListWidth(_ width: Double, total: CGFloat) -> CGFloat {
        CGFloat(TaskSplitLayout.clamped(width, total: Double(total)))
    }

    /// A hairline with a wider grip around it: drag to resize the list, double-click to
    /// put it back.
    private func divider(total: CGFloat) -> some View {
        Rectangle()
            .fill(BellLayout.hairline.opacity(0.6))
            .frame(width: 1)
            .overlay {
                Color.clear
                    .frame(width: 9)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        hoveringDivider = inside
                        updateDividerCursor()
                    }
                    .onDisappear {
                        hoveringDivider = false
                        dragStartWidth = nil
                        updateDividerCursor()
                    }
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { drag in
                                let start = dragStartWidth ?? Double(clampedListWidth(listWidth, total: total))
                                dragStartWidth = start
                                listWidth = Double(clampedListWidth(start + drag.translation.width, total: total))
                            }
                            .onEnded { _ in
                                dragStartWidth = nil
                                updateDividerCursor()
                            }
                    )
                    .onTapGesture(count: 2) { listWidth = TaskSplitLayout.defaultWidth }
                    .help("拖动调整列表宽度，双击恢复")
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("任务列表分隔线")
            .accessibilityValue("\(Int(clampedListWidth(listWidth, total: total))) 点")
            .accessibilityHint("向上或向下调整列表宽度，也可从任务列表的布局菜单中调整")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: resizeList(by: TaskSplitLayout.step, total: total)
                case .decrement: resizeList(by: -TaskSplitLayout.step, total: total)
                @unknown default: break
                }
            }
    }

    private func resizeList(by offset: Double, total: CGFloat) {
        listWidth = TaskSplitLayout.adjusted(listWidth, by: offset, total: Double(total))
    }

    /// The resize cursor while over the grip or dragging it: pushed once and popped once,
    /// however the hover and the drag interleave.
    private func updateDividerCursor() {
        let wanted = hoveringDivider || dragStartWidth != nil
        guard wanted != dividerCursorPushed else { return }
        if wanted { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
        dividerCursorPushed = wanted
    }

    private func taskLayoutMenu(total: CGFloat) -> some View {
        Menu {
            Button("加宽任务列表") { resizeList(by: TaskSplitLayout.step, total: total) }
                .disabled(TaskSplitLayout.adjusted(listWidth, by: TaskSplitLayout.step, total: Double(total)) ==
                          Double(clampedListWidth(listWidth, total: total)))
            Button("缩窄任务列表") { resizeList(by: -TaskSplitLayout.step, total: total) }
                .disabled(TaskSplitLayout.adjusted(listWidth, by: -TaskSplitLayout.step, total: Double(total)) ==
                          Double(clampedListWidth(listWidth, total: total)))
            Divider()
            Button("恢复默认列宽") { listWidth = TaskSplitLayout.defaultWidth }
        } label: {
            Image(systemName: "rectangle.split.2x1")
        }
        // Drawn as the project filter beside it.
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .frame(width: BellLayout.controlHeight, height: BellLayout.controlHeight)
        .foregroundStyle(.secondary)
        .accessibilityLabel("任务列表布局")
        .help("调整任务列表宽度")
    }

    /// Beside the list: the task picked, or the first one when the search hides it.
    private func picked(in shown: [DevTask]) -> DevTask? {
        state.visibleTask(in: shown.map(\.id), narrow: false).flatMap { id in shown.first { $0.id == id } }
    }

    // MARK: - List

    private func list(splitWidth: CGFloat?) -> some View {
        let matching = matching
        let shown = DevTask.listOrder(matching.filter { statusFilter == nil || $0.status == statusFilter })
        let ids = shown.map(\.id)
        let narrow = splitWidth == nil
        let picked = narrow ? state.taskID : picked(in: shown)?.id
        return VStack(spacing: 8) {
            HStack(spacing: 6) {
                searchField(hasResults: !ids.isEmpty)
                if let splitWidth { taskLayoutMenu(total: splitWidth) }
                projectMenu
            }
            statusTabs(matching)
            if state.addingTask { addField }
            ScrollViewReader { proxy in
                ScrollView {
                    TimelineView(.everyMinute) { context in
                        // One card, rows parted by hairlines, as the session list.
                        if !shown.isEmpty {
                            LazyVStack(spacing: 0) {
                                ForEach(shown) { task in
                                    if task.id != shown.first?.id {
                                        CardDivider(leading: BellLayout.rowInset + 10)
                                    }
                                    TaskRow(task: task, query: state.taskQuery, picked: task.id == picked,
                                            now: context.date,
                                            mrRefreshFailed: store.mergeRequests.refreshFailed(for: task.id)) {
                                        state.closeIssueCapture()
                                        state.selectTask(task.id)
                                        // Beside the detail, ↑ ↓ then go on from the row clicked.
                                        if !narrow { listFocused = true }
                                    }
                                    .modifier(ListRowFocus(focused: listFocused && task.id == picked, radius: BellLayout.rowRadius + 2))
                                    .padding(.horizontal, BellLayout.rowInset)
                                    .contextMenu { rowCommands(task) }
                                }
                            }
                            .scrollTargetLayout()
                            .padding(.vertical, BellLayout.rowInset)
                            .modifier(SessionGroupSurface())
                            .padding(.bottom, 12)
                        }
                    }
                    if shown.isEmpty { emptyList }
                }
                .scrollPosition(id: Bindable(state).firstVisibleTask, anchor: .top)
                .background(alignment: .topLeading) {
                    ListKeyboardTarget(enabled: !ids.isEmpty)
                        .focused($listFocused)
                        .accessibilityLabel("任务列表")
                        .accessibilityHint(narrow ? "用上下方向键选择任务，回车打开" : "用上下方向键选择任务")
                        .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
                            guard listFocused, press.modifiers.isEmpty,
                                  let id = state.moveTaskSelection(by: press.key == .upArrow ? -1 : 1, in: ids, narrow: narrow)
                            else { return .ignored }
                            state.closeIssueCapture()
                            proxy.scrollTo(id)
                            return .handled
                        }
                        .onKeyPress(keys: [.return], phases: .down) { press in
                            guard listFocused, narrow, press.modifiers.isEmpty else { return .ignored }
                            return state.openPickedTask(in: ids) ? .handled : .ignored
                        }
                }
                .onChange(of: listFocused) { _, focused in
                    guard focused else { return }
                    let id = narrow ? state.moveTaskSelection(by: 0, in: ids, narrow: true) : picked
                    if let id { proxy.scrollTo(id) }
                }
                .onChange(of: ids) { _, ids in
                    guard listFocused else { return }
                    if ids.isEmpty {
                        searchFocused = true
                    } else if narrow, let id = state.moveTaskSelection(by: 0, in: ids, narrow: true) {
                        proxy.scrollTo(id)
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 12)
        .confirmationDialog("删除「\(deleting.map { $0.title.isEmpty ? "未命名任务" : $0.title } ?? "")」？",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            presenting: deleting) { task in
            Button("删除任务", role: .destructive) { delete(task.id) }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("任务文件夹会移到废纸篓，里面的下一步、说明、问题和关联的会话一起移走。终端里的会话不受影响。")
        }
    }

    /// The status changes the detail offers, the priority, and deleting.
    @ViewBuilder private func rowCommands(_ task: DevTask) -> some View {
        let next = task.status.nextStep
        Button(next.title, systemImage: next.symbol) { setStatus(next.status, of: task.id) }
        ForEach(DevTask.Status.allCases.filter { $0 != task.status && $0 != next.status }, id: \.self) { status in
            Button("改为\(status.title)") { setStatus(status, of: task.id) }
        }
        Picker("优先级", selection: Binding(get: { task.priority }, set: { priority in
            tasks.update(task.id) { current in
                var next = current
                next.priority = priority
                return next
            }
        })) {
            ForEach(DevTask.Priority.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        Divider()
        Button("删除任务…", systemImage: "trash", role: .destructive) { deleting = task }
    }

    private func setStatus(_ status: DevTask.Status, of id: UUID) {
        tasks.update(id) { current in
            var next = current
            next.status = status
            return next
        }
    }

    private func delete(_ id: UUID) {
        tasks.remove(id)
        state.taskDrafts = state.taskDrafts.filter { $0.key.task != id }
        if state.taskID == id { state.taskID = nil }
    }

    /// 全部 and each status, with how many; the one picked on a wash of the accent. At the
    /// list's default width the pills close up before they scroll, so 已完成 is not cut off.
    private func statusTabs(_ matching: [DevTask]) -> some View {
        func tabs(spacing: CGFloat) -> some View {
            HStack(spacing: spacing) {
                FilterPill(title: "全部", count: matching.count, picked: statusFilter == nil) { statusFilter = nil }
                ForEach(DevTask.Status.listOrder, id: \.self) { status in
                    FilterPill(title: status.title, count: matching.count { $0.status == status },
                               picked: statusFilter == status) { statusFilter = status }
                }
            }
        }
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) {
                tabs(spacing: 4)
                Spacer(minLength: 0)
            }
            tabs(spacing: 0).fixedSize(horizontal: true, vertical: false)
            HStack {
                Picker("任务状态", selection: Bindable(state).taskStatusFilter) {
                    Text("全部（\(matching.count)）").tag(DevTask.Status?.none)
                    ForEach(DevTask.Status.listOrder, id: \.self) { status in
                        Text("\(status.title)（\(matching.count { $0.status == status })）")
                            .tag(Optional(status))
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                Spacer(minLength: 0)
            }
        }
    }

    /// Narrows the list to one project, or to tasks with none.
    private var projectMenu: some View {
        var projects: [String] = []
        for name in tasks.tasks.flatMap({ $0.workspaces.map(\.projectName) }).sorted()
            where !projects.contains(name) { projects.append(name) }
        let hasUnlinked = tasks.tasks.contains { $0.workspaces.isEmpty }
        return Menu {
            Picker("项目", selection: Bindable(state).taskProjectFilter) {
                Text("全部项目").tag(String?.none)
                ForEach(projects, id: \.self) { Text($0).tag(String?.some($0)) }
                if hasUnlinked { Text("未关联工作区").tag(String?.some(Self.noProject)) }
            }
            .pickerStyle(.inline)
        } label: {
            Image(systemName: projectFilter == nil
                  ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .frame(width: BellLayout.controlHeight, height: BellLayout.controlHeight)
        .foregroundStyle(projectFilter == nil ? Color.secondary : Color.bellAccent)
        .help(projectFilter.map { $0 == Self.noProject ? "只看未关联工作区的任务" : "只看 \($0)" } ?? "按项目筛选")
        .accessibilityLabel("按项目筛选")
    }

    private func searchField(hasResults: Bool) -> some View {
        HStack(spacing: 6) {
            SearchFieldIcon()
            TextField("搜索任务", text: Bindable(state).taskQuery)
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .task(id: state.taskSearchFocusRequest) {
                    guard state.taskSearchFocusRequest else { return }
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    searchFocused = true
                    state.didFocusTaskSearch()
                }
                // On into the list, to pick a match with the arrows.
                .onKeyPress(.downArrow) {
                    guard hasResults else { return .ignored }
                    listFocused = true
                    return .handled
                }
                .accessibilityLabel("搜索任务、问题、项目或分支")
            if !state.taskQuery.isEmpty {
                SearchClearButton {
                    state.taskQuery = ""
                    searchFocused = true
                }
            }
        }
        .modifier(SearchFieldSurface(focused: searchFocused))
    }

    /// A title is all a task needs; the rest can come later.
    private var addField: some View {
        HStack(spacing: 6) {
            Image(systemName: "plus")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("任务标题，回车保存", text: Bindable(state).newTaskTitle)
                .textFieldStyle(.plain)
                .focused($addFocused)
                .task { addFocused = true }
                .onSubmit(saveNewTask)
            Button { saveNewTask() } label: { Image(systemName: "checkmark") }
                .buttonStyle(.borderless)
                .disabled(state.newTaskTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityLabel("保存新任务")
                .help("保存新任务（回车）")
            // A quiet text action, not an accent link: it throws the title away.
            Button { state.closeTaskCreator(discard: true) } label: {
                Text("丢弃")
                    .font(.rowDetail)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .frame(height: BellLayout.inlineControlSize)
            }
            .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
            .accessibilityLabel("丢弃新任务草稿")
            .help("丢弃草稿并关闭（Esc 只关闭，不丢弃）")
        }
        .padding(.horizontal, 8)
        .frame(height: BellLayout.controlHeight)
        .background(BellLayout.cardFill, in: RoundedRectangle(cornerRadius: BellLayout.controlRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: BellLayout.controlRadius, style: .continuous)
                .strokeBorder(addFocused ? BellLayout.focusRing : .clear, lineWidth: 2)
                .allowsHitTesting(false)
        }
        .help("回车保存，Esc 关闭并保留草稿")
    }

    private func saveNewTask() {
        guard let task = tasks.add(title: state.newTaskTitle) else { return }
        state.taskQuery = ""
        statusFilter = nil
        projectFilter = nil
        state.closeTaskCreator(saved: true)
        if !state.tasksNarrow { state.selectTask(task.id) }
    }

    /// An issue that belongs to no task yet, where a task's detail would be: recording it
    /// makes a task of its own.
    private func capturePane(_ capture: IssueCapture) -> some View {
        @Bindable var draft = state.captureDraft(for: capture)
        let folder = capture.startsSession ? draft.folder ?? capture.project : capture.project
        let target = capture.startsSession ? nil : draft.task.flatMap(tasks.task)
        let context = capture.startsSession
            ? "贴进要处理的内容。记下后建成一个新任务，并在所选目录开一个会话去处理。"
            : target.map { "记到「\($0.title.isEmpty ? "未命名任务" : $0.title)」的问题里。" }
                ?? folder.map { "建成「\(ReviewPreference.displayName($0))」的新任务，以问题标题命名。" }
                ?? "建成一个新任务，以问题标题命名。"
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(capture.review ? "处理审查意见" : capture.startsSession ? "带着一段文字开会话" : "记一条问题")
                    .font(.panelHeader)
                    .accessibilityAddTraits(.isHeader)
                if capture.startsSession { folderPicker(folder, draft: draft) } else if !capture.review { taskPicker($draft.task) }
                if capture.review {
                    ReviewComposer(context: "贴进报告。报告的分支对得上一个进行中的任务时挂到它下面，否则建一个新任务；然后在所选目录开会话处理。",
                                   saveTitle: "开始处理", blocked: folder == nil, fillsPane: true, onSave: { text in
                        startReview(text, in: folder)
                    }, onCancel: {
                        state.closeIssueCapture()
                    }, text: $draft.review)
                    .padding(12)
                    .modifier(SessionGroupSurface())
                } else {
                    IssueComposer(context: context, saveTitle: capture.startsSession ? "开始处理" : "保存问题",
                                  blocked: capture.startsSession && folder == nil,
                                  repositories: target?.repositoryChoices ?? [],
                                  defaultRepository: target?.spansRepositories == true
                                      ? folder.map { ProjectInfo.lookup(cwd: $0).name } : nil,
                                  fillsPane: true,
                                  onSave: { issue, attachments in
                        if let target {
                            guard tasks.addIssue(issue, attachments: attachments, to: target.id) != nil else { return }
                            revealCapturedTask(target.id)
                            if let updated = tasks.task(target.id) { state.show(.issues, of: updated) }
                            return
                        }
                        let task = tasks.addTask(for: issue, attachments: attachments, project: folder)
                        revealCapturedTask(task.id)
                        state.show(.issues, of: task)
                        if capture.startsSession, let number = task.issues.first?.number {
                            actions.startIssues(task.id, [number])
                        }
                    }, onCancel: {
                        state.closeIssueCapture()
                    }, draft: $draft.issue)
                    .padding(12)
                    .modifier(SessionGroupSurface())
                }
            }
            .workspaceColumn(maxWidth: BellLayout.readingWidth, top: 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Where 记问题 puts the issue: a task of its own, or one still open.
    private func taskPicker(_ selection: Binding<UUID?>) -> some View {
        let open = DevTask.listOrder(tasks.tasks).filter { !$0.status.isClosed }
        return HStack(spacing: 8) {
            Text("记到").font(.rowDetail).foregroundStyle(.secondary)
            Picker("记到", selection: selection) {
                Text("新建任务").tag(UUID?.none)
                if !open.isEmpty {
                    Section("未完成的任务") {
                        ForEach(open) { task in
                            Text(task.title.isEmpty ? "未命名任务" : task.title).tag(UUID?.some(task.id))
                        }
                    }
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            // A long task name is cut in the narrow panel rather than pushing the picker out.
            .frame(maxWidth: 260, alignment: .leading)
            .help("记成一个新任务，或记到一个还没完成的任务里")
        }
    }

    /// Hung on the open task on the report's branch when there is exactly one, else on a
    /// new task; then a session starts on it.
    private func startReview(_ text: String, in folder: String?) {
        let review = TaskReview(report: text, repository: folder.map { ProjectInfo.lookup(cwd: $0).name },
                                createdAt: Date())
        let matches = ReviewHeader(text)?.matchingTasks(tasks.tasks, repository: folder) ?? []
        let id: UUID
        let number: Int?
        if matches.count == 1 {
            id = matches[0].id
            number = tasks.addReview(review, to: id)
        } else {
            let task = tasks.addTask(forReview: review, project: folder)
            id = task.id
            number = task.reviews.last?.number
        }
        revealCapturedTask(id)
        if let number { actions.startReview(id, number) }
    }

    private func revealCapturedTask(_ id: UUID) {
        state.closeIssueCapture(saved: true)
        state.openTask(id)
    }

    /// Where the session starts: a known project, or any folder.
    private func folderPicker(_ folder: String?, draft: TaskCaptureDraft) -> some View {
        let pinned = store.pinnedProjects
        var seen: Set<String> = []
        let projects = (pinned + state.projects(store).map(\.id)).filter { seen.insert($0).inserted }
        return HStack(spacing: 8) {
            Text("目录").font(.rowDetail).foregroundStyle(.secondary)
            Menu {
                ForEach(projects, id: \.self) { path in
                    Button(ReviewPreference.menuTitle(path, among: projects)) { draft.folder = path }
                }
                if !projects.isEmpty { Divider() }
                Button("选择文件夹…") {
                    let panel = NSOpenPanel()
                    panel.title = "选择会话的工作目录"
                    panel.prompt = "选择"
                    panel.canChooseFiles = false
                    panel.canChooseDirectories = true
                    panel.allowsMultipleSelection = false
                    presentOpenPanel(panel) { urls in
                        if let picked = urls.first { draft.folder = picked.path }
                    }
                }
            } label: {
                Text(folder.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "选择目录")
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            .frame(maxWidth: 280, alignment: .leading)
            .help(folder.map { "会话在 \($0) 里开始，新任务也记下它" } ?? "会话在这个目录里开始，新任务也记下它")
        }
    }

    /// With tasks hidden by the search, the status tab or the project, says so and offers
    /// the way back; only with none at all does it say how to make one.
    private var emptyList: some View {
        let filtered = !tasks.tasks.isEmpty
        return VStack(spacing: 8) {
            Text(filtered ? "没有符合筛选条件的任务" : "还没有任务。点「新建任务」或「记问题」，或在会话详情里点「加入任务」。")
                .font(.rowDetail)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if filtered {
                Button("清除筛选") {
                    state.taskQuery = ""
                    statusFilter = nil
                    projectFilter = nil
                }
                .help("清除搜索词、状态和项目筛选")
            }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, minHeight: 96)
    }

    // MARK: - Detail

    @ViewBuilder private func detailColumn(_ task: DevTask?, back: Bool) -> some View {
        if let task {
            TaskDetailView(task: task, store: store, state: state, actions: actions,
                           focusTitle: state.taskToRename == task.id,
                           didFocusTitle: { state.taskToRename = nil },
                           onBack: back ? { state.showsNarrowTaskDetail = false } : nil) {
                tasks.remove(task.id)
                state.taskID = nil
            }
            .id(task.id)
        } else {
            ContentUnavailableView("没有选中的任务", systemImage: "checklist")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

}

private struct TaskRow: View {
    let task: DevTask
    let query: String
    let picked: Bool
    let now: Date
    let mrRefreshFailed: Bool
    let onPick: () -> Void

    private var matchedIssue: TaskIssue? {
        guard let issue = task.matchingIssue(query),
              !task.title.localizedStandardContains(query.trimmingCharacters(in: .whitespaces)) else { return nil }
        return issue
    }

    private var projects: [String] {
        var names: [String] = []
        for name in task.workspaces.map(\.projectName) where !names.contains(name) { names.append(name) }
        return names
    }

    /// The projects, how many workspaces when more than one, and the coming milestone;
    /// the milestone red once it has passed. A lone workspace goes unsaid, so the
    /// milestone is not the part cut off.
    private var meta: Text {
        let count = task.workspaces.count
        let place = projects.joined(separator: "、") + (count > 1 ? " · \(count) 个工作区" : "")
        var text = Text(projects.isEmpty ? "未关联工作区" : place)
        if let milestone = task.headlineMilestone(now: now) {
            let overdue = milestone.daysLeft(from: now) < 0
            text = text + Text(" · ") + Text("\(milestone.name) \(milestone.countdown(from: now))")
                .foregroundStyle(overdue ? Color.bellRed : .secondary)
        }
        return text
    }

    /// The MR and how it stands, such as "!732 已关闭"; with MRs in several
    /// repositories, how many are merged, such as "MR 1/2 已合并". Just the number when
    /// the status tag already says it, as 等待合并 or MR 已合并.
    private var mergeRequestText: String? {
        let requests = task.mergeRequests
        guard let request = requests.first else { return nil }
        let failed = mrRefreshFailed ? " · 同步失败" : ""
        if requests.count > 1 {
            return "MR \(requests.count { $0.state == .merged })/\(requests.count) 已合并" + failed
        }
        let title = request.number.map { "!\($0)" } ?? "MR"
        let status = switch request.state {
        case .merged: "已合并"
        case .closed: "已关闭"
        case .opened: "待合并"
        case nil: "待同步"
        }
        let said = task.status == .inProgress
            && (request.state == .merged && task.stage == .merged || request.state == .opened && task.stage == .awaitingMerge)
        return (said ? title : "\(title) \(status)") + failed
    }

    private var mergeRequestHelp: String {
        task.deliveries.compactMap { delivery in
            delivery.mergeRequest.map { request in
                let name = task.spansRepositories ? delivery.repository + " " : ""
                return name + (request.checkedAt.map { "上次同步：\($0.formatted())" } ?? "尚未同步 MR 状态")
            }
        }
        .joined(separator: "\n")
    }

    /// The deadline of a task not done yet, louder as it nears, worded as in the detail;
    /// nil without one.
    private var deadlineText: Text? {
        task.deadlineLabel(from: now).map { Text($0.text).foregroundStyle(TaskDeadline.tint($0.urgency)) }
    }

    var body: some View {
        Button(action: onPick) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    // Only the priorities that ask for attention: P2 is most tasks.
                    if task.priority <= .p1 { TaskPriorityTag(priority: task.priority) }
                    Text(task.title.isEmpty ? "未命名任务" : task.title)
                        .font(.rowTitle)
                        .foregroundStyle(task.status.isClosed ? .secondary : .primary)
                        .lineLimit(1)
                        .help(task.title)
                    Spacer(minLength: 0)
                    TaskStatusTag(status: task.status, stage: task.stage)
                }
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    // The MR and the count are their own pieces, so the place and
                    // milestone give way before they do.
                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        meta.lineLimit(1)
                        if let mergeRequestText {
                            Text(" · \(mergeRequestText)")
                                .fixedSize()
                                .help(mergeRequestHelp)
                        }
                        let open = task.openIssues.count
                        if open > 0 {
                            Text(" · \(open) 条待处理")
                                .monospacedDigit()
                                .fixedSize()
                        }
                    }
                    Spacer(minLength: 0)
                    // The deadline takes the place of the last change, which matters less.
                    if let deadlineText, let deadline = task.deadline {
                        deadlineText
                            .fixedSize()
                            .help("截止日期：\(deadline.formatted(.dateTime.year().month().day()))，"
                                  + "\(now.relativeLabel(since: task.updatedAt))更新")
                    } else {
                        Text(now.relativeLabel(since: task.updatedAt))
                            .foregroundStyle(.tertiary)
                            .fixedSize()
                            .help("最近一次修改")
                    }
                }
                .font(.rowDetail)
                .foregroundStyle(.secondary)
                // Only while a search found the task by one of its issues: says why it
                // is listed. Otherwise every row keeps to its two lines.
                if let issue = matchedIssue {
                    Text("问题：\(issue.title)")
                        .font(.rowDetail)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(picked ? BellLayout.selectionFill : .clear,
                        in: RoundedRectangle(cornerRadius: BellLayout.rowRadius + 2, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(BellButtonStyle(radius: BellLayout.rowRadius + 2))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(picked ? .isSelected : [])
    }
}

/// A deadline's colour, the same in the list and the detail: red once due, amber when near.
enum TaskDeadline {
    static func tint(_ urgency: DeadlineLabel.Urgency) -> Color {
        switch urgency {
        case .due: .bellRed
        case .near: .amberText
        case .calm: .secondary
        }
    }
}

/// The priority as a small tinted word: red for P0, amber for P1, grey for the rest. The
/// same in the list and the detail.
struct TaskPriorityTag: View {
    let priority: DevTask.Priority

    private var tint: Color {
        switch priority {
        case .p0: .bellRed
        case .p1: .amberText
        case .p2, .p3: .secondary
        }
    }

    var body: some View {
        Text(priority.title)
            .font(.system(size: 11, weight: priority <= .p1 ? .semibold : .medium).monospacedDigit())
            .foregroundStyle(tint)
            .opacity(priority == .p3 ? 0.7 : 1)
            .fixedSize()
            .accessibilityLabel("优先级 \(priority.title)")
    }
}

/// The status as a lamp and a quiet word: blue while in progress, green once done, an
/// empty ring before it starts, grey while paused, a cross once cancelled. The same in the
/// list and the detail, so a status always looks one way, and the lamp is the only colour.
/// Given the stage, work in progress says where it stands, such as 等待合并 or 处理审查,
/// in place of 进行中, each stage with its own lamp: amber while it waits on you, a blue
/// ring while it waits on others, a green ring once merged.
struct TaskStatusTag: View {
    let status: DevTask.Status
    var stage: TaskStage?

    /// The stage shown in place of 进行中, nil when the status says it all.
    private var shownStage: TaskStage? {
        guard status == .inProgress, let stage, stage != .notStarted, stage != .done else { return nil }
        return stage
    }

    private var title: String { shownStage?.title ?? status.title }

    var body: some View {
        HStack(spacing: 4) {
            Group {
                switch status {
                case .inProgress: stageLamp
                case .done: Circle().fill(Color.greenLamp)
                case .todo: Circle().strokeBorder(Color.secondary, lineWidth: 1)
                case .paused: Circle().fill(Color.secondary)
                case .cancelled:
                    Image(systemName: "xmark")
                        .font(.system(size: 6, weight: .bold))
                        .foregroundStyle(Color.secondary)
                }
            }
            .frame(width: 6, height: 6)
            Text(title)
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .fixedSize()
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var stageLamp: some View {
        switch shownStage {
        case .delivering: Image(systemName: "circle.lefthalf.filled").font(.system(size: 7)).foregroundStyle(Color.blueLamp)
        case .handlingReview: Circle().fill(Color.amberLamp)
        case .awaitingMerge: Circle().strokeBorder(Color.blueLamp, lineWidth: 1.5)
        case .merged: Circle().strokeBorder(Color.greenLamp, lineWidth: 1.5)
        default: Circle().fill(Color.blueLamp)
        }
    }
}

extension DevTask.Status {
    /// The order of the list's sections, as `DevTask.listOrder` sorts them.
    static let listOrder: [DevTask.Status] = [.inProgress, .todo, .paused, .done, .cancelled]

    /// The step people take from here, first in a task row's menu: 开始做, 标记完成,
    /// 继续做, 重新打开. The other statuses follow it.
    var nextStep: (title: String, symbol: String, status: DevTask.Status) {
        switch self {
        case .todo: ("开始做", "play", .inProgress)
        case .inProgress: ("标记完成", "checkmark", .done)
        case .paused: ("继续做", "play", .inProgress)
        case .done, .cancelled: ("重新打开", "arrow.uturn.backward", .inProgress)
        }
    }
}

/// The session menus' 加入任务: a new task from this session, the tasks it is already
/// in, and the open tasks it could join.
struct TaskMenuItems: View {
    let session: Session
    let tasks: TaskStore
    let actions: TaskActions

    var body: some View {
        let linked = tasks.tasks(containing: session.id)
        let open = DevTask.listOrder(tasks.tasks).filter { !$0.status.isClosed && !$0.contains(sessionID: session.id) }
        Button("新建任务", systemImage: "plus") { actions.newTask(session) }
        if !open.isEmpty {
            Section("加入已有任务") {
                ForEach(open) { task in
                    Button(task.title.isEmpty ? "未命名任务" : task.title) { actions.link(session, task.id) }
                }
            }
        }
        if !linked.isEmpty {
            Section("已在任务中") {
                ForEach(linked) { task in
                    Button(task.title.isEmpty ? "未命名任务" : task.title) { actions.open(task.id) }
                }
            }
            // Asked first: the task's issues and reviews forget the session too, which
            // joining it again does not bring back.
            Section("移出任务") {
                ForEach(linked) { task in
                    Button((task.title.isEmpty ? "未命名任务" : task.title) + "…", systemImage: "minus.circle",
                           role: .destructive) {
                        actions.unlink(session, task.id)
                    }
                }
            }
        }
    }
}
