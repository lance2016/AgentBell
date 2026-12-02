import AppKit
import BellCore
import SwiftUI

/// One task, to pick it back up: its projects, the title, when it last changed and the
/// note, then the focus for the stage it is in (`TaskFocusCard`), then its parts in a
/// fixed order: sessions, summary, issues, reviews, and the memos and milestones. The
/// stage decides which parts start open; the others are a line each. The title, next
/// step and note are saved only when confirmed (`ConfirmableField`).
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

    private var tasks: TaskStore { store.tasks }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading
            TaskFocusCard(task: task, store: store, state: state, actions: actions)
            records
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
        // Only once an MR is submitted, and not again within a minute (`refreshIfDue`).
        .task(id: task.id) { store.mergeRequests.refreshIfDue(task) }
        // What is being added shows, and stays open once added.
        .onChange(of: state.addingIssueTo) { _, id in if id == task.id { state.setRecord(.issues, of: task, open: true) } }
        .onChange(of: state.addingReviewTo) { _, id in if id == task.id { state.setRecord(.reviews, of: task, open: true) } }
        .onChange(of: state.addingMemoTo) { _, id in if id == task.id { state.setRecord(.reference, of: task, open: true) } }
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

    /// Its projects, the title with ··· at its end, the facts in quiet text, then the
    /// note. What moves the task on is in the focus below, not here.
    private var heading: some View {
        VStack(alignment: .leading, spacing: 6) {
            context
            HStack(alignment: .center, spacing: 12) {
                title
                Spacer(minLength: 8)
                moreMenu
            }
            facts
            ConfirmableField(key: draftKey(.note), text: task.note, placeholder: "说明：背景、链接、注意事项",
                             font: .system(size: 13), state: state, tasks: tasks, lines: 2)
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
                     + (task.lastChange.map { "，\($0)" } ?? ""))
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

    /// The rare commands; the statuses are in the pop-up under the title.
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

    // MARK: - Records

    /// Each part a card of its own, shown once it holds something; the empty ones are
    /// offered in one line at the end.
    private var records: some View {
        let open = state.openRecords(of: task)
        return VStack(alignment: .leading, spacing: 8) {
            if !task.workspaces.isEmpty {
                TaskSessionsView(task: task, store: store, state: state, actions: actions,
                                 fold: fold(.sessions, open))
                    .modifier(SessionGroupSurface())
            }
            if showsSummary {
                TaskSummaryView(task: task, store: store, actions: actions, fold: fold(.summary, open))
                    .modifier(SessionGroupSurface())
            }
            if !task.issues.isEmpty || state.addingIssueTo == task.id {
                TaskIssuesView(task: task, store: store, state: state, actions: actions,
                               fold: fold(.issues, open, adding: state.addingIssueTo == task.id))
                    .modifier(SessionGroupSurface())
            }
            if !task.reviews.isEmpty || state.addingReviewTo == task.id {
                TaskReviewsView(task: task, tasks: tasks, actions: actions, state: state,
                                fold: fold(.reviews, open, adding: state.addingReviewTo == task.id))
                    .modifier(SessionGroupSurface())
            }
            if showsReference {
                TaskReferenceView(task: task, tasks: tasks, state: state,
                                  fold: fold(.reference, open, adding: state.addingMemoTo == task.id))
                    .modifier(SessionGroupSurface())
            }
            if task.status != .done { additions }
        }
    }

    private func fold(_ kind: TaskRecordKind, _ open: Set<TaskRecordKind>, adding: Bool = false) -> RecordFold {
        RecordFold(isOpen: adding || open.contains(kind)) { state.setRecord(kind, of: task, open: $0) }
    }

    private var showsSummary: Bool {
        !task.summary.isEmpty || store.summaries.stages[task.id] != nil
            || !(store.summaries.problems[task.id]?.isEmpty ?? true)
    }

    private var showsReference: Bool {
        !task.memos.isEmpty || !task.milestones.isEmpty || state.addingMemoTo == task.id
    }

    /// The parts with nothing in them yet, to start one. 生成小结 is in the focus while
    /// developing, so it is offered here only in other stages.
    private var additions: some View {
        HStack(spacing: 4) {
            Text("还可以记")
                .font(.rowDetail)
                .foregroundStyle(.secondary)
                .padding(.trailing, 4)
            if !showsSummary && !task.sessions.isEmpty && task.stage != .developing {
                addButton("小结", symbol: "doc.text", help: "读这个任务所有会话的提问和回答，写出改了什么、为什么、哪些没做") {
                    store.summaries.start(task.id)
                }
            }
            if task.issues.isEmpty && state.addingIssueTo != task.id {
                addButton("问题", symbol: "plus", help: "贴一段文字或拖进截图，记成一条问题") { state.addingIssueTo = task.id }
            }
            if task.reviews.isEmpty && state.addingReviewTo != task.id && !task.sessions.isEmpty {
                addButton("评审报告", symbol: "plus", help: "贴进或读入一份评审报告，之后开会话逐条处理") {
                    state.addingReviewTo = task.id
                }
            }
            if !showsReference {
                addButton("备忘", symbol: "plus", help: "SQL、命令、配置这类开发中要反复用的内容") { state.addingMemoTo = task.id }
                Menu {
                    AddMilestoneItems(task: task, tasks: tasks)
                } label: {
                    addLabel("时间节点", symbol: "calendar")
                }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
                .fixedSize()
                .help("联调、提测、上线这类日子，快到时提醒你")
            }
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 4)
    }

    private func addButton(_ title: String, symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { addLabel(title, symbol: symbol) }
            .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
            .fixedSize()
            .help(help)
    }

    private func addLabel(_ title: String, symbol: String) -> some View {
        Label(title, systemImage: symbol)
            .font(.rowDetail)
            .padding(.horizontal, 6)
            .frame(height: BellLayout.inlineControlSize)
    }
}

