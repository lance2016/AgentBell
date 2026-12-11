import BellCore
import Foundation
import Testing
@testable import Lumo

@MainActor
struct WorkspaceNavigationTests {
    @Test func closingGlobalSearchRestoresTaskAndFilter() {
        let nav = PanelState()
        let id = UUID()
        nav.openTask(id)
        nav.taskQuery = "只找这个"
        nav.selectedID = "selection-before-search"

        nav.showSearch()
        nav.query = "另一个关键词"
        #expect(nav.showsResults)
        #expect(!nav.tasksVisible)
        nav.closeSearch(restorePage: true)

        #expect(!nav.showsResults)
        #expect(nav.tasksVisible)
        #expect(nav.taskID == id)
        #expect(nav.taskQuery == "只找这个")
        #expect(nav.query.isEmpty)
        #expect(nav.selectedID == "selection-before-search")
    }

    @Test func filteringThenResizingDoesNotOpenAHiddenTask() {
        let nav = PanelState()
        let chosen = UUID()
        let filteredMatch = UUID()
        nav.selectTask(chosen)
        nav.taskStatusFilter = .inProgress
        nav.taskProjectFilter = "qa-project"
        nav.firstVisibleTask = filteredMatch

        #expect(nav.visibleTask(in: [chosen, filteredMatch], narrow: true) == chosen)
        #expect(nav.visibleTask(in: [filteredMatch], narrow: false) == filteredMatch)
        #expect(nav.visibleTask(in: [filteredMatch], narrow: true) == nil)
        #expect(nav.visibleTask(in: [], narrow: false) == nil)

        nav.showsNarrowTaskDetail = false
        #expect(nav.visibleTask(in: [chosen, filteredMatch], narrow: true) == nil)
        #expect(nav.visibleTask(in: [chosen, filteredMatch], narrow: false) == chosen)
        #expect(nav.firstVisibleTask == filteredMatch)
        #expect(nav.taskStatusFilter == .inProgress)
        #expect(nav.taskProjectFilter == "qa-project")
    }

    @Test func pressingEscapeInTaskFormsKeepsTypedContent() {
        let nav = PanelState()
        let task = DevTask(title: "QA task", createdAt: .distantPast)
        nav.taskForms[task.id] = TaskFormDraft(issue: IssueDraft(text: "issue"), memo: "memo", review: "review")
        nav.addingIssueTo = task.id
        nav.addingReviewTo = task.id
        nav.addingMemoTo = task.id

        let tabs: [TaskDetailTab] = [.issues, .delivery, .reference]
        for tab in tabs {
            nav.show(tab, of: task)
            #expect(nav.cancelTaskForm(in: task))
            #expect(!nav.cancelTaskForm(in: task))
        }
        #expect(nav.taskForms[task.id]?.issue.text == "issue")
        #expect(nav.taskForms[task.id]?.memo == "memo")
        #expect(nav.taskForms[task.id]?.review == "review")
    }

    @Test func quickCaptureDraftSurvivesClosingAndIsClearedOnlyOnSave() throws {
        let nav = PanelState()
        nav.captureIssue(project: "qa-project")
        let capture = try #require(nav.issueCapture)
        nav.captureDraft(for: capture).issue.text = "unsaved repro"

        nav.closeIssueCapture()
        #expect(nav.issueCapture == nil)
        nav.captureIssue(project: "other-project")
        let otherCapture = try #require(nav.issueCapture)
        #expect(nav.captureDraft(for: otherCapture).issue.text.isEmpty)

        nav.captureIssue(project: "qa-project")
        #expect(nav.captureDraft(for: capture).issue.text == "unsaved repro")
        nav.closeIssueCapture(saved: true)
        #expect(nav.captureDraft(for: capture).issue.text.isEmpty)
    }

    @Test func enterFromSearchActivatesExactlyTheVisibleSessionSelectedByID() {
        let nav = PanelState()
        let old = session("same-name-other-project", root: "/fixtures/alpha")
        let selected = session("same-name-right-worktree", root: "/fixtures/beta")
        let available = [old, selected]

        nav.showSearch()
        nav.query = "beta"
        let shown = available.filter(nav.matches)
        #expect(shown.map(\.id) == [selected.id])
        var jumps: [Session] = []
        nav.selectedID = selected.id
        #expect(!nav.handleSessionListKey(.open, focused: true, visible: shown, using: { jumps.append($0) }))
        #expect(!nav.handleSessionListKey(.next, focused: false, visible: shown, using: { jumps.append($0) }))
        #expect(!nav.selectionShown)

        #expect(nav.handleSessionListKey(.next, focused: true, visible: shown, using: { jumps.append($0) }))
        #expect(nav.selectionShown)
        #expect(!nav.handleSessionListKey(.open, focused: false, visible: shown, using: { jumps.append($0) }))
        #expect(!nav.handleSessionListKey(.open, focused: true, visible: [old], using: { jumps.append($0) }))
        #expect(jumps.isEmpty)
        #expect(nav.handleSessionListKey(.open, focused: true, visible: shown, using: { jumps.append($0) }))
        #expect(jumps.map(\.cwd) == [selected.cwd])

        nav.hideSessionKeyboardSelection()
        #expect(!nav.handleSessionListKey(.open, focused: true, visible: shown, using: { jumps.append($0) }))
    }

