import BellCore
import Foundation
import Observation
import SwiftUI

struct TaskFormDraft {
    var issue = IssueDraft()
    var memo = ""
    var review = ""
    /// A session's outcome being confirmed, by issue and by review round: kept until saved
    /// or dropped, whatever is closed or folded meanwhile.
    var issueOutcomes: [Int: String] = [:]
    var reviewOutcomes: [Int: String] = [:]
}

/// View state of the panel that is not session data: selection, the open detail, the
/// project picked in the sidebar, and the fold of closed sessions.
@MainActor
@Observable
final class PanelState {
    /// The picked terminal when it is too old for LUMO, with its version; checked
    /// each time the panel opens, so updating it clears the notice.
    var outdatedTerminal: (app: TerminalApp, version: String)?
    var selectedID: String?
    /// The selection is drawn once the list has the keyboard or the arrow keys moved it;
    /// until then ⌘I ignores it, and ⌘C draws it as it copies.
    private(set) var selectionShown = false
    var recentExpanded = false
    private(set) var needsAttentionOnly = false
    var collapsedProjects: Set<String> = []
    private(set) var searchVisible = false
    private(set) var isGlobalSearch = false
    private(set) var searchFocusRequest = 0
    private var selectionBeforeSearch: String?
    private var searchOrigin: (tasks: Bool, report: ReportPage?, tool: ToolPage?, detail: String?)?
    private(set) var taskSearchFocusRequest = false
    /// ⌘F on a feature page with its own search field.
    private(set) var pageSearchFocusRequest = 0
    private(set) var reportSearchFocusRequest = 0
    /// ⌘N on the requirements page: its 新建需求 opens.
    private(set) var requirementComposerRequest = 0
    private(set) var sessionListFocusRequest = 0
    /// ⌃Tab and ⌃⇧Tab add +1 or -1; the open session detail moves its tab by the change.
    private(set) var sessionTabCycle = 0

    func requestSessionListFocus() { sessionListFocusRequest &+= 1 }
    func cycleSessionTab(by offset: Int) { sessionTabCycle &+= offset }
    func hideSessionKeyboardSelection() { selectionShown = false }
    func showSelection() { selectionShown = selectedID != nil }

    func focusTaskSearch() {
        if tasksNarrow { showsNarrowTaskDetail = false }
        taskSearchFocusRequest = true
    }

    func didFocusTaskSearch() {
        taskSearchFocusRequest = false
    }

    func focusPageSearch() {
        pageSearchFocusRequest &+= 1
    }

    /// ⌘F on a report list. Not from a report or the new-report form, which ⌘F would leave.
    func focusReportSearch() -> Bool {
        guard reportPage != nil, !showsReportDetail else { return false }
        reportSearchFocusRequest &+= 1
        return true
    }
    private var expandedSidebarHistory: Set<String> = []
    /// The sidebar's 更早的项目 fold.
    var olderProjectsExpanded = false
    /// How many closed sessions each project's 已关闭 card shows.
    private var closedLimits: [String: Int] = [:]
    static let closedPageSize = 30
    var query = ""
    /// The 开发任务 page shows instead of sessions.
    private(set) var tasksVisible = false
    /// Last explicitly picked task, independent of showing list or detail in narrow mode.
    var taskID: UUID?
    var showsNarrowTaskDetail = false
    var taskQuery = ""
    var taskStatusFilter: DevTask.Status?
    var taskProjectFilter: String?
    var firstVisibleTask: UUID?

    func selectTask(_ id: UUID) {
        taskID = id
        showsNarrowTaskDetail = true
    }

    /// ↑ or ↓ in the task list: the task above or below the one picked, among those shown.
    /// Narrow, only the list's highlight moves; ↩ then opens it (`openPickedTask`).
    func moveTaskSelection(by offset: Int, in ids: [UUID], narrow: Bool) -> UUID? {
        guard !ids.isEmpty else { return nil }
        let current = (narrow ? taskID.flatMap { ids.contains($0) ? $0 : nil } : visibleTask(in: ids, narrow: false))
            .flatMap { ids.firstIndex(of: $0) }
        let next = ids[current.map { min(max($0 + offset, 0), ids.count - 1) } ?? 0]
        taskID = next
        return next
    }

    /// ↩ in the narrow task list: the highlighted task's detail in the list's place.
    func openPickedTask(in ids: [UUID]) -> Bool {
        guard let taskID, ids.contains(taskID) else { return false }
        showsNarrowTaskDetail = true
        return true
    }

