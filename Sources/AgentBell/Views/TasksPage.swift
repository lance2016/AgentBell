import BellCore
import SwiftUI

/// What a task page and the session menus can do with tasks.
struct TaskActions {
    /// A new task named after the session, with its workspace linked.
    let newTask: (Session) -> Void
    let link: (Session, UUID) -> Void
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
    let reveal: (String) -> Void
}

/// 开发任务: the tasks on the left, the picked one on the right. Too narrow for that, it
/// is the list, and a task's detail in its place once one is picked.
struct TasksPage: View {
    let store: SessionStore
    let state: PanelState
    let actions: TaskActions

    @FocusState private var addFocused: Bool
    @FocusState private var searchFocused: Bool
    @ViewState private var newTitle = ""
    /// The folder a session from 新建会话 starts in, picked in the capture pane.
    @ViewState private var captureFolder: String?

    private static let twoColumnWidth: CGFloat = 560
    private static let listWidth: CGFloat = 230
    /// Past this, lines get too long to read and controls drift far from their labels.
    private static let detailMaxWidth: CGFloat = 760

    private var tasks: TaskStore { store.tasks }

    private var shown: [DevTask] {
        DevTask.listOrder(tasks.tasks.filter { $0.matches(state.taskQuery) })
    }

    var body: some View {
        GeometryReader { geometry in
            let narrow = geometry.size.width < Self.twoColumnWidth
            Group {
                if !narrow {
                    HStack(spacing: 0) {
                        list.frame(width: Self.listWidth)
                        Rectangle().fill(BellLayout.hairline.opacity(0.6)).frame(width: 1)
                        if let capture = state.issueCapture {
                            capturePane(capture)
                        } else {
                            detailColumn(picked(in: shown), back: false)
                        }
                    }
                } else if let capture = state.issueCapture {
                    capturePane(capture)
                } else if let task = state.taskID.flatMap(tasks.task) {
                    detailColumn(task, back: true)
                } else {
                    list
                }
            }
            .onChange(of: narrow, initial: true) { _, narrow in state.tasksNarrow = narrow }
        }
        .onChange(of: state.addingTask, initial: true) { _, adding in
            addFocused = adding
            if !adding { newTitle = "" }
        }
    }

    /// Beside the list: the task picked, or the first one when the search hides it.
    private func picked(in shown: [DevTask]) -> DevTask? {
        shown.first { $0.id == state.taskID } ?? shown.first
    }

    // MARK: - List

