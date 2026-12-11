import AppKit
import BellCore
import BellUI
import SwiftUI

/// The default path stays in the workspace: list → job progress or saved report.
struct ReviewsPage: View {
    let reviews: ReviewStore
    let store: SessionStore
    let state: PanelState
    let detach: (String) -> Void
    let openTask: (UUID) -> Void
    let openSettings: () -> Void
    /// Bumped to put the cursor in the list's search field.
    var searchFocusRequest = 0

    @State private var pendingDeletion: String?
    @State private var pendingStop: String?
    /// The first visit in a run lands on what waits for the user, once.
    private static var landedOnWaiting = false

    var body: some View {
        Group {
            if state.showsReportDetail {
                if let id = state.reportRecordID, id.hasPrefix(PeerExchange.selectionPrefix) {
                    if let item = store.peers.item(String(id.dropFirst(PeerExchange.selectionPrefix.count))) {
                        InboxDetail(item: item, store: store, openTask: openTask, back: state.closeReportDetail)
                            .id(id)
                    } else {
                        ReportWorkspaceBar(back: state.closeReportDetail) {
                            ContentUnavailableView("这份报告已经不在收件箱里", systemImage: "tray")
                        }
                    }
                } else if let id = state.reportRecordID, reviews.job(id) == nil, let record = reviews.record(id) {
                    // A saved report has a bar of its own: back and detach join it rather than stack above it.
                    ReportDetail(record: record, reviews: reviews, store: store,
                                 openTask: openTask, delete: { pendingDeletion = id }, embedded: true,
                                 back: state.closeReportDetail, detach: { detachClosing(id) })
                        .id(id)
                } else {
                    ReportWorkspaceBar(back: state.closeReportDetail,
                                       detach: state.reportRecordID.map { id in { detachClosing(id) } }) {
                        if let id = state.reportRecordID {
                            if let job = reviews.job(id) {
                                JobDetail(job: job, reviews: reviews, stop: { pendingStop = id },
                                          remove: {
                                              reviews.delete([id])
                                              state.closeReportDetail()
                                          },
                                          openSettings: openSettings)
                            } else {
                                ContentUnavailableView("找不到审查记录", systemImage: "doc.questionmark")
                            }
                        } else {
                            NewReviewForm(store: store, reviews: reviews, state: state.reviewWorkspace,
                                          openSettings: openSettings)
                        }
                    }
                }
            } else {
                lists
            }
        }
        .onAppear {
            reviews.reload()
            landOnWaiting()
        }
        // Back from a colleague's report, the list shows theirs.
        .onChange(of: state.reportRecordID, initial: true) { _, id in
            if id?.hasPrefix(PeerExchange.selectionPrefix) == true { state.reviewsSource = .incoming }
        }
        .alert("换成这个 MR？", isPresented: pending(Bindable(state).pendingAssignedReview)) {
            Button("取消", role: .cancel) { state.pendingAssignedReview = nil }
            Button("换成这个 MR") {
                if let url = state.pendingAssignedReview { state.reviewAssigned(url, replacing: true) }
                state.pendingAssignedReview = nil
            }
        } message: {
            Text("新建代码审查里填的内容还没开始审查，换成这个 MR 会清掉它们。")
        }
        .alert("删除这条审查记录？", isPresented: pending($pendingDeletion)) {
            Button("取消", role: .cancel) { pendingDeletion = nil }
            Button("删除", role: .destructive) {
                if let id = pendingDeletion { reviews.delete([id]) }
                state.closeReportDetail()
                pendingDeletion = nil
            }
        } message: {
            Text("报告文件和审查用的检出代码会一起删除，无法恢复。")
        }
        .alert("停止这次审查？", isPresented: pending($pendingStop)) {
            Button("取消", role: .cancel) { pendingStop = nil }
            Button("停止审查", role: .destructive) {
                if let id = pendingStop {
                    reviews.cancel(id)
                    if state.reportRecordID == id { state.closeReportDetail() }
                }
                pendingStop = nil
            }
        } message: {
            Text("已经花掉的用量不会退回，也不会保存报告。")
        }
    }