    func visibleTask(in ids: [UUID], narrow: Bool) -> UUID? {
        let selected = taskID.flatMap { ids.contains($0) ? $0 : nil }
        if narrow { return showsNarrowTaskDetail ? selected : nil }
        return selected ?? ids.first
    }
    /// The quick-add field above the task list.
    var addingTask = false
    var newTaskTitle = ""

    func openTaskCreator() {
        if tasksNarrow { showsNarrowTaskDetail = false }
        addingTask = true
    }

    func requestRequirementComposer() {
        requirementComposerRequest &+= 1
    }

    func closeTaskCreator(saved: Bool = false, discard: Bool = false) {
        if saved || discard { newTaskTitle = "" }
        addingTask = false
    }
    /// Passing states on the tasks page kept in a view, such as picking issues or a memo
    /// opened: each registers how to put it away while open, so Esc closes it first.
    @ObservationIgnored private var taskDismissals: [UUID: () -> Void] = [:]

    func registerTaskDismissal(_ id: UUID, _ dismiss: (() -> Void)?) {
        taskDismissals[id] = dismiss
    }

    /// Puts away every passing state; false when none was open.
    func dismissTaskTransients() -> Bool {
        guard !taskDismissals.isEmpty else { return false }
        let dismissals = taskDismissals.values
        taskDismissals = [:]
        dismissals.forEach { $0() }
        return true
    }

    /// Recording an issue that belongs to no task yet: it becomes a task of its own.
    var issueCapture: IssueCapture?
    @ObservationIgnored private var captureDrafts: [IssueCapture: TaskCaptureDraft] = [:]

    func captureDraft(for capture: IssueCapture) -> TaskCaptureDraft {
        if let draft = captureDrafts[capture] { return draft }
        let draft = TaskCaptureDraft()
        captureDrafts[capture] = draft
        return draft
    }

    func closeIssueCapture(saved: Bool = false) {
        if saved, let issueCapture { captureDrafts.removeValue(forKey: issueCapture) }
        issueCapture = nil
    }
    /// The task whose detail shows the box for a new issue.
    var addingIssueTo: UUID?
    /// The task whose detail shows the box for a review report.
    var addingReviewTo: UUID?
    /// The task whose detail shows the box for a new memo.
    var addingMemoTo: UUID?
    var taskForms: [UUID: TaskFormDraft] = [:]
    var visibleTaskID: UUID?
    var reviewToOpen: TaskReviewSelection?
    /// Set by the page: one column, the list or a detail.
    var tasksNarrow = false
    /// Its title takes the focus when its detail shows.
    var taskToRename: UUID?
    /// The task whose name is being edited, the way a session's is (`RenameField`).
    var renamingTask: UUID?
    /// Edits to a task's next step or note not yet confirmed with ✅. Kept here, not
    /// in the view, so clicking elsewhere or opening another task loses nothing.
    var taskDrafts: [TaskDraftKey: String] = [:]
    /// The draft whose field has the focus, for ↩, ⌘↩ and Esc.
    var focusedDraft: TaskDraftKey?
    /// The field just confirmed, which flashes once to show it was saved.
    var savedDraft: TaskDraftKey?
    /// A field to put the cursor in once it shows, such as the title after 编辑.
    var draftToFocus: TaskDraftKey?
    /// The 代码审查 or 周报 page, shown instead of sessions.
    private(set) var reportPage: ReportPage?
    /// The pages showing their new-report form; each page keeps its own while away.
    private var composingPages: Set<ReportPage> = []
    var reportComposing: Bool { reportPage.map(composingPages.contains) ?? false }
    let reviewWorkspace = ReviewWindowState()
    /// Which list the 审查 page shows; kept while other pages are open.
    var reviewsSource = ReviewsSource.own
    let weeklyWorkspace = WeeklyWindowState()

    var reportRecordID: String? {
        switch reportPage {
        case .reviews: reviewWorkspace.selection.first
        case .weekly: weeklyWorkspace.selection.first
        case nil: nil
        }
    }

    var showsReportDetail: Bool { reportPage != nil && (reportComposing || reportRecordID != nil) }

    func openReportRecord(_ id: String, on page: ReportPage) {
        showReportPage(page)
        closeReportDetail()
        switch page {
        case .reviews: reviewWorkspace.selection = [id]
        case .weekly: weeklyWorkspace.selection = [id]
        }
    }

    func composeReport(on page: ReportPage, repository: String? = nil) {
        showReportPage(page)
        closeReportDetail()
        if page == .reviews, let repository { reviewWorkspace.repository = repository }
        composingPages.insert(page)
    }

    /// An MR to ready a review of, held while the form has another one not started.
    var pendingAssignedReview: String?

