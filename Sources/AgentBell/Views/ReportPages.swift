import BellCore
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
    /// Kept here, not on the list, so it survives opening a report and coming back.
    @State private var query = ""
    @State private var incomingQuery = ""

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
                                 back: state.closeReportDetail, detach: { detach(id) })
                        .id(id)
                } else {
                    ReportWorkspaceBar(back: state.closeReportDetail,
                                       detach: state.reportRecordID.map { id in { detach(id) } }) {
                        if let id = state.reportRecordID {
                            if let job = reviews.job(id) {
                                JobDetail(job: job, reviews: reviews, stop: { pendingStop = id })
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
                VStack(spacing: 0) {
                    sourcePicker
                    switch state.reviewsSource {
                    case .own:
                        ownReviews
                    case .assigned:
                        AssignedList(assigned: reviews.assigned, peers: store.peers,
                                     review: { state.reviewAssigned($0.url) },
                                     openReport: { state.openReportRecord($0, on: .reviews) })
                    case .incoming:
                        InboxList(peers: store.peers, query: $incomingQuery,
                                  open: { state.openReportRecord(PeerExchange.selectionPrefix + $0.id, on: .reviews) })
                    }
                }
            }
        }
        .onAppear { reviews.reload() }
        // Back from a colleague's report, the list shows theirs.
        .onChange(of: state.reportRecordID, initial: true) { _, id in
            if id?.hasPrefix(PeerExchange.selectionPrefix) == true { state.reviewsSource = .incoming }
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
                if let id = pendingStop { reviews.cancel(id) }
                pendingStop = nil
            }
        } message: {
            Text("已经花掉的用量不会退回，也不会保存报告。")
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
        .centeredColumn(maxWidth: BellLayout.readingWidth)
    }

    private var ownReviews: some View {
        let running = reviews.jobs.filter(\.running).map(\.id)
        let finished = reviews.jobs.filter { !$0.running }.map(\.id) + reviews.records.map(\.id)
        return ReportCards(running: ("进行中", running), finished: finished, query: $query,
                           searchPrompt: "搜索仓库、分支、MR 或提交人", searchFocusRequest: searchFocusRequest,
                           text: searchText, open: { state.openReportRecord($0, on: .reviews) }) { id in
            if let job = reviews.job(id) {
                JobRow(job: job)
            } else if let record = reviews.record(id) {
                RecordRow(record: record)
            }
        } menu: { id in
            menu(for: id)
        } empty: {
            ContentUnavailableView("还没有审查", systemImage: "text.magnifyingglass",
                                   description: Text("用「新建审查」发起，完成的报告会列在这里。"))
        }
    }

    private func searchText(_ id: String) -> [String] {
        if let job = reviews.job(id) { return JobRow.searchText(job) }
        return reviews.record(id).map(RecordRow.searchText) ?? []
    }

    /// The detached window's list menu, for one row.
    @ViewBuilder private func menu(for id: String) -> some View {
        if let record = reviews.record(id) {
            Button("用默认应用打开") { ReviewActions.open(record) }
            Button("在访达中显示") { ReviewActions.reveal(record) }
            Button("复制报告") { _ = ReviewActions.copy(record, from: reviews.archive) }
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
    /// Kept here, not on the list, so it survives opening a report and coming back.
    @State private var query = ""

    var body: some View {
        Group {
            if state.showsReportDetail {
                if let id = state.reportRecordID, weekly.job(id) == nil, let record = weekly.record(id) {
                    // A saved report has a bar of its own: back and detach join it rather than stack above it.
                    WeeklyReportDetail(record: record, archive: weekly.archive, store: store,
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
                                       detach: activeJobID.map { id in { detach(id) } }) {
                        if let id = state.reportRecordID {
                            if let job = weekly.job(id) {
                                WeeklyJobDetail(job: job, weekly: weekly, stop: { pendingStop = id })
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
                ReportCards(running: ("进行中", running), finished: finished, query: $query,
                            searchPrompt: "搜索周报", searchFocusRequest: searchFocusRequest,
                            text: searchText, open: { state.openReportRecord($0, on: .weekly) }) { id in
                    if let job = weekly.job(id) {
                        WeeklyJobRow(job: job)
                    } else if let record = weekly.record(id) {
                        WeeklyRecordRow(record: record)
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
        .alert("删除这份周报？", isPresented: pending($pendingDeletion)) {
            Button("取消", role: .cancel) { pendingDeletion = nil }
            Button("删除", role: .destructive) {
                if let id = pendingDeletion { weekly.delete([id]) }
                state.closeReportDetail()
                pendingDeletion = nil
            }
        } message: {
            Text("周报文件会一起删除，无法恢复，也不能再在终端继续这次会话。")
        }
        .alert("停止生成这份周报？", isPresented: pending($pendingStop)) {
            Button("取消", role: .cancel) { pendingStop = nil }
            Button("停止生成", role: .destructive) {
                if let id = pendingStop { weekly.cancel(id) }
                pendingStop = nil
            }
        } message: {
            Text("已经花掉的用量不会退回，也不会保存周报。")
        }
    }

    private func searchText(_ id: String) -> [String] {
        if let job = weekly.job(id) { return WeeklyJobRow.searchText(job) }
        return weekly.record(id).map(WeeklyRecordRow.searchText) ?? []
    }

    /// The detached window's list menu, for one row.
    @ViewBuilder private func menu(for id: String) -> some View {
        if let record = weekly.record(id) {
            Button("用默认应用打开") { WeeklyActions.open(record) }
            Button("在访达中显示") { WeeklyActions.reveal(record) }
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
            WorkspaceToolbar(columnWidth: BellLayout.reportWidth) {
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
    @ViewBuilder let row: (String) -> Row
    @ViewBuilder let menu: (String) -> Actions
    @ViewBuilder let empty: () -> Empty

    var body: some View {
        let isEmpty = running.ids.isEmpty && finished.isEmpty
        let shownRunning = ReportSearch.filter(running.ids, query: query, text: text)
        let shownFinished = ReportSearch.filter(finished, query: query, text: text)
        VStack(spacing: 0) {
            if !isEmpty {
                ReportSearchField(prompt: searchPrompt, text: $query, focusRequest: searchFocusRequest)
                    .padding(.top, BellLayout.inset)
                    .centeredColumn(maxWidth: BellLayout.readingWidth)
            }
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
                .workspaceColumn(maxWidth: BellLayout.readingWidth, top: isEmpty ? BellLayout.inset : 10)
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
                Button { open(id) } label: {
                    row(id)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                }
                .buttonStyle(BellButtonStyle())
                .help("在当前窗口打开")
                .contextMenu { menu(id) }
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

    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(prompt, text: $text).textFieldStyle(.plain).focused($focused)
            if !text.isEmpty {
                Button("清除搜索", systemImage: "xmark.circle.fill") {
                    text = ""
                    focused = true
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: BellLayout.controlHeight)
        .background(BellLayout.controlFill, in: RoundedRectangle(cornerRadius: BellLayout.controlRadius))
        .onChange(of: focusRequest) { _, _ in focused = true }
    }
}