    private var lists: some View {
        VStack(spacing: 0) {
            sourcePicker
            switch state.reviewsSource {
            case .own:
                ownReviews
            case .assigned:
                AssignedList(assigned: reviews.assigned, peers: store.peers,
                             query: Bindable(state.reviewWorkspace).assignedQuery,
                             searchFocusRequest: searchFocusRequest,
                             repositories: ReviewPreference.projects(in: store),
                             review: { state.reviewAssigned($0.url) },
                             openReport: { state.openReportRecord($0, on: .reviews) })
            case .incoming:
                InboxList(peers: store.peers, query: Bindable(state.reviewWorkspace).incomingQuery,
                          searchFocusRequest: searchFocusRequest,
                          open: { state.openReportRecord(PeerExchange.selectionPrefix + $0.id, on: .reviews) })
            }
        }
    }

    /// The window takes the report: two places editing one report would not agree.
    private func detachClosing(_ id: String) {
        state.closeReportDetail()
        detach(id)
    }

    /// Once a run, the first visit to the list goes to what waits on the user.
    private func landOnWaiting() {
        guard !Self.landedOnWaiting, !state.showsReportDetail else { return }
        Self.landedOnWaiting = true
        guard state.reviewsSource == .own else { return }
        if reviews.assigned.waitingCount > 0 {
            state.reviewsSource = .assigned
        } else if store.peers.waitingCount > 0 {
            state.reviewsSource = .incoming
        }
    }

    /// Reviews of one's own, the MRs waiting on the user, and reports colleagues sent:
    /// the last two count what waits.
    private var sourcePicker: some View {
        let assigned = reviews.assigned.waitingCount
        let incoming = store.peers.waitingCount
        return Picker("审查来源", selection: Binding(get: { state.reviewsSource },
                                                 set: { state.reviewsSource = $0 })) {
            Text("我的审查").tag(ReviewsSource.own)
            Text(assigned == 0 ? "待我审查" : "待我审查 \(assigned)").tag(ReviewsSource.assigned)
            Text(incoming == 0 ? "同事发来" : "同事发来 \(incoming)").tag(ReviewsSource.incoming)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        // As wide as its words, as a Mac segmented control is, not the page.
        .fixedSize()
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, BellLayout.inset)
        .pageColumn(maxWidth: BellLayout.workspaceWidth)
    }

    private var ownReviews: some View {
        let running = reviews.jobs.filter(\.running).map(\.id)
        let finished = reviews.jobs.filter { !$0.running }.map(\.id) + reviews.records.map(\.id)
        return ReportCards(running: ("进行中", running), finished: finished,
                           query: Bindable(state.reviewWorkspace).query,
                           searchPrompt: "搜索仓库、分支、MR 或提交人", searchFocusRequest: searchFocusRequest,
                           text: searchText, open: { state.openReportRecord($0, on: .reviews) },
                           delete: deleteFromList) { id in
            if let job = reviews.job(id) {
                JobRow(job: job)
            } else if let record = reviews.record(id) {
                RecordRow(record: record)
            }
        } menu: { id in
            menu(for: id)
        } empty: {
            ContentUnavailableView("还没有审查", systemImage: "text.magnifyingglass",
                                   description: Text("用「新建代码审查」发起，完成的报告会列在这里。"))
        }
    }

    private func searchText(_ id: String) -> [String] {
        if let job = reviews.job(id) { return JobRow.searchText(job) }
        return reviews.record(id).map(RecordRow.searchText) ?? []
    }

    /// ⌫ on a row: a report asks first, a running review asks to stop, a failed one goes.
    private func deleteFromList(_ id: String) {
        if reviews.record(id) != nil {
            pendingDeletion = id
        } else if let job = reviews.job(id) {
            if job.running { pendingStop = id } else { reviews.delete([id]) }
        }
    }