    /// 待我审查, with a new review of `url` ready to start when given. What the form holds
    /// for another review is replaced only with `replacing`; otherwise it is asked first.
    func reviewAssigned(_ url: String?, replacing: Bool = false) {
        reviewsSource = .assigned
        guard let url else {
            showReportPage(.reviews)
            return closeReportDetail()
        }
        let form = reviewWorkspace
        let message = form.message.trimmingCharacters(in: .whitespacesAndNewlines)
        if message != url {
            let drafted = !message.isEmpty || !form.focus.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if drafted && !replacing {
                showReportPage(.reviews)
                pendingAssignedReview = url
                return
            }
            form.message = url
            form.focus = ""
            form.repository = nil
        }
        form.selection = []
        composeReport(on: .reviews)
    }

    /// Back to the list of the page in view; the other page keeps what it shows.
    func closeReportDetail() {
        guard let reportPage else { return }
        composingPages.remove(reportPage)
        switch reportPage {
        case .reviews: reviewWorkspace.selection = []
        case .weekly: weeklyWorkspace.selection = []
        }
    }

    private(set) var toolPage: ToolPage?
    /// The tool page last open, where the narrow panel's single 工具 button returns.
    private(set) var lastToolPage = ToolPage.tools.first ?? .messages
    /// Counts the panel coming back on a feature's page, whose view stays where it was.
    private(set) var pageVisit = 0
    private(set) var toolProject: String?

    func selectToolProject(_ project: String?) { toolProject = project }
    /// A tab chosen explicitly stays selected while background status changes arrive.
    private var detailTabs: [UUID: TaskDetailTab] = [:]
    /// Each repository's summary folded or unfolded by hand, kept the same way.
    private var summaryFolds: [DeliveryKey: (stage: TaskStage, open: Bool)] = [:]

    var isFiltering: Bool { !searchTerm.isEmpty }

    func detailTab(of task: DevTask) -> TaskDetailTab {
        detailTabs[task.id] ?? task.stage.detailTab
    }

    func show(_ tab: TaskDetailTab, of task: DevTask) {
        detailTabs[task.id] = tab
    }

    /// ⌃Tab and ⌃⇧Tab: the next or previous tab of the task's detail, round the end.
    func cycleDetailTab(of task: DevTask, by offset: Int) {
        let tabs = TaskDetailTab.allCases
        guard let index = tabs.firstIndex(of: detailTab(of: task)) else { return }
        show(tabs[(index + offset + tabs.count) % tabs.count], of: task)
    }

    /// Closing an editor is not deletion; reopening the same form restores its draft.
    func cancelTaskForm(in task: DevTask) -> Bool {
        switch detailTab(of: task) {
        case .issues where addingIssueTo == task.id:
            addingIssueTo = nil
        case .delivery where addingReviewTo == task.id:
            addingReviewTo = nil
        case .reference where addingMemoTo == task.id:
            addingMemoTo = nil
        default:
            return false
        }
        return true
    }

    func summaryOpen(of task: DevTask, in repository: String) -> Bool {
        let stage = task.stage(of: repository)
        if let fold = summaryFolds[DeliveryKey(task: task.id, repository: repository)], fold.stage == stage {
            return fold.open
        }
        return stage.opensSummary
    }

    func setSummaryOpen(_ open: Bool, of task: DevTask, in repository: String) {
        summaryFolds[DeliveryKey(task: task.id, repository: repository)] = (task.stage(of: repository), open)
    }

    /// Results take the page's place while a search shows. Beside the sidebar only once
    /// something is typed: an empty field leaves the page as it was.
    var showsResults: Bool {
        searchVisible && isGlobalSearch
    }

    /// What the rows mark as matching, while a search shows.
    var highlightTerm: String? {
        searchVisible && isFiltering ? searchTerm : nil
    }

    private var searchTerm: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func matches(_ session: Session) -> Bool {
        let term = searchTerm
        guard !term.isEmpty else { return true }
        return [session.title, session.project.name, session.project.worktreeBranchLabel, session.workBranch].contains {
            $0?.localizedStandardContains(term) == true
        }
    }

    func isExpanded(_ project: String) -> Bool {
        searchVisible || !collapsedProjects.contains(project)
    }

    func toggle(_ project: String) {
        if collapsedProjects.remove(project) == nil {
            collapsedProjects.insert(project)
        }
    }

    func showSearch(global: Bool = true) {
        if !searchVisible {
            selectionBeforeSearch = selectedID
            searchOrigin = (tasksVisible, reportPage, toolPage, detailID)
        }
        if global {
            detailID = nil
            tasksVisible = false
            reportPage = nil
            toolPage = nil
        }
        selectionShown = false
        isGlobalSearch = global
        searchVisible = true
        searchFocusRequest &+= 1
        selectedID = nil
    }