    @Test func returnInSearchFieldHandsTheKeyboardToTheFirstMatch() {
        let nav = PanelState()
        let first = session("first-match", root: "/fixtures/alpha")
        let second = session("second-match", root: "/fixtures/beta")
        let request = nav.sessionListFocusRequest

        #expect(!nav.enterSessionList(visible: []))
        #expect(nav.sessionListFocusRequest == request)

        #expect(nav.enterSessionList(visible: [first, second]))
        #expect(nav.selectedID == first.id)
        #expect(nav.selectionShown)
        #expect(nav.sessionListFocusRequest != request)

        var jumps: [Session] = []
        #expect(nav.handleSessionListKey(.open, focused: true, visible: [first, second], using: { jumps.append($0) }))
        #expect(jumps.map(\.id) == [first.id])
    }

    @Test func arrowsMoveThroughShownTasksAndReturnOpensOneWhenNarrow() {
        let nav = PanelState()
        let ids = [UUID(), UUID(), UUID()]

        #expect(nav.moveTaskSelection(by: 1, in: [], narrow: false) == nil)
        // Wide: the detail already shows the first task, so ↓ goes to the second.
        #expect(nav.moveTaskSelection(by: 1, in: ids, narrow: false) == ids[1])
        #expect(nav.moveTaskSelection(by: 5, in: ids, narrow: false) == ids[2])
        #expect(nav.moveTaskSelection(by: -1, in: ids, narrow: false) == ids[1])
        // A task the filter hides is not a place to move from.
        nav.taskID = UUID()
        #expect(nav.moveTaskSelection(by: -1, in: ids, narrow: false) == ids[0])

        // Narrow: nothing is picked yet, so the first press lands on the first task,
        // and only ↩ opens it.
        nav.taskID = nil
        nav.showsNarrowTaskDetail = false
        #expect(nav.moveTaskSelection(by: 1, in: ids, narrow: true) == ids[0])
        #expect(!nav.showsNarrowTaskDetail)
        #expect(nav.moveTaskSelection(by: 1, in: ids, narrow: true) == ids[1])
        #expect(nav.openPickedTask(in: ids))
        #expect(nav.showsNarrowTaskDetail)
        #expect(!nav.openPickedTask(in: [ids[0]]))
    }

    @Test func reportRecordAndComposerReturnToTheirOwnWorkspaceLists() {
        let nav = PanelState()
        nav.openReportRecord("review-id", on: .reviews)
        #expect(nav.reportPage == .reviews)
        #expect(nav.reportRecordID == "review-id")
        #expect(nav.showsReportDetail)

        nav.showSearch()
        #expect(!nav.showsReportDetail)
        nav.closeSearch(restorePage: true)
        #expect(nav.reportRecordID == "review-id")

        nav.closeReportDetail()
        #expect(nav.reportPage == .reviews)
        #expect(!nav.showsReportDetail)

        nav.composeReport(on: .weekly)
        #expect(nav.reportPage == .weekly)
        #expect(nav.reportComposing)
        #expect(nav.showsReportDetail)
        nav.closeReportDetail()
        #expect(nav.reportPage == .weekly)
        #expect(!nav.showsReportDetail)
    }

    @Test func newTaskTitleSurvivesEscapeAndNavigationUntilSavedOrDiscarded() {
        let nav = PanelState()
        nav.showTasks(true)
        nav.openTaskCreator()
        nav.newTaskTitle = "unfinished title"
        nav.closeTaskCreator()
        #expect(!nav.addingTask)
        nav.showTasks(false)
        nav.showTasks(true)
        nav.openTaskCreator()
        #expect(nav.addingTask)
        #expect(nav.newTaskTitle == "unfinished title")

        nav.closeTaskCreator(discard: true)
        #expect(nav.newTaskTitle.isEmpty)
        nav.openTaskCreator()
        nav.newTaskTitle = "finished title"
        nav.closeTaskCreator(saved: true)
        #expect(!nav.addingTask)
        #expect(nav.newTaskTitle.isEmpty)
    }

