import AppKit
import BellCore
import BellUI
import SwiftUI

/// A shared task header followed by four peer sections.
struct TaskDetailView: View {
    let task: DevTask
    let store: SessionStore
    let state: PanelState
    let actions: TaskActions
    /// Just made from a session: its title is the session's, likely worth renaming.
    let focusTitle: Bool
    let didFocusTitle: () -> Void
    let onBack: (() -> Void)?
    let onDelete: () -> Void

    @ViewState private var confirmingDelete = false
    @ViewState private var editingDeadline = false

    private var tasks: TaskStore { store.tasks }
    private var mergeRequestForm: (key: DeliveryKey, stage: TaskMergeRequests.Stage)? {
        store.mergeRequests.openForm(of: task.id)
    }

    private var form: Binding<TaskFormDraft> {
        Binding(get: { state.taskForms[task.id] ?? TaskFormDraft() },
                set: { state.taskForms[task.id] = $0 })
    }

    var body: some View {
        let tab = state.detailTab(of: task)
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                heading
                tabPicker
            }
            .workspaceColumn(maxWidth: BellLayout.readingWidth, top: 12)
            CardDivider()
            ScrollView {
                tabContent(tab)
                    .workspaceColumn(maxWidth: BellLayout.readingWidth, top: 12)
            }
            .id(tab)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: task.id, initial: true) { _, id in state.visibleTaskID = id }
        .onDisappear { if state.visibleTaskID == task.id { state.visibleTaskID = nil } }
        .sheet(isPresented: Binding(get: { mergeRequestForm != nil },
                                    set: { if !$0, let key = mergeRequestForm?.key { store.mergeRequests.close(key) } })) {
            if let mergeRequestForm {
                MergeRequestSheet(task: task, key: mergeRequestForm.key, stage: mergeRequestForm.stage,
                                  mergeRequests: store.mergeRequests,
                                  resolveConflicts: { actions.resolveConflicts(task.id, $0) })
            }
        }
        .confirmationDialog("删除「\(task.title.isEmpty ? "未命名任务" : task.title)」？", isPresented: $confirmingDelete) {
            Button("删除任务", role: .destructive, action: onDelete)
            Button("取消", role: .cancel) {}
        } message: {
            Text("任务文件夹会移到废纸篓，里面的下一步、说明、问题和关联的会话一起移走。终端里的会话不受影响。")
        }
        .onChange(of: focusTitle, initial: true) { _, focus in
            guard focus else { return }
            editTitle()
            didFocusTitle()
        }
        // What is being added shows in its tab, which stays picked once added.
        .onChange(of: state.addingIssueTo) { _, id in if id == task.id { state.show(.issues, of: task) } }
        .onChange(of: state.addingReviewTo) { _, id in if id == task.id { state.show(.delivery, of: task) } }
        .onChange(of: state.addingMemoTo) { _, id in if id == task.id { state.show(.reference, of: task) } }
        // A summary started from the focus is followed into 交付, where its progress shows.
        .onChange(of: store.summaries.stages(of: task.id)) { old, next in
            for (key, stage) in next where stage == .reading || old[key] == nil {
                state.show(.delivery, of: task)
                state.setSummaryOpen(true, of: task, in: key.repository)
            }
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

    private var heading: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if let onBack {
                    Button(action: onBack) {
                        Image(systemName: "chevron.left")
                            .frame(width: BellLayout.inlineControlSize, height: BellLayout.inlineControlSize)
                    }
                    .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
                    .padding(.leading, -4)
                    .help("返回任务列表（Esc）")
                    .accessibilityLabel("返回任务列表")
                }
                context
                requirementLinks
            }
            HStack(alignment: .center, spacing: 10) {
                title
                    .frame(maxWidth: .infinity, alignment: .leading)
                moreMenu
            }
            facts
            TaskNoteView(note: task.note, key: draftKey(.note), state: state)
        }
        .sheet(isPresented: Binding(get: { state.taskDrafts[draftKey(.note)] != nil },
                                    set: { if !$0 { state.cancelDraft(draftKey(.note)) } })) {
            let key = draftKey(.note)
            TaskNoteSheet(text: Binding(get: { state.taskDrafts[key] ?? "" },
                                        set: { if state.taskDrafts[key] != nil { state.taskDrafts[key] = $0 } }),
                          saved: task.note,
                          save: { state.commitDraft(key, to: tasks) },
                          cancel: { state.cancelDraft(key) })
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

    /// The requirements it was made from or linked to, beside where it lives; each opens
    /// its requirement.
    private var requirementLinks: some View {
        ForEach(store.requirements.requirements(linkedTo: task.id)) { requirement in
            Button { state.openRequirement(requirement.id, store) } label: {
                Label(requirement.title.isEmpty ? requirement.code : "\(requirement.code) \(requirement.title)",
                      systemImage: "list.bullet.clipboard")
                    .labelStyle(TightLabelStyle())
                    .lineLimit(1)
            }
            .buttonStyle(.plain)
            .font(.rowDetail)
            .foregroundStyle(.secondary)
            .help("打开需求 \(requirement.code)")
        }
    }

    /// Named and renamed as a session is in its detail: the name with a faint pencil, the
    /// pencil opening `RenameField`.
    @ViewBuilder private var title: some View {
        if state.renamingTask == task.id {
            RenameField(title: task.title, size: .taskHeading, placeholder: "任务名称", help: "改任务的名字",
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
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(task.title.isEmpty ? .secondary : .primary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .accessibilityAddTraits(.isHeader)
                RenameButton(title: task.title, action: editTitle)
            }
        }
    }

    /// Where it stands, which picks another status, the priority and the deadline, then
    /// the last change and the coming milestone. The status is here as well as in the
    /// list: a narrow page shows no list. Short of room, the last change goes first, then
    /// the milestone is cut, so the controls always show.
    private var facts: some View {
        HStack(spacing: 12) {
            statusMenu
            priorityMenu
            deadlineButton
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    lastUpdate
                    milestoneText
                }
                milestoneText
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
    }

    private var lastUpdate: some View {
        TimelineView(.everyMinute) { context in
            Text("\(context.date.relativeLabel(since: task.updatedAt))更新"
                 + (task.lastChange.map { "，\($0)" } ?? ""))
                .lineLimit(1)
        }
        .help(task.updatedAt.formatted(.dateTime.year().month().day().hour().minute()))
    }

    @ViewBuilder private var milestoneText: some View {
        if let milestone = task.headlineMilestone(now: Date()) {
            let overdue = milestone.daysLeft(from: Date()) < 0
            Text("\(milestone.name) \(milestone.countdown(from: Date()))")
                .foregroundStyle(overdue ? Color.bellRed : .secondary)
                .lineLimit(1)
                .help("\(milestone.name)：\(milestone.day.formatted(.dateTime.year().month().day()))")
        }
    }

    /// A pop-up of the statuses, the current one ticked (HIG: a pop-up button for
    /// mutually exclusive choices).
    private var statusMenu: some View {
        Menu {
            Picker("状态", selection: Binding(get: { task.status }, set: { setStatus($0) })) {
                ForEach(DevTask.Status.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 4) {
                TaskStatusTag(status: task.status, stage: task.stage)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .accessibilityHidden(true)
            }
            .frame(minHeight: BellLayout.inlineControlSize)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
        .help("修改状态")
        .accessibilityLabel("状态：\(task.status == .inProgress && task.stage != .notStarted ? task.stage.title : task.status.title)")
        .accessibilityHint("修改状态")
    }

    /// A pop-up of the four priorities, the current one ticked, like the status.
    private var priorityMenu: some View {
        Menu {
            Picker("优先级", selection: Binding(get: { task.priority }, set: { priority in
                tasks.update(task.id) { current in
                    var next = current
                    next.priority = priority
                    return next
                }
            })) {
                ForEach(DevTask.Priority.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 4) {
                TaskPriorityTag(priority: task.priority)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .accessibilityHidden(true)
            }
            .frame(minHeight: BellLayout.inlineControlSize)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
        .help("修改优先级，列表里同一状态的任务按它排序")
        .accessibilityLabel("优先级：\(task.priority.title)")
        .accessibilityHint("修改优先级")
    }

    /// The deadline in the words and colour the list uses (`DevTask.deadlineLabel`); a
    /// quiet 截止日期 to set one. Picked on a calendar in a popover, where it can also be
    /// cleared.
    private var deadlineButton: some View {
        let label = task.deadlineLabel(from: Date())
        return Button { editingDeadline = true } label: {
            HStack(spacing: 4) {
                Image(systemName: "calendar")
                    .accessibilityHidden(true)
                if let label {
                    Text(label.text)
                } else if let deadline = task.deadline {
                    Text(deadline.formatted(.dateTime.month().day()) + "截止")
                } else {
                    Text("截止日期")
                }
            }
            .foregroundStyle(label.map { TaskDeadline.tint($0.urgency) }
                             ?? (task.deadline == nil ? Color.secondary.opacity(0.7) : .secondary))
            .frame(minHeight: BellLayout.inlineControlSize)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help(task.deadline.map { "截止日期：\($0.formatted(.dateTime.year().month().day()))，点击修改或清除" }
              ?? "设置截止日期，会显示在任务列表里")
        .popover(isPresented: $editingDeadline, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                DatePicker("截止日期", selection: Binding(
                    get: { task.deadline ?? Calendar.current.startOfDay(for: Date()) },
                    set: { setDeadline(Calendar.current.startOfDay(for: $0)) }
                ), displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .labelsHidden()
                HStack {
                    if task.deadline != nil {
                        Button("清除") {
                            setDeadline(nil)
                            editingDeadline = false
                        }
                    }
                    Spacer(minLength: 0)
                    // With none set, the day the calendar shows (today) is what 完成 sets.
                    Button("完成") {
                        if task.deadline == nil { setDeadline(Calendar.current.startOfDay(for: Date())) }
                        editingDeadline = false
                    }
                    .keyboardShortcut(.defaultAction)
                }
                .controlSize(.small)
            }
            .padding(12)
        }
    }

    private func setDeadline(_ day: Date?) {
        tasks.update(task.id) { current in
            var next = current
            next.deadline = day
            return next
        }
    }

    private var projectNames: [String] {
        var names: [String] = []
        for name in task.workspaces.map(\.projectName) where !names.contains(name) { names.append(name) }
        return names
    }

    /// The rare commands; the statuses are in the pop-up under the title.
    private var moreMenu: some View {
        MoreMenu(label: "更多操作") {
            if let folder = tasks.folder(of: task.id) {
                Button("在访达中显示", systemImage: "folder") { actions.reveal(folder.path) }
                Divider()
            }
            Button("删除任务…", systemImage: "trash", role: .destructive) { confirmingDelete = true }
        }
    }

    // MARK: - Tabs

    private var tabPicker: some View {
        Picker("任务内容", selection: Binding(get: { state.detailTab(of: task) }, set: { state.show($0, of: task) })) {
            Text("会话").tag(TaskDetailTab.sessions)
            Text(task.openIssues.isEmpty ? "问题" : "问题 \(task.openIssues.count)").tag(TaskDetailTab.issues)
            Text("交付").tag(TaskDetailTab.delivery)
            Text("备忘").tag(TaskDetailTab.reference)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }

    @ViewBuilder private func tabContent(_ tab: TaskDetailTab) -> some View {
        switch tab {
        case .sessions:
            VStack(alignment: .leading, spacing: 12) {
                focusCards(in: .sessions)
                if !task.status.isClosed || !task.nextStep.isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text("下一步")
                            .font(.rowDetail.weight(.medium))
                            .foregroundStyle(.secondary)
                            .fixedSize()
                        ConfirmableField(key: draftKey(.nextStep), text: task.nextStep, placeholder: "添加下一步…",
                                         font: .rowTitle, state: state, tasks: tasks)
                    }
                    .padding(.horizontal, 12)
                }
                TaskSessionsView(task: task, store: store, state: state, actions: actions)
                    .modifier(SessionGroupSurface())
            }
        case .issues:
            TaskIssuesView(task: task, store: store, state: state, actions: actions, draft: form.issue,
                           outcomes: form.issueOutcomes)
                .modifier(SessionGroupSurface())
        case .delivery:
            delivery
        case .reference:
            TaskReferenceView(task: task, tasks: tasks, state: state, draft: form.memo)
        }
    }

    /// A card for each repository whose stage the tab is about: developing ones under
    /// 会话, the rest under 交付. A done task has one card, under 交付. The page's one
    /// prominent button is on the card of the repository furthest behind.
    @ViewBuilder private func focusCards(in tab: TaskDetailTab) -> some View {
        if task.status.isClosed {
            if tab == .delivery {
                TaskFocusCard(task: task, repository: task.latestRepository ?? "", store: store, state: state,
                              actions: actions)
            }
        } else {
            // A task with no repository yet still has a card, for a review hung on it.
            let names = task.repositories.isEmpty ? [""] : task.repositories
            let lead = names.first { task.stage(of: $0) == task.stage }
            ForEach(names.filter { showsCard(for: $0, in: tab) }, id: \.self) { repository in
                TaskFocusCard(task: task, repository: repository, prominent: repository == lead, store: store,
                              state: state, actions: actions)
            }
        }
    }

    private func showsCard(for repository: String, in tab: TaskDetailTab) -> Bool {
        let stage = task.stage(of: repository)
        return tab == .sessions ? stage == .developing : stage != .notStarted && stage.detailTab == .delivery
    }

    /// Each repository's summary, folded outside the stages it matters in, then the
    /// review rounds.
    private var delivery: some View {
        VStack(alignment: .leading, spacing: 12) {
            focusCards(in: .delivery)
            ForEach(task.repositories.isEmpty ? [""] : task.repositories, id: \.self) { repository in
                TaskSummaryView(task: task, repository: repository, store: store, actions: actions,
                                fold: showsSummary(of: repository)
                                    ? RecordFold(isOpen: state.summaryOpen(of: task, in: repository)) {
                                        state.setSummaryOpen($0, of: task, in: repository)
                                    } : nil)
                    .modifier(SessionGroupSurface())
            }
            TaskReviewsView(task: task, tasks: tasks, actions: actions, state: state, draft: form.review,
                            outcomes: form.reviewOutcomes)
                .modifier(SessionGroupSurface())
        }
    }

    /// Something to fold: a summary written, being written, or problems it left.
    private func showsSummary(of repository: String) -> Bool {
        let key = DeliveryKey(task: task.id, repository: repository)
        return !task.delivery(repository).summary.isEmpty || store.summaries.stages[key] != nil
            || !(store.summaries.problems[key]?.isEmpty ?? true)
    }
}

/// The memos and milestones: what is kept to look up, the same in every stage.
private struct TaskReferenceView: View {
    let task: DevTask
    let tasks: TaskStore
    let state: PanelState

    @Binding var draft: String
    @State private var addingMilestone = false
    /// The milestone just added, for its name to take the focus.
    @State private var newMilestone: Int?

    var body: some View {
        VStack(spacing: 8) {
            TaskRecordRow(title: "备忘") {
                if !task.memos.isEmpty {
                    Text("\(task.memos.count) 条").monospacedDigit()
                } else if state.addingMemoTo != task.id {
                    Text("保存 SQL、命令或链接")
                }
            } actions: {
                if state.addingMemoTo != task.id {
                    RecordActionButton(title: "添加备忘", symbol: "plus") { state.addingMemoTo = task.id }
                }
            } content: {
                if !task.memos.isEmpty || state.addingMemoTo == task.id {
                    CardDivider(leading: 12)
                    TaskMemosView(task: task, tasks: tasks, state: state, draft: $draft)
                }
            }
            .modifier(SessionGroupSurface())

            TaskRecordRow(title: "节点") {
                if task.milestones.isEmpty && !addingMilestone {
                    Text("记录联调、提测或上线日期")
                }
            } actions: {
                RecordActionButton(title: addingMilestone ? "取消" : "添加节点",
                                   symbol: addingMilestone ? "xmark" : "plus") {
                    addingMilestone.toggle()
                }
                .accessibilityValue(addingMilestone ? "已展开" : "已收起")
            } content: {
                if addingMilestone || !task.milestones.isEmpty {
                    CardDivider(leading: 12)
                    VStack(alignment: .leading, spacing: 8) {
                        if addingMilestone {
                            AddMilestoneButtons(task: task, tasks: tasks) { index in
                                addingMilestone = false
                                newMilestone = index
                            }
                        }
                        TaskMilestonesView(task: task, tasks: tasks, focusRequest: $newMilestone)
                    }
                    .padding(12)
                }
            }
            .modifier(SessionGroupSurface())
        }
        .dismissedByEscape(addingMilestone, in: state) { addingMilestone = false }
    }
}

/// An action at the end of a `TaskRecordRow`'s heading: icon and word, borderless, as
/// 添加问题 and 生成小结 are, so every card's heading offers its actions one way.
struct RecordActionButton: View {
    let title: String
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.rowDetail)
                .padding(.horizontal, 6)
                .frame(height: BellLayout.inlineControlSize)
        }
        .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
    }
}

/// Whether a part of a task's detail shows its rows, and the way to change that.
struct RecordFold {
    let isOpen: Bool
    let set: (Bool) -> Void
}

/// The heading of a part of a task's detail: its name, a hint or a count beside it, its
/// actions at the end, and what it holds under that line. With a fold, the name and hint
/// open and close it, as a disclosure does.
struct TaskRecordRow<Detail: View, Actions: View, Content: View>: View {
    let title: String
    let fold: RecordFold?
    /// A warning under the heading, folded or not, that wraps rather than being cut off
    /// as the one-line hint would be.
    let note: Text?
    let detail: Detail
    let actions: Actions
    let content: Content

    init(title: String, fold: RecordFold? = nil, note: Text? = nil,
         @ViewBuilder detail: () -> Detail, @ViewBuilder actions: () -> Actions, @ViewBuilder content: () -> Content) {
        self.title = title
        self.fold = fold
        self.note = note
        self.detail = detail()
        self.actions = actions()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 8) {
                if let fold {
                    Button { withAnimation(.easeOut(duration: 0.15)) { fold.set(!fold.isOpen) } } label: {
                        heading(open: fold.isOpen)
                    }
                    .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
                    .accessibilityValue(fold.isOpen ? "已展开" : "已折叠")
                    .accessibilityHint(fold.isOpen ? "收起" : "展开")
                } else {
                    heading(open: nil)
                }
                HStack(spacing: 4) { actions }
                    .fixedSize()
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 6)
            .frame(minHeight: 44)
            if let note {
                // Lined up with the title, past the chevron when there is one.
                note
                    .font(.rowDetail)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, fold == nil ? 12 : 32)
                    .padding(.trailing, 12)
                    .padding(.bottom, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if fold?.isOpen ?? true { content }
        }
        .accessibilityElement(children: .contain)
    }

    /// The chevron, the name and the hint; the whole width is the fold's button.
    private func heading(open: Bool?) -> some View {
        HStack(alignment: .center, spacing: 8) {
            if let open {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(open ? 90 : 0))
                    .frame(width: 12)
                    .accessibilityHidden(true)
            }
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
                .fixedSize()
                .accessibilityAddTraits(.isHeader)
            // A stack even when there is no detail, so the actions stay at the end.
            HStack(spacing: 0) { detail }
                .font(.rowDetail)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }
}