    func closeSearch(restorePage: Bool = false) {
        guard searchVisible else { return }
        searchVisible = false
        selectionShown = false
        isGlobalSearch = false
        query = ""
        selectedID = selectionBeforeSearch
        selectionBeforeSearch = nil
        if restorePage, let origin = searchOrigin {
            tasksVisible = origin.tasks
            reportPage = origin.report
            // A tool page turned off in Settings while searching is not reopened.
            toolPage = origin.tool.flatMap { ToolVisibility.shared.isShown($0) ? $0 : nil }
            detailID = origin.detail
        }
        searchOrigin = nil
    }

    /// Claude Code is found but its sessions not read yet: until then the restored ones
    /// all look closed, so the page waits rather than show a wrong list or empty state.
    func awaitsFirstPoll(_ store: SessionStore) -> Bool {
        guard case .ready = store.claude else { return false }
        return !store.tracker.hasPolled && !store.listFailed
    }

    /// The closed sessions global search finds: the ones LUMO saw close and, once something
    /// is typed, the ones only Claude Code's files hold, as far as they have been read.
    func closedResults(_ store: SessionStore) -> [Session] {
        let seen = PanelLayout.listed(store.tracker.recent).filter { matches($0) }
        guard isFiltering else { return seen }
        let known = Set(store.tracker.recent.map(\.id)).union(store.tracker.live.keys)
        let saved = searchableHistory(store).compactMap { entry -> Session? in
            guard !known.contains(entry.file.id), var session = store.history.session(entry) else { return nil }
            session.alias = store.tracker.titles[entry.file.id]
            return matches(session) ? session : nil
        }
        return (seen + saved).sorted { ($0.endedAt ?? .distantPast) > ($1.endedAt ?? .distantPast) }
    }

    /// Claude Code's saved sessions that global search reads: the projects the sidebar
    /// would list, as for 更早的项目.
    func searchableHistory(_ store: SessionStore) -> [SessionHistory.Entry] {
        store.history.projects.values
            .filter { PanelLayout.isAutomaticProject($0.id) || store.pinnedProjects.contains($0.id) }
            .flatMap(\.entries)
    }

    func canBrowse(_ store: SessionStore) -> Bool {
        guard case .ready = store.claude else { return false }
        return !store.liveSessions.isEmpty || !store.tracker.recent.isEmpty || !store.history.projects.isEmpty
            || (!store.listFailed && store.hooks.connection != .notConnected)
    }
    /// The session whose detail is showing instead of the list.
    var detailID: String?
    /// The session whose detail has its title open for editing.
    var renamingID: String?
    /// The session waiting for "关闭会话" to be confirmed.
    var closingID: String?
    var terminalFallback: (sessionID: String, pid: pid_t?)?
    /// The project the sidebar shows; the first one when nil or gone.
    var pickedProject: String?
    /// The session a bubble, notification or shortcut went to while the panel was away:
    /// the next opening lands on it instead of the pinned project, once.
    var focusOnShow: String?
    /// A row whose second line temporarily reads a message, like "已复制恢复命令", or why
    /// something failed.
    private(set) var feedback: (id: String, text: String, failed: Bool)?

    @ObservationIgnored private var feedbackReset: Task<Void, Never>?

    func detailSession(_ store: SessionStore) -> Session? {
        detailID.flatMap { session($0, in: store) }
    }

    /// A session whose detail can show: open, recently closed, or in the closed history.
    func session(_ id: String, in store: SessionStore) -> Session? {
        store.tracker.live[id] ?? store.tracker.recent.first { $0.id == id } ?? store.history.sessions[id]
    }

    func attentionSessions(_ store: SessionStore) -> [Session] {
        let sessions = store.liveSessions.filter { $0.state == .waiting || $0.state == .failed }
        return PanelLayout.attentionOrder(sessions)
    }

    /// 待处理 narrowed to 等你 or 出错; nil for both.
    var attentionFilter: RoundState?

    /// What 待处理 shows. The filter only counts while both kinds are there: with one
    /// kind left there is nothing to narrow, and nothing is hidden behind a stale choice.
    func shownAttentionSessions(_ store: SessionStore) -> [Session] {
        let all = attentionSessions(store)
        guard let filter = attentionFilter, Self.canFilter(all) else { return all }
        return all.filter { $0.state == filter }
    }