    @Test func taskSplitKeyboardStepsRespectAvailableWidthAndDetailMinimum() {
        #expect(TaskSplitLayout.adjusted(260, by: TaskSplitLayout.step, total: 900) == 284)
        #expect(TaskSplitLayout.adjusted(420, by: -TaskSplitLayout.step, total: 640) == 246)
        #expect(TaskSplitLayout.adjusted(260, by: TaskSplitLayout.step, total: 640) == 270)
        #expect(TaskSplitLayout.adjusted(200, by: -TaskSplitLayout.step, total: 640) == 200)
    }

    @Test func taskSplitListGrowsWithLargeWindowsUpToItsCap() {
        #expect(TaskSplitLayout.clamped(900, total: 1000) == 420)
        #expect(abs(TaskSplitLayout.clamped(900, total: 1400) - 490) < 0.001)
        #expect(TaskSplitLayout.clamped(900, total: 2560) == 560)
        #expect(TaskSplitLayout.adjusted(548, by: TaskSplitLayout.step, total: 2560) == 560)
    }

    @Test func sheetHeightFitsItsWindowWithinBounds() {
        #expect(SheetHeight.limit(parent: nil) == 480)
        #expect(SheetHeight.limit(parent: 520) == 480)
        #expect(SheetHeight.limit(parent: 300) == 320)
        #expect(SheetHeight.limit(parent: 1400) == 720)
    }

    @Test func peoplePickerHighlightStaysWithinMatches() {
        #expect(PeoplePicker.highlight(0, by: 1, count: 3) == 1)
        #expect(PeoplePicker.highlight(2, by: 1, count: 3) == 2)
        #expect(PeoplePicker.highlight(0, by: -1, count: 3) == 0)
        #expect(PeoplePicker.highlight(5, by: -1, count: 3) == 2)
        #expect(PeoplePicker.highlight(0, by: 1, count: 0) == 0)
    }

    @Test func escapePutsAwayPassingTaskStatesBeforeLeavingThePage() {
        let nav = PanelState()
        var picking = true
        var milestone = true
        let pickingID = UUID()
        nav.registerTaskDismissal(pickingID) { picking = false }
        nav.registerTaskDismissal(UUID()) { milestone = false }
        nav.registerTaskDismissal(pickingID, nil)

        #expect(nav.dismissTaskTransients())
        #expect(picking)
        #expect(!milestone)
        #expect(!nav.dismissTaskTransients())
    }

    @Test func findOnAReportListFocusesItsSearchButNotFromAnOpenReport() {
        let nav = PanelState()
        #expect(!nav.focusReportSearch())
        nav.showReportPage(.weekly)
        #expect(nav.focusReportSearch())
        #expect(nav.reportSearchFocusRequest == 1)
        nav.openReportRecord("record", on: .weekly)
        #expect(!nav.focusReportSearch())
        #expect(nav.reportSearchFocusRequest == 1)
    }

    @Test func sidebarArrowsStepThroughProjectsAndHoldAtTheEnds() {
        let ids = ["/a", "/b", "/c"]
        #expect(PanelState.adjacent(in: ids, from: "/b", by: 1) == "/c")
        #expect(PanelState.adjacent(in: ids, from: "/b", by: -1) == "/a")
        #expect(PanelState.adjacent(in: ids, from: "/c", by: 1) == "/c")
        #expect(PanelState.adjacent(in: ids, from: "/a", by: -1) == "/a")
        #expect(PanelState.adjacent(in: ids, from: "/gone", by: 1) == "/a")
        #expect(PanelState.adjacent(in: [], from: nil, by: 1) == nil)
    }

    @Test func switchingAwayFromProjectSessionsDisablesSidebarArrowNavigation() {
        let nav = PanelState()
        #expect(nav.canNavigateSidebarProjects)

        nav.showTasks(true)
        #expect(!nav.canNavigateSidebarProjects)
        nav.showReportPage(.weekly)
        #expect(!nav.canNavigateSidebarProjects)
        nav.showReportPage(nil)

        nav.showSearch(global: false)
        #expect(!nav.canNavigateSidebarProjects)
        nav.closeSearch()
        nav.detailID = "session-detail"
        #expect(!nav.canNavigateSidebarProjects)
        nav.detailID = nil
        #expect(nav.canNavigateSidebarProjects)
    }