    private var list: some View {
        let shown = shown
        let picked = state.tasksNarrow ? nil : picked(in: shown)?.id
        return VStack(spacing: 8) {
            searchField
            if state.addingTask { addField }
            ScrollView {
                TimelineView(.everyMinute) { context in
                    LazyVStack(alignment: .leading, spacing: 2) {
                        // `shown` is already in status order, so each status is one run.
                        ForEach(DevTask.Status.listOrder, id: \.self) { status in
                            let group = shown.filter { $0.status == status }
                            if !group.isEmpty {
                                sectionHeader(status, count: group.count)
                                ForEach(group) { task in
                                    TaskRow(task: task, query: state.taskQuery, picked: task.id == picked,
                                            now: context.date) {
                                        state.issueCapture = nil
                                        state.taskID = task.id
                                    }
                                }
                            }
                        }
                    }
                }
                if shown.isEmpty { emptyList }
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 12)
    }

    /// Where it stands, said once above its tasks, so the rows need not repeat it.
    private func sectionHeader(_ status: DevTask.Status, count: Int) -> some View {
        HStack(spacing: 6) {
            Text(status.title)
            Text("\(count)").monospacedDigit()
        }
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .padding(.top, 12)
        .padding(.bottom, 4)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("搜索任务、问题、项目或分支", text: Bindable(state).taskQuery)
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .accessibilityLabel("搜索任务、问题、项目或分支")
            if !state.taskQuery.isEmpty {
                Button {
                    state.taskQuery = ""
                    searchFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 8)
        .frame(height: BellLayout.controlHeight)
        .background(BellLayout.controlFill, in: RoundedRectangle(cornerRadius: BellLayout.controlRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: BellLayout.controlRadius, style: .continuous)
                .strokeBorder(searchFocused ? BellLayout.focusRing : .clear, lineWidth: 2)
        }
    }

    /// A title is all a task needs; the rest can come later.
    private var addField: some View {
        HStack(spacing: 6) {
            Image(systemName: "plus")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("任务标题，回车保存", text: $newTitle)
                .textFieldStyle(.plain)
                .focused($addFocused)
                .onSubmit {
                    guard let task = tasks.add(title: newTitle) else { return }
                    state.taskQuery = ""
                    state.addingTask = false
                    if !state.tasksNarrow { state.taskID = task.id }
                }
        }
        .padding(.horizontal, 8)
        .frame(height: BellLayout.controlHeight)
        .background(BellLayout.cardFill, in: RoundedRectangle(cornerRadius: BellLayout.controlRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: BellLayout.controlRadius, style: .continuous)
                .strokeBorder(addFocused ? BellLayout.focusRing : .clear, lineWidth: 2)
        }
        .help("回车保存，Esc 取消")
    }

    /// An issue that belongs to no task yet, where a task's detail would be: recording it
    /// makes a task of its own.
    private func capturePane(_ capture: IssueCapture) -> some View {
        let folder = capture.startsSession ? captureFolder ?? capture.project : capture.project
        let context = capture.startsSession
            ? "贴进要处理的内容。记下后建成一个新任务，并在所选目录开一个会话去处理。"
            : folder.map { "建成「\(ReviewPreference.displayName($0))」的新任务，以问题标题命名。" }
                ?? "建成一个新任务，以问题标题命名。"
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(capture.review ? "处理评审意见" : capture.startsSession ? "带着一段文字开会话" : "记一条问题")
                    .font(.panelHeader)
                    .accessibilityAddTraits(.isHeader)
                if capture.startsSession { folderPicker(folder) }
                if capture.review {
                    ReviewComposer(context: "贴进报告。报告的分支对得上一个进行中的任务时挂到它下面，否则建一个新任务；然后在所选目录开会话处理。",
                                   saveTitle: "开始处理", blocked: folder == nil, onSave: { text in
                        startReview(text, in: folder)
                    }, onCancel: {
                        state.issueCapture = nil
                        captureFolder = nil
                    })
                    .padding(12)
                    .modifier(SessionGroupSurface())
                } else {
                    IssueComposer(context: context, saveTitle: capture.startsSession ? "开始处理" : "记下",
                                  blocked: capture.startsSession && folder == nil,
                                  onSave: { issue, attachments in
                        let task = tasks.addTask(for: issue, attachments: attachments, project: folder)
                        state.openTask(task.id)
                        if capture.startsSession, let number = task.issues.first?.number {
                            actions.startIssues(task.id, [number])
                        }
                        captureFolder = nil
                    }, onCancel: {
                        state.issueCapture = nil
                        captureFolder = nil
                    })
                    .padding(12)
                    .modifier(SessionGroupSurface())
                }
            }
            .frame(maxWidth: Self.detailMaxWidth, alignment: .leading)
            // The margins of the session detail, so the two detail pages line up.
            .padding(.horizontal, BellLayout.inset + 4)
            .padding(.top, 12)
            .padding(.bottom, BellLayout.inset + 4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Hung on the open task on the report's branch when there is exactly one, else on a
    /// new task; then a session starts on it.
    private func startReview(_ text: String, in folder: String?) {
        let review = TaskReview(report: text, createdAt: Date())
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
        state.openTask(id)
        captureFolder = nil
        if let number { actions.startReview(id, number) }
    }

    /// Where the session starts: a known project, or any folder.
    private func folderPicker(_ folder: String?) -> some View {
        let pinned = store.pinnedProjects
        var seen: Set<String> = []
        let projects = (pinned + state.projects(store).map(\.id)).filter { seen.insert($0).inserted }
        return HStack(spacing: 8) {
            Text("目录").font(.rowDetail).foregroundStyle(.secondary)
            Menu {
                ForEach(projects, id: \.self) { path in
                    Button(ReviewPreference.menuTitle(path, among: projects)) { captureFolder = path }
                }
                if !projects.isEmpty { Divider() }
                Button("选择文件夹…") {
                    let panel = NSOpenPanel()
                    panel.title = "选择会话的工作目录"
                    panel.prompt = "选择"
                    panel.canChooseFiles = false
                    panel.canChooseDirectories = true
                    panel.allowsMultipleSelection = false
                    if panel.runModal() == .OK, let url = panel.url { captureFolder = url.path }
                }
            } label: {
                Text(folder.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "选择目录")
            }
            .fixedSize()
            .help("会话在这个目录里开始，新任务也记下它")
        }
    }

    private var emptyList: some View {
        let filtering = !state.taskQuery.trimmingCharacters(in: .whitespaces).isEmpty
        return Text(filtering ? "没有匹配的任务" : "还没有任务。点「新建任务」或「记问题」，或在会话详情里点「加入任务」。")
            .font(.rowDetail)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 96)
    }

    // MARK: - Detail

    @ViewBuilder private func detailColumn(_ task: DevTask?, back: Bool) -> some View {
        if let task {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if back { backButton }
                    TaskDetailView(task: task, store: store, state: state, actions: actions,
                                   focusTitle: state.taskToRename == task.id,
                                   didFocusTitle: { state.taskToRename = nil }) {
                        tasks.remove(task.id)
                        state.taskID = nil
                    }
                }
                .frame(maxWidth: Self.detailMaxWidth, alignment: .leading)
                .padding(.horizontal, BellLayout.inset + 4)
                .padding(.top, 12)
                .padding(.bottom, BellLayout.inset + 4)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .id(task.id)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView("没有选中的任务", systemImage: "checklist")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var backButton: some View {
        Button { state.taskID = nil } label: {
            HStack(spacing: 4) {
                Image(systemName: "chevron.left")
                Text("全部任务")
            }
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .frame(height: BellLayout.controlHeight)
        }
        .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
        .help("返回任务列表（Esc）")
        .padding(.leading, -6)
    }
}

private struct TaskRow: View {
    let task: DevTask
    let query: String
    let picked: Bool
    let now: Date
    let onPick: () -> Void

    private var matchedIssue: TaskIssue? {
        guard let issue = task.matchingIssue(query),
              !task.title.localizedStandardContains(query.trimmingCharacters(in: .whitespaces)) else { return nil }
        return issue
    }

    /// The projects it is in and what is left to deal with, or the issue a search found
    /// it by. The status is the section's.
    private var caption: String {
        if let issue = matchedIssue {
            return "问题：\(issue.title)"
        }
        var projects: [String] = []
        for name in task.workspaces.map(\.projectName) where !projects.contains(name) { projects.append(name) }
        var parts = [projects.isEmpty ? "未关联工作区" : projects.joined(separator: "、")]
        let open = task.openIssues.count
        if open > 0 { parts.append("\(open) 条待处理") }
        return parts.joined(separator: " · ")
    }

    /// The coming milestone first, red once it has passed.
    private var captionLine: Text {
        let rest = Text(caption).foregroundStyle(.secondary)
        guard matchedIssue == nil, let milestone = task.headlineMilestone(now: now) else { return rest }
        let overdue = milestone.daysLeft(from: now) < 0
        let lead = Text("\(milestone.name) · \(milestone.countdown(from: now))")
            .foregroundStyle(overdue ? Color.bellRed : .secondary)
        return lead + Text(" · ").foregroundStyle(.secondary) + rest
    }

    var body: some View {
        Button(action: onPick) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(task.title.isEmpty ? "未命名任务" : task.title)
                        .font(.rowTitle)
                        .foregroundStyle(task.status == .done ? .secondary : .primary)
                        .strikethrough(task.status == .done)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Text(now.relativeLabel(since: task.updatedAt))
                        .font(.rowTime)
                        .foregroundStyle(.tertiary)
                        .fixedSize()
                        .help("最近一次修改")
                }
                captionLine
                    .font(.rowDetail)
                    .lineLimit(1)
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

extension DevTask.Status {
    /// The order of the list's sections, as `DevTask.listOrder` sorts them.
    static let listOrder: [DevTask.Status] = [.inProgress, .todo, .done]

    var title: String {
        switch self {
        case .todo: "待做"
        case .inProgress: "进行中"
        case .done: "已完成"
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
        let open = DevTask.listOrder(tasks.tasks).filter { $0.status != .done && !$0.contains(sessionID: session.id) }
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
        }
    }
}