    static func canFilter(_ attention: [Session]) -> Bool {
        attention.contains { $0.state == .waiting } && attention.contains { $0.state == .failed }
    }

    func showAttention(_ show: Bool, _ store: SessionStore) {
        detailID = nil
        closeSearch()
        tasksVisible = false
        reportPage = nil
        toolPage = nil
        needsAttentionOnly = show
        attentionFilter = nil
        selectFirst(store)
    }

    func showTasks(_ show: Bool) {
        detailID = nil
        closeSearch()
        needsAttentionOnly = false
        reportPage = nil
        toolPage = nil
        tasksVisible = show
        addingTask = false
        issueCapture = nil
        addingIssueTo = nil
        addingReviewTo = nil
        addingMemoTo = nil
        reviewToOpen = nil
    }

    /// The tasks page with the box for a new issue open, for a project when given. With
    /// `startsSession`, a session starts on it once it is recorded.
    /// With `review`, it takes a review report instead and always starts a session on it.
    func captureIssue(project: String?, startsSession: Bool = false, review: Bool = false) {
        showTasks(true)
        issueCapture = IssueCapture(project: project, startsSession: startsSession || review, review: review)
    }

    /// Opens 代码审查 or 周报, or with nil goes back to the sessions. Back on a page, the
    /// report left open there shows again; asked for the page already in view, its list.
    func showReportPage(_ page: ReportPage?) {
        if page == reportPage { closeReportDetail() }
        detailID = nil
        closeSearch()
        needsAttentionOnly = false
        tasksVisible = false
        toolPage = nil
        reportPage = page
    }

    func showToolPage(_ page: ToolPage?, _ store: SessionStore) {
        if page != nil && toolPage == nil {
            toolProject = currentProject(store)
            showTasks(false)
        }
        if let page, page.isTool { lastToolPage = page }
        toolPage = page
    }

    /// The conversation open on the 消息 page, by its id; nil shows the list alone.
    var conversationID: String?
    /// What each conversation holds unsent, by its id: kept while the page is away.
    var chatDrafts: [String: ChatDraft] = [:]
    /// Bumped when ⌘V on the 消息 page holds a picture, which the conversation takes.
    var chatPasteRequest = 0

    /// The requirement open on the 需求 page; nil shows the list alone.
    var requirementID: UUID?
    /// The 需求 list's scope, grouping and search, kept while other pages are open.
    var requirementList = RequirementListState()
    /// What was typed in the 新建需求 sheets and not added yet.
    var requirementDrafts = RequirementDrafts()
    /// The 需求 page is too narrow for the list and a requirement side by side.
    var requirementsNarrow = false

    func openRequirement(_ id: UUID, _ store: SessionStore) {
        showToolPage(.requirements, store)
        requirementID = id
    }

    /// The 消息 page, on one conversation when given.
    func showMessages(conversation: String?, _ store: SessionStore) {
        showToolPage(.messages, store)
        if let conversation { conversationID = conversation }
    }

    /// Opens one task, its title ready to edit when it was just made from a session.
    func openTask(_ id: UUID, focusTitle: Bool = false) {
        showTasks(true)
        taskQuery = ""
        taskStatusFilter = nil
        taskProjectFilter = nil
        selectTask(id)
        taskToRename = focusTitle ? id : nil
    }

    func projects(_ store: SessionStore) -> [ProjectEntry] {
        PanelLayout.projects(live: store.liveSessions, recent: store.tracker.recent, pinned: store.pinnedProjects)
    }

    func pickedEntry(_ store: SessionStore) -> ProjectEntry? {
        let projects = projects(store)
        return projects.first { $0.id == pickedProject }
            ?? olderProjects(store).first { $0.id == pickedProject }
            ?? projects.first
    }

    /// Where 新建会话 and ⌘N start a session: the open detail's project, else the project
    /// shown (the sidebar's pick, or the selected row's in the list). Nil where the page
    /// shows no one project, such as search, 待处理 or the tasks.
    func currentProject(_ store: SessionStore) -> String? {
        if let detail = detailSession(store) { return detail.project.root }
        if toolPage != nil { return toolProject }
        guard canBrowse(store), !tasksVisible, reportPage == nil, !showsResults, !needsAttentionOnly else { return nil }
        if PanelStyle.current == .sidebar { return pickedEntry(store)?.id }
        return selectableSessions(store).first { $0.id == selectedID }?.project.root
    }