    @Test func collapsedOlderProjectsAreExcludedFromArrowNavigation() {
        let current = ProjectEntry(id: "/current", name: "Current", live: [], closed: [])
        let older = ProjectEntry(id: "/older", name: "Older", live: [], closed: [])
        let groups = SidebarProjectGroups(current: [current], historical: [older], pinned: [])

        #expect(groups.visible(olderExpanded: false).map(\.id) == [current.id])
        #expect(groups.visible(olderExpanded: true).map(\.id) == [current.id, older.id])
    }

    @Test func popoverKeepsItsPlaceForAWhileAndAlwaysOverUnsavedTaskWork() {
        let nav = PanelState()
        let now = Date(timeIntervalSinceReferenceDate: 100_000)
        let recently = now.addingTimeInterval(-60)
        let longAgo = now.addingTimeInterval(-PanelState.keepPlaceInterval - 1)

        #expect(nav.keepsPlace(hiddenAt: recently, now: now))
        #expect(!nav.keepsPlace(hiddenAt: longAgo, now: now))

        nav.showTasks(true)
        #expect(!nav.keepsPlace(hiddenAt: longAgo, now: now))
        let task = UUID()
        nav.addingIssueTo = task
        #expect(nav.keepsPlace(hiddenAt: longAgo, now: now))
        nav.addingIssueTo = nil
        nav.taskDrafts[TaskDraftKey(task: task, field: .nextStep)] = "unconfirmed"
        #expect(nav.keepsPlace(hiddenAt: longAgo, now: now))

        // A draft left behind on a page no longer shown is not lost by going back to the list.
        nav.showTasks(false)
        #expect(!nav.keepsPlace(hiddenAt: longAgo, now: now))
    }

    @Test func commandIOpensOnlyARowShownAsSelected() {
        let nav = PanelState()
        let first = session("first", root: "/fixtures/alpha")
        let second = session("second", root: "/fixtures/beta")
        nav.selectedID = second.id

        #expect(!nav.openSelectedDetail(in: [first, second]))
        #expect(nav.detailID == nil)

        nav.showSelection()
        #expect(!nav.openSelectedDetail(in: [first]))
        #expect(nav.detailID == nil)
        #expect(nav.openSelectedDetail(in: [first, second]))
        #expect(nav.detailID == second.id)
    }

    @Test func failedFeedbackIsMarkedForItsRowOnly() {
        let nav = PanelState()
        nav.showFeedback("已复制恢复命令", for: "copied")
        #expect(nav.feedbackText(for: "copied") == "已复制恢复命令")
        #expect(!nav.feedbackFailed(for: "copied"))

        nav.showFeedback("没能关闭", for: "stuck", failed: true)
        #expect(nav.feedbackText(for: "copied") == nil)
        #expect(nav.feedbackFailed(for: "stuck"))
        #expect(!nav.feedbackFailed(for: "copied"))
    }

    @Test func controlTabStepsTheSessionDetailBothWays() {
        let nav = PanelState()
        let start = nav.sessionTabCycle
        nav.cycleSessionTab(by: 1)
        #expect(nav.sessionTabCycle - start == 1)
        nav.cycleSessionTab(by: -1)
        nav.cycleSessionTab(by: -1)
        #expect(nav.sessionTabCycle - start == -1)
    }

    @Test func aReportLeftOpenShowsAgainOnComingBack() {
        let nav = PanelState()
        nav.openReportRecord("review-1", on: .reviews)
        nav.showTasks(true)
        nav.showReportPage(.reviews)
        #expect(nav.reportRecordID == "review-1")

        // The page asked for again while in view goes back to its list.
        nav.showReportPage(.reviews)
        #expect(nav.reportRecordID == nil)
        #expect(!nav.showsReportDetail)
    }

    @Test func eachReportPageKeepsItsOwnForm() {
        let nav = PanelState()
        nav.composeReport(on: .weekly)
        nav.openReportRecord("review-1", on: .reviews)
        #expect(!nav.reportComposing)

        nav.closeReportDetail()
        nav.showReportPage(.weekly)
        #expect(nav.reportComposing)

        // Opening a report replaces the form on its page.
        nav.openReportRecord("weekly-1", on: .weekly)
        #expect(!nav.reportComposing)
        #expect(nav.reportRecordID == "weekly-1")
    }

    private func session(_ id: String, root: String) -> Session {
        let cwd = root + "/worktree/review"
        return Session(id: id, pid: 0, cwd: cwd, project: ProjectInfo(root: root, branch: "main", worktree: cwd),
                       name: "Same display name", startedAt: .distantPast, state: .idle, stateSince: .distantPast)
    }
}
