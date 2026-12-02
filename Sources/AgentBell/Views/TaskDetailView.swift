import AppKit
import BellCore
import SwiftUI

/// One task, to pick it back up: its projects, the title, when it last changed and the
/// note, then the focus for the stage it is in (`TaskFocusCard`), then its parts in tabs:
/// 概览 (sessions, and a line for each other tab), 问题, 交付 (summary and reviews) and
/// 备忘 (memos and milestones). The stage picks the tab it opens on. The title, next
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
    private var mergeRequestStage: TaskMergeRequests.Stage? { store.mergeRequests.stages[task.id] }

    private var form: Binding<TaskFormDraft> {
        Binding(get: { state.taskForms[task.id] ?? TaskFormDraft() },
                set: { state.taskForms[task.id] = $0 })
    }

    var body: some View {
        let tab = state.detailTab(of: task)
        VStack(alignment: .leading, spacing: 12) {
            heading
            if tab == .overview || task.stage != .notStarted {
                TaskFocusCard(task: task, store: store, state: state, actions: actions, showsNextStep: tab == .overview)
            }
            tabPicker
                .padding(.top, 8)
            tabContent
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: task.id, initial: true) { _, id in state.visibleTaskID = id }
        .onDisappear { if state.visibleTaskID == task.id { state.visibleTaskID = nil } }
        .sheet(isPresented: Binding(get: { mergeRequestStage != nil },
                                    set: { if !$0 { store.mergeRequests.close(task.id) } })) {
            if let mergeRequestStage {
                MergeRequestSheet(task: task, stage: mergeRequestStage, mergeRequests: store.mergeRequests)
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
        .task(id: task.status == .done ? nil : task.mergeRequest?.url) {
            while !Task.isCancelled, let current = tasks.task(task.id),
                  current.status != .done, let request = current.mergeRequest, request.state != .merged {
                store.mergeRequests.refreshIfDue(current)
                try? await Task.sleep(for: .seconds(60))
            }
        }
        // What is being added shows in its tab, which stays picked once added.
        .onChange(of: state.addingIssueTo) { _, id in if id == task.id { state.show(.issues, of: task) } }
        .onChange(of: state.addingReviewTo) { _, id in if id == task.id { state.show(.delivery, of: task) } }
        .onChange(of: state.addingMemoTo) { _, id in if id == task.id { state.show(.reference, of: task) } }
        // A summary started from the focus is followed into 交付, where its progress shows.
        .onChange(of: store.summaries.stages[task.id]) { old, next in
            guard next == .reading || (old == nil && next != nil) else { return }
            state.show(.delivery, of: task)
            state.setSummaryOpen(true, of: task)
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
            ConfirmableField(key: draftKey(.note), text: task.note, placeholder: "添加任务说明…",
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
            HStack(spacing: 4) {
                TaskStatusTag(status: task.status)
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

    // MARK: - Tabs

    /// Segmented, as the tabs of a session's detail are; 问题 counts what is still open.
    private var tabPicker: some View {
        Picker("查看", selection: Binding(get: { state.detailTab(of: task) }, set: { state.show($0, of: task) })) {
            ForEach(TaskDetailTab.allCases, id: \.self) { tab in
                Text(tab == .issues && !task.openIssues.isEmpty
                     ? "\(Self.name(of: tab)) \(task.openIssues.count)" : Self.name(of: tab))
                    .tag(tab)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.regular)
        .fixedSize()
    }

    private static func name(of tab: TaskDetailTab) -> String {
        switch tab {
        case .overview: "概览"
        case .issues: "问题"
        case .delivery: "交付"
        case .reference: "备忘"
        }
    }

    @ViewBuilder private var tabContent: some View {
        switch state.detailTab(of: task) {
        case .overview:
            overview
        case .issues:
            TaskIssuesView(task: task, store: store, state: state, actions: actions, draft: form.issue)
                .modifier(SessionGroupSurface())
        case .delivery:
            delivery
        case .reference:
            TaskReferenceView(task: task, tasks: tasks, state: state, draft: form.memo)
        }
    }

    // MARK: - Overview

    /// The sessions, then a line for each other tab saying what is in it.
    private var overview: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !task.workspaces.isEmpty {
                TaskSessionsView(task: task, store: store, state: state, actions: actions)
                    .modifier(SessionGroupSurface())
            }
            VStack(spacing: 0) {
                jumpRow(.issues, detail: issuesLine)
                CardDivider(leading: 12)
                jumpRow(.delivery, detail: deliveryLine)
                CardDivider(leading: 12)
                jumpRow(.reference, detail: Text(task.referenceLine(now: Date()) ?? TaskReferenceView.hint))
            }
            .modifier(SessionGroupSurface())
        }
    }

    private func jumpRow(_ tab: TaskDetailTab, detail: Text) -> some View {
        Button { state.show(tab, of: task) } label: {
            HStack(spacing: 8) {
                Text(Self.name(of: tab))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                    .fixedSize()
                detail
                    .font(.rowDetail)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(BellButtonStyle(radius: BellLayout.groupRadius))
        .help("切到「\(Self.name(of: tab))」")
    }

    private var issuesLine: Text {
        let open = task.openIssues.count
        if task.issues.isEmpty { return Text("暂无问题") }
        if open > 0 { return Text("\(open) 条待处理").foregroundStyle(Color.amberText) }
        return Text("\(task.issues.count) 条已处理")
    }

    /// The summary, the MR and the review rounds, in the order they happen.
    private var deliveryLine: Text {
        var parts: [Text] = []
        switch store.summaries.stages[task.id] {
        case .reading?, .writing?: parts.append(Text("正在生成小结"))
        case .failed?: parts.append(Text("小结生成失败").foregroundStyle(Color.bellRed))
        case nil: parts.append(Text(task.summary.isEmpty ? "还没有小结" : "小结已写好"))
        }
        if let mergeRequest = task.mergeRequest {
            let number = mergeRequest.number.map { "!\($0) " } ?? "MR "
            let status = switch mergeRequest.state {
            case .merged?: "已合并"
            case .closed?: "已关闭"
            case .opened?, nil: "待合并"
            }
            parts.append(Text(number + status))
        }
        let pending = task.reviews.count { !$0.isHandled }
        if pending > 0 {
            parts.append(Text("\(pending) 份评审待处理").foregroundStyle(Color.amberText))
        } else if !task.reviews.isEmpty {
            parts.append(Text("评审 \(task.reviews.count) 轮"))
        }
        return parts.dropFirst().reduce(parts[0]) { $0 + Text("，") + $1 }
    }

    // MARK: - Delivery

    /// The summary, folded outside the stages it matters in, then the review rounds.
    private var delivery: some View {
        VStack(alignment: .leading, spacing: 8) {
            TaskSummaryView(task: task, store: store, actions: actions,
                            fold: showsSummary ? RecordFold(isOpen: state.summaryOpen(of: task)) {
                                state.setSummaryOpen($0, of: task)
                            } : nil)
                .modifier(SessionGroupSurface())
            TaskReviewsView(task: task, tasks: tasks, actions: actions, state: state, draft: form.review)
                .modifier(SessionGroupSurface())
        }
    }

    /// Something to fold: a summary written, being written, or problems it left.
    private var showsSummary: Bool {
        !task.summary.isEmpty || store.summaries.stages[task.id] != nil
            || !(store.summaries.problems[task.id]?.isEmpty ?? true)
    }
}

/// The memos and milestones: what is kept to look up, the same in every stage.
private struct TaskReferenceView: View {
    let task: DevTask
    let tasks: TaskStore
    let state: PanelState

    @Binding var draft: String
    @State private var addingMilestone = false

    static let hint = "备忘与时间节点"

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

            TaskRecordRow(title: "时间节点") {
                if task.milestones.isEmpty && !addingMilestone {
                    Text("记录联调、提测或上线日期")
                }
            } actions: {
                RecordActionButton(title: addingMilestone ? "取消" : "添加日期",
                                   symbol: addingMilestone ? "xmark" : "plus") {
                    addingMilestone.toggle()
                }
                .accessibilityValue(addingMilestone ? "已展开" : "已收起")
            } content: {
                if addingMilestone || !task.milestones.isEmpty {
                    CardDivider(leading: 12)
                    VStack(alignment: .leading, spacing: 8) {
                        if addingMilestone {
                            AddMilestoneButtons(task: task, tasks: tasks) { addingMilestone = false }
                        }
                        TaskMilestonesView(task: task, tasks: tasks)
                    }
                    .padding(12)
                }
            }
            .modifier(SessionGroupSurface())
        }
    }
}

private extension DevTask {
    /// How many memos, and the coming milestone; nil while there is neither.
    func referenceLine(now: Date) -> String? {
        var parts: [String] = []
        if !memos.isEmpty { parts.append("备忘 \(memos.count) 条") }
        if let milestone = headlineMilestone(now: now) {
            parts.append("\(milestone.name) \(milestone.countdown(from: now))")
        } else if !milestones.isEmpty {
            parts.append("\(milestones.count) 个时间节点")
        }
        return parts.isEmpty ? nil : parts.joined(separator: "，")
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