    /// The detached window's list menu, for one row.
    @ViewBuilder private func menu(for id: String) -> some View {
        if let record = reviews.record(id) {
            Button("用默认应用打开") { ReviewActions.open(record) }
            Button("在访达中显示") { ReviewActions.reveal(record) }
            Button("复制报告") {
                if ReviewActions.copy(record, from: reviews.archive) {
                    AccessibilityNotification.Announcement("已复制").post()
                }
            }
            Button("在终端继续") { ReviewActions.resume(record, store: store) }
                .disabled(!ReviewActions.canResume(record))
            Divider()
            Button("删除…", role: .destructive) { pendingDeletion = id }
        } else if let job = reviews.job(id) {
            if job.running {
                Button("停止审查…") { pendingStop = id }
            } else {
                Button("重试") { reviews.retry(id) }
                Button("移除", role: .destructive) { reviews.delete([id]) }
            }
        }
    }
}

/// Saved weekly reports keep the same inline Markdown editor used by the detached view.
struct WeeklyPage: View {
    let weekly: WeeklyStore
    let store: SessionStore
    let state: PanelState
    let detach: (String) -> Void
    let openSettings: () -> Void
    /// Bumped to put the cursor in the list's search field.
    var searchFocusRequest = 0

    @State private var pendingDeletion: String?
    @State private var pendingStop: String?

    var body: some View {
        Group {
            if state.showsReportDetail {
                if let id = state.reportRecordID, weekly.job(id) == nil, let record = weekly.record(id) {
                    // A saved report has a bar of its own: back and detach join it rather than stack above it.
                    WeeklyReportDetail(record: record, weekly: weekly, store: store,
                                       delete: { pendingDeletion = id }, embedded: true,
                                       back: state.closeReportDetail,
                                       detach: {
                        state.closeReportDetail()
                        detach(id)
                    })
                    .id(id)
                } else {
                    let activeJobID = state.reportRecordID.flatMap { weekly.job($0)?.id }
                    ReportWorkspaceBar(back: state.closeReportDetail,
                                       detach: activeJobID.map { id in {
                                           state.closeReportDetail()
                                           detach(id)
                                       } }) {
                        if let id = state.reportRecordID {
                            if let job = weekly.job(id) {
                                WeeklyJobDetail(job: job, weekly: weekly, stop: { pendingStop = id },
                                                remove: {
                                                    weekly.delete([id])
                                                    state.closeReportDetail()
                                                })
                            } else {
                                ContentUnavailableView("找不到周报", systemImage: "doc.questionmark")
                            }
                        } else {
                            NewWeeklyForm(store: store, weekly: weekly, state: state.weeklyWorkspace,
                                          openSettings: openSettings)
                        }
                    }
                }
            } else {
                let running = weekly.jobs.filter(\.running).map(\.id)
                let finished = weekly.jobs.filter { !$0.running }.map(\.id) + weekly.records.map(\.id)
                ReportCards(running: ("进行中", running), finished: finished,
                            query: Bindable(state.weeklyWorkspace).query,
                            searchPrompt: "搜索周报和月报", searchFocusRequest: searchFocusRequest,
                            text: searchText, open: { state.openReportRecord($0, on: .weekly) },
                            delete: deleteFromList) { id in
                    if let job = weekly.job(id) {
                        WeeklyJobRow(job: job)
                    } else if let record = weekly.record(id) {
                        WeeklyRecordRow(record: record, revising: weekly.revisions.running.contains(record.id))
                    }
                } menu: { id in
                    menu(for: id)
                } empty: {
                    ContentUnavailableView("还没有周报", systemImage: "calendar",
                                           description: Text("用「生成周报」整理本周、上周或一个月的工作，写好的周报和月报会列在这里。"))
                }
            }
        }
        .onAppear { weekly.reload() }
        .alert("删除这份\(kind(pendingDeletion))？", isPresented: pending($pendingDeletion)) {
            Button("取消", role: .cancel) { pendingDeletion = nil }
            Button("删除", role: .destructive) {
                if let id = pendingDeletion { weekly.delete([id]) }
                state.closeReportDetail()
                pendingDeletion = nil
            }
        } message: {
            Text("\(kind(pendingDeletion))文件会一起删除，无法恢复，也不能再在终端继续这次会话。")
        }
        .alert("停止生成这份\(kind(pendingStop))？", isPresented: pending($pendingStop)) {
            Button("取消", role: .cancel) { pendingStop = nil }
            Button("停止生成", role: .destructive) {
                if let id = pendingStop {
                    weekly.cancel(id)
                    if state.reportRecordID == id { state.closeReportDetail() }
                }
                pendingStop = nil
            }
        } message: {
            Text("已经花掉的用量不会退回，也不会保存\(kind(pendingStop))。")
        }
    }