    /// Projects with sessions saved on disk but none open or closed lately, the latest
    /// first. One taken off the list stays off until it has a newer session.
    func olderProjects(_ store: SessionStore) -> [ProjectEntry] {
        let listed = Set(projects(store).map(\.id))
        return store.history.projects.values
            .filter {
                (PanelLayout.isAutomaticProject($0.id) || store.pinnedProjects.contains($0.id))
                    && !listed.contains($0.id)
                    && $0.latest > (store.hiddenProjects[$0.id] ?? .distantPast)
            }
            .sorted { $0.latest > $1.latest }
            .map { ProjectEntry(id: $0.id, name: $0.name, live: [], closed: []) }
    }

    /// A project's closed sessions, newest first: the ones LUMO saw close and the
    /// ones only Claude Code's files hold, so they stay until Claude Code deletes them.
    func closedItems(_ entry: ProjectEntry, _ store: SessionStore) -> [SessionHistory.Closed] {
        let saved = store.history.entries(entry.id, excluding: Set(entry.live.map(\.id)))
        let items = SessionHistory.closed(seen: entry.closed, saved: saved)
        guard isFiltering else { return items }
        return items.filter { item in
            switch item {
            case .seen(let session): return matches(session)
            case .saved(let entry):
                if var session = store.history.session(entry) {
                    session.alias = store.tracker.titles[entry.file.id]
                    return matches(session)
                }
                // An unread title cannot be ruled out. Read the normal page at a time.
                return true
            }
        }
    }

    /// What the 已关闭 card lists: a page at a time, and nothing while it is folded.
    func closedPage(_ items: [SessionHistory.Closed], of entry: ProjectEntry) -> [SessionHistory.Closed] {
        showsClosed(entry) ? Array(items.prefix(closedLimit(entry.id))) : []
    }

    /// The page's sessions read so far, with the names given in LUMO, which a saved
    /// file does not know.
    func closedSessions(_ page: [SessionHistory.Closed], _ store: SessionStore) -> [Session] {
        page.compactMap { item in
            switch item {
            case .seen(let session):
                return session
            case .saved(let entry):
                guard var session = store.history.session(entry) else { return nil }
                session.alias = store.tracker.titles[session.id]
                return session
            }
        }
    }

    func closedLimit(_ project: String) -> Int { closedLimits[project] ?? Self.closedPageSize }

    func showMoreClosed(_ project: String) {
        closedLimits[project] = closedLimit(project) + Self.closedPageSize
    }

    /// A project with nothing open shows its closed sessions without a click.
    func showsClosed(_ entry: ProjectEntry) -> Bool {
        isFiltering || entry.live.isEmpty || expandedSidebarHistory.contains(entry.id)
    }

    func toggleHistory(for project: String) {
        if expandedSidebarHistory.remove(project) == nil {
            expandedSidebarHistory.insert(project)
        }
    }

    func preserveSelection(afterSwitchTo style: PanelStyle, _ store: SessionStore) {
        guard !searchVisible, let selectedID,
              let session = store.tracker.live[selectedID] ?? store.tracker.recent.first(where: { $0.id == selectedID })
        else { return }
        switch style {
        case .list:
            if session.isEnded {
                recentExpanded = true
            } else {
                collapsedProjects.remove(session.project.root)
            }
        case .sidebar:
            pickedProject = session.project.root
            if session.isEnded { expandedSidebarHistory.insert(session.project.root) }
        }
    }

    /// Rows in display order, which is also keyboard order.
    func selectableSessions(_ store: SessionStore) -> [Session] {
        if toolPage != nil || tasksVisible || reportPage != nil { return [] }
        if showsResults {
            return PanelLayout.groups(store.liveSessions.filter { matches($0) }, pinned: store.pinnedProjects).flatMap(\.sessions)
                + closedResults(store)
        }
        if needsAttentionOnly { return shownAttentionSessions(store).filter { matches($0) } }
        switch PanelStyle.current {
        case .list:
            let live = PanelLayout.groups(store.liveSessions.filter { matches($0) }, pinned: store.pinnedProjects)
                .filter { isExpanded($0.id) }.flatMap(\.sessions)
            return recentExpanded || searchVisible
                ? live + PanelLayout.listed(store.tracker.recent).filter { matches($0) }
                : live
        case .sidebar:
            guard let entry = pickedEntry(store) else { return [] }
            return entry.live.filter { matches($0) }
                + closedSessions(closedPage(closedItems(entry, store), of: entry), store).filter { matches($0) }
        }
    }