/// The memos and milestones: what is kept to look up, the same in every stage.
private struct TaskReferenceView: View {
    let task: DevTask
    let tasks: TaskStore
    let state: PanelState
    let fold: RecordFold

    var body: some View {
        TaskRecordRow(title: "资料", fold: fold) {
            Text(summary)
        } actions: {
            Menu {
                Button("记备忘", systemImage: "note.text") { state.addingMemoTo = task.id }
                Section("时间节点") { AddMilestoneItems(task: task, tasks: tasks) }
            } label: {
                Label("添加", systemImage: "plus")
                    .font(.rowDetail)
                    .padding(.horizontal, 6)
                    .frame(height: BellLayout.inlineControlSize)
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
            .fixedSize()
            .help("记一条备忘，或加一个时间节点")
        } content: {
            if !task.memos.isEmpty || state.addingMemoTo == task.id {
                CardDivider()
                TaskMemosView(task: task, tasks: tasks, state: state)
            }
            if !task.milestones.isEmpty {
                CardDivider()
                TaskMilestonesView(task: task, tasks: tasks)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
            }
        }
    }

    private var summary: String {
        var parts: [String] = []
        if !task.memos.isEmpty { parts.append("备忘 \(task.memos.count) 条") }
        if let milestone = task.headlineMilestone(now: Date()) {
            parts.append("\(milestone.name) \(milestone.countdown(from: Date()))")
        } else if !task.milestones.isEmpty {
            parts.append("\(task.milestones.count) 个时间节点")
        }
        return parts.joined(separator: "，")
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
    let detail: Detail
    let actions: Actions
    let content: Content

    init(title: String, fold: RecordFold? = nil,
         @ViewBuilder detail: () -> Detail, @ViewBuilder actions: () -> Actions, @ViewBuilder content: () -> Content) {
        self.title = title
        self.fold = fold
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
                .frame(width: 30, alignment: .leading)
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