    /// 周报 or 月报, for what is asked about.
    private func kind(_ id: String?) -> String {
        id.flatMap { weekly.record($0)?.period ?? weekly.job($0)?.period }?.kind ?? "周报"
    }

    private func searchText(_ id: String) -> [String] {
        if let job = weekly.job(id) { return WeeklyJobRow.searchText(job) }
        return weekly.record(id).map(WeeklyRecordRow.searchText) ?? []
    }

    /// ⌫ on a row: a report asks first, one being written asks to stop, a failed one goes.
    private func deleteFromList(_ id: String) {
        if weekly.record(id) != nil {
            pendingDeletion = id
        } else if let job = weekly.job(id) {
            if job.running { pendingStop = id } else { weekly.delete([id]) }
        }
    }

    /// The detached window's list menu, for one row.
    @ViewBuilder private func menu(for id: String) -> some View {
        if let record = weekly.record(id) {
            WeeklyRecordMenu(record: record, store: store, archive: weekly.archive)
            Divider()
            Button("删除…", role: .destructive) { pendingDeletion = id }
        } else if let job = weekly.job(id) {
            if job.running {
                Button("停止生成…") { pendingStop = id }
            } else {
                Button("重试") { weekly.retry(id) }
                Button("移除", role: .destructive) { weekly.delete([id]) }
            }
        }
    }
}

private func pending<T: Sendable>(_ value: Binding<T?>) -> Binding<Bool> {
    Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
}

private struct ReportWorkspaceBar<Content: View>: View {
    let back: () -> Void
    var detach: (() -> Void)?
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            WorkspaceToolbar(columnWidth: BellLayout.workspaceWidth) {
                ReportBackButton(action: back)
            } trailing: {
                if let detach {
                    ReportDetachButton(action: detach)
                }
            }
            content()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

/// Leads every report bar in the panel, the report's own bar included.
struct ReportBackButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) { Label("返回列表", systemImage: "chevron.left") }
            .buttonStyle(.borderless)
    }
}

/// A report bar's trailing actions: with their words while they fit, as icons when the
/// bar is narrow, so none is cut off. Each icon keeps its name for help and VoiceOver.
struct ReportBarActions<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { content() }
            HStack(spacing: 8) { content() }.labelStyle(.iconOnly)
        }
    }
}

/// First of the trailing actions on every report bar in the panel, so it is found in one place.
struct ReportDetachButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) { Label("在独立窗口打开", systemImage: "macwindow") }
            .buttonStyle(.borderless)
    }
}

/// Narrows a report list to the rows that show every word typed, in any order.
enum ReportSearch {
    static func filter<Item>(_ items: [Item], query: String, text: (Item) -> [String]) -> [Item] {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !terms.isEmpty else { return items }
        return items.filter { item in
            let fields = text(item)
            return terms.allSatisfy { term in fields.contains { $0.localizedStandardContains(term) } }
        }
    }
}

/// What still runs on a card, the finished ones on a card under it.
private struct ReportCards<Row: View, Actions: View, Empty: View>: View {
    let running: (title: String, ids: [String])
    let finished: [String]
    @Binding var query: String
    let searchPrompt: String
    let searchFocusRequest: Int
    /// What a row shows, for the search to match.
    let text: (String) -> [String]
    let open: (String) -> Void
    /// ⌫ on the row the keyboard is on.
    let delete: (String) -> Void
    @ViewBuilder let row: (String) -> Row
    @ViewBuilder let menu: (String) -> Actions
    @ViewBuilder let empty: () -> Empty

    /// The list has the keyboard: ↑↓ move, ↩ opens, ⌫ deletes, as in the session list.
    @FocusState private var listFocused: Bool
    @State private var keyboardID: String?