    /// The panel opens on the list: on the session a bubble last went to, otherwise on the
    /// topmost pinned project, or the one looked at last, with focus on its first waiting
    /// session, otherwise its first row.
    func resetSelection(_ store: SessionStore) {
        detailID = nil
        terminalFallback = nil
        selectionShown = false
        closeSearch()
        tasksVisible = false
        reportPage = nil
        toolPage = nil
        addingTask = false
        issueCapture = nil
        addingIssueTo = nil
        addingReviewTo = nil
        addingMemoTo = nil
        reviewToOpen = nil
        let target = focusOnShow.flatMap { id in
            store.tracker.live[id] ?? store.tracker.recent.first { $0.id == id }
        }
        focusOnShow = nil
        if let target {
            focus(on: target, store)
            return
        }
        pickedProject = PanelLayout.openingProject(projects(store), pinned: store.pinnedProjects, last: pickedProject)
        selectFirst(store)
    }

    /// Put away this recently, the popover comes back where it was rather than on the list.
    static let keepPlaceInterval: TimeInterval = 5 * 60

    /// Whether the popover, put away at `hiddenAt`, opens again where it was: always with
    /// a task form or an unconfirmed edit up, which the list would hide, else for a while.
    func keepsPlace(hiddenAt: Date, now: Date = .now) -> Bool {
        let unsavedTaskWork = tasksVisible && (addingTask || issueCapture != nil || addingIssueTo != nil
            || addingReviewTo != nil || addingMemoTo != nil || !taskDrafts.isEmpty)
        return unsavedTaskWork || now.timeIntervalSince(hiddenAt) < Self.keepPlaceInterval
    }

    /// The panel opens again: on the list as `resetSelection` says, or where it was. A
    /// session a bubble or notification asked for meanwhile shows either way.
    /// - Returns: whether the page changed, so the list should take the keyboard.
    @discardableResult
    func reopen(_ store: SessionStore, keepingPlace: Bool) -> Bool {
        // The 密钥 page's vault locked when the panel went away; back on it, it asks again.
        defer { if case .feature = toolPage { pageVisit &+= 1 } }
        guard keepingPlace else {
            resetSelection(store)
            return true
        }
        guard let id = focusOnShow else { return false }
        focusOnShow = nil
        guard let target = store.tracker.live[id] ?? store.tracker.recent.first(where: { $0.id == id }) else { return false }
        focus(on: target, store)
        return true
    }

    /// Shows one session in its place: its project picked, its row selected.
    func focus(on session: Session, _ store: SessionStore) {
        selectionShown = false // External focus does not explicitly choose a keyboard row.
        if detailID != session.id { detailID = nil }
        closeSearch()
        needsAttentionOnly = false
        tasksVisible = false
        reportPage = nil
        toolPage = nil
        selectedID = session.id
        preserveSelection(afterSwitchTo: PanelStyle.current, store)
    }

    /// A click in the sidebar always lands on that project's sessions, also from a
    /// session's detail or from search.
    func pick(project: String, _ store: SessionStore) {
        detailID = nil
        closeSearch()
        needsAttentionOnly = false
        tasksVisible = false
        reportPage = nil
        toolPage = nil
        pickedProject = project
        selectFirst(store)
    }

    private func selectFirst(_ store: SessionStore) {
        selectionShown = false
        let rows = selectableSessions(store)
        selectedID = (rows.first { $0.state == .waiting && !$0.isEnded } ?? rows.first)?.id
    }

    /// ↩ or ↓ in the search field: the list takes the keyboard with its first match picked
    /// and shown, so the arrows and ↩ carry on from there.
    func enterSessionList(visible rows: [Session]) -> Bool {
        guard let first = rows.first else { return false }
        selectedID = first.id
        selectionShown = true
        requestSessionListFocus()
        return true
    }

    func moveSelection(by offset: Int, visible rows: [Session]) {
        guard !rows.isEmpty else { return }
        // The first press shows where the selection already is.
        if !selectionShown && rows.contains(where: { $0.id == selectedID }) {
            selectionShown = true
            return
        }
        selectionShown = true
        let current = rows.firstIndex { $0.id == selectedID }
        let next = current.map { min(max($0 + offset, 0), rows.count - 1) } ?? 0
        selectedID = rows[next].id
    }

    func feedbackText(for id: String) -> String? {
        feedback?.id == id ? feedback?.text : nil
    }

    func feedbackFailed(for id: String) -> Bool {
        feedback?.id == id && feedback?.failed == true
    }

    /// A failure stays long enough to be read and is read out, since the row it is on may
    /// not be where the user looks.
    func showFeedback(_ text: String, for id: String, failed: Bool = false) {
        feedback = (id, text, failed)
        if failed { AccessibilityNotification.Announcement(text).post() }
        feedbackReset?.cancel()
        feedbackReset = Task {
            try? await Task.sleep(for: .seconds(failed ? 4 : 1.5))
            guard !Task.isCancelled else { return }
            feedback = nil
        }
    }
}