    var body: some View {
        let isEmpty = running.ids.isEmpty && finished.isEmpty
        let shownRunning = ReportSearch.filter(running.ids, query: query, text: text)
        let shownFinished = ReportSearch.filter(finished, query: query, text: text)
        let ids = shownRunning + shownFinished
        VStack(spacing: 0) {
            if !isEmpty {
                ReportSearchField(prompt: searchPrompt, text: $query, focusRequest: searchFocusRequest,
                                  moveDown: ids.isEmpty ? nil : { listFocused = true })
                    .padding(.top, BellLayout.inset)
                    .pageColumn(maxWidth: BellLayout.workspaceWidth)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: BellLayout.sectionGap) {
                        if isEmpty {
                            empty()
                        } else if shownRunning.isEmpty && shownFinished.isEmpty {
                            ContentUnavailableView("没有匹配的记录", systemImage: "magnifyingglass")
                        }
                        if !shownRunning.isEmpty {
                            card(running.title, ids: shownRunning)
                        }
                        if !shownFinished.isEmpty {
                            card("已结束", ids: shownFinished)
                        }
                    }
                    .workspaceColumn(maxWidth: BellLayout.workspaceWidth, top: isEmpty ? BellLayout.inset : 10)
                }
                .background(alignment: .topLeading) {
                    ListKeyboardTarget(enabled: !ids.isEmpty)
                        .focused($listFocused)
                        .accessibilityLabel("报告列表")
                        .accessibilityHint("用上下方向键选择，回车打开，删除键删除")
                        .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
                            guard listFocused, press.modifiers.isEmpty, !ids.isEmpty else { return .ignored }
                            let step = press.key == .upArrow ? -1 : 1
                            let next = ids.firstIndex { $0 == keyboardID }.map { $0 + step } ?? 0
                            let id = ids[min(max(next, 0), ids.count - 1)]
                            keyboardID = id
                            proxy.scrollTo(id)
                            return .handled
                        }
                        .onKeyPress(keys: [.return], phases: .down) { press in
                            guard listFocused, press.modifiers.isEmpty, let id = keyboardID, ids.contains(id)
                            else { return .ignored }
                            open(id)
                            return .handled
                        }
                        .onKeyPress(keys: [.delete], phases: .down) { press in
                            guard listFocused, press.modifiers.isEmpty, let id = keyboardID, ids.contains(id)
                            else { return .ignored }
                            delete(id)
                            return .handled
                        }
                }
                .onChange(of: listFocused) { _, focused in
                    guard focused, !ids.contains(where: { $0 == keyboardID }) else { return }
                    keyboardID = ids.first
                    if let id = ids.first { proxy.scrollTo(id) }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func card(_ title: String, ids: [String]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.groupName)
                .padding(.horizontal, 12)
                .frame(height: 40)
                .accessibilityAddTraits(.isHeader)
            ForEach(ids, id: \.self) { id in
                CardDivider(leading: 12)
                // The row's own help gives its title in full, which the row may cut short.
                Button { open(id) } label: {
                    row(id)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                }
                .buttonStyle(BellButtonStyle())
                .modifier(ListRowFocus(focused: listFocused && id == keyboardID, radius: BellLayout.rowRadius))
                .contextMenu { menu(id) }
                .id(id)
            }
        }
        .modifier(SessionGroupSurface())
    }
}

/// The search field above a report list.
struct ReportSearchField: View {
    let prompt: String
    @Binding var text: String
    /// Bumped to put the cursor in the field.
    var focusRequest = 0
    /// ↓ or ↩ hands the keyboard to the list under the field, when it takes it.
    var moveDown: (() -> Void)? = nil

    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            SearchFieldIcon()
            TextField(prompt, text: $text).textFieldStyle(.plain).focused($focused)
                .onSubmit { moveDown?() }
                .onKeyPress(.downArrow) {
                    // While Chinese input is composing, ↓ picks a candidate.
                    guard let moveDown, (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() != true
                    else { return .ignored }
                    moveDown()
                    return .handled
                }
            if !text.isEmpty {
                SearchClearButton {
                    text = ""
                    focused = true
                }
            }
        }
        .modifier(SearchFieldSurface(focused: focused))
        .onChange(of: focusRequest) { _, _ in focused = true }
    }
}