/// The pages beside the sessions that are the same in every project: 消息 and 需求, then
/// the tools. Neither of the first two is a tool, but they come and go the way tools do.
enum ToolPage: Hashable {
    case messages
    case requirements
    case stats
    /// A page a feature brings, by its id; see Features.swift.
    case feature(String)

    static var allCases: [ToolPage] {
        [.messages, .requirements, .stats] + Features.pages.map { .feature($0.id) }
    }

    /// Stored while the page is off in Settings › 工具.
    var id: String {
        switch self {
        case .messages: "messages"
        case .requirements: "requirements"
        case .stats: "stats"
        case let .feature(id): id
        }
    }

    var title: String {
        switch self {
        case .messages: "消息"
        case .requirements: "需求"
        case .stats: "数据"
        case let .feature(id): Features.page(id)?.title ?? id
        }
    }

    var symbol: String {
        switch self {
        case .messages: "bubble.left.and.bubble.right"
        case .requirements: "list.bullet.clipboard"
        case .stats: "chart.bar.xaxis"
        case let .feature(id): Features.page(id)?.symbol ?? "questionmark.square"
        }
    }

    /// The sidebar's tooltip.
    var note: String {
        switch self {
        case .messages: "和局域网里的同事发消息"
        case .requirements: "手工录入、文件导入和飞书里提来的需求，记清来源，转成开发任务"
        case .stats: "每周、每月用 AI 开发的数据：提问、会话、并行、作息和 token"
        case let .feature(id): Features.page(id)?.note ?? ""
        }
    }

    /// 消息, 需求 and 数据 are pages of their own; the rest are tools.
    var isTool: Bool { self != .messages && self != .requirements && self != .stats }

    /// The tools, under their own heading and behind the narrow panel's 工具 button.
    static var tools: [ToolPage] { allCases.filter(\.isTool) }
}

/// The pages listing what LUMO ran in the background; reading one is in its window.
/// The 审查 page's lists: one's own reviews, the MRs waiting on one, and the reports
/// colleagues sent.
enum ReviewsSource {
    case own
    case assigned
    case incoming
}

enum ReportPage {
    case reviews
    case weekly

    var title: String {
        switch self {
        case .reviews: "代码审查"
        case .weekly: "周报"
        }
    }

    /// The name on the list footer's button, where room is short.
    var shortTitle: String {
        switch self {
        case .reviews: "审查"
        case .weekly: "周报"
        }
    }

    var symbol: String {
        switch self {
        case .reviews: "text.magnifyingglass"
        case .weekly: "calendar"
        }
    }

    /// What the page holds, for its button's help.
    var note: String {
        switch self {
        case .reviews: "代码审查：进行中的审查和已保存的报告"
        case .weekly: "周报：整理本周、上周或一个月的工作，写好的报告可以修改"
        }
    }
}

/// Where an issue recorded on its own comes from.
@MainActor
@Observable
final class TaskCaptureDraft {
    var issue = IssueDraft()
    var review = ""
    var folder: String?
    var task: UUID?
}

struct IssueCapture: Hashable {
    /// The project it was recorded for, whose directory the new task gets.
    let project: String?
    /// From 新建会话: a session starts on the issue right away.
    var startsSession = false
    /// A review report, not an issue: it is hung on the task its branch belongs to, or a
    /// new one, and a session starts on it.
    var review = false
}

/// One of a task's longer texts, where ↩ starts a new line and ⌘↩ confirms.
struct TaskDraftKey: Hashable {
    enum Field: Hashable {
        case nextStep, note
    }

    let task: UUID
    let field: Field
}

extension PanelState {
    /// Opens the field for editing with the cursor in it; an edit already waiting is kept.
    func beginDraft(_ key: TaskDraftKey, from text: String) {
        if taskDrafts[key] == nil { taskDrafts[key] = text }
        draftToFocus = key
    }

    /// Writes the draft into the task.
    func commitDraft(_ key: TaskDraftKey, to tasks: TaskStore) {
        guard let text = taskDrafts.removeValue(forKey: key) else { return }
        tasks.update(key.task) { current in
            var next = current
            switch key.field {
            case .nextStep: next.nextStep = text.trimmingCharacters(in: .whitespacesAndNewlines)
            case .note: next.note = text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return next
        }
        if focusedDraft == key { focusedDraft = nil }
        savedDraft = key
    }

    func cancelDraft(_ key: TaskDraftKey) {
        taskDrafts[key] = nil
        if focusedDraft == key { focusedDraft = nil }
    }
}

