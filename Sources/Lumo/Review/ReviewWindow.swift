import AppKit
import BellCore
import BellUI
import Observation
import SwiftUI

/// What the review window shows, kept outside its views so a draft or a selection
/// survives moving between reviews and closing the window.
@MainActor
@Observable
final class ReviewWindowState {
    var selection: Set<String> = []
    var message = ""
    var focus = ""
    /// Nil until the user picks one: the default from Settings applies.
    var model: ClaudeModel?
    /// The repository picked for the next review; nil matches one from what is reviewed.
    var repository: String?
    /// The panel's list searches, kept while other pages are open.
    var query = ""
    var assignedQuery = ""
    var incomingQuery = ""
    /// Shows a development task in the panel, after a report was hung on it.
    @ObservationIgnored var openTask: ((UUID) -> Void)?
}

@MainActor
final class ReviewWindowController {
    private let store: SessionStore
    private let reviews: ReviewStore
    private let state = ReviewWindowState()
    private let openSettings: () -> Void
    private lazy var window: NSWindow = {
        let host = NSHostingController(rootView: ReviewView(
            store: store, reviews: reviews, state: state, openSettings: openSettings
        ))
        // The views' toolbar items go into the window's toolbar.
        host.sceneBridgingOptions = [.toolbars]
        let window = NSWindow(contentViewController: host)
        window.title = "代码审查"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 700, height: 440)
        if !window.setFrameUsingName(Self.frameName) {
            window.setContentSize(NSSize(width: 900, height: 600))
            window.center()
        }
        window.setFrameAutosaveName(Self.frameName)
        return window
    }()

    private static let frameName = "Lumo.Review"

    init(store: SessionStore, reviews: ReviewStore, openSettings: @escaping () -> Void) {
        self.store = store
        self.reviews = reviews
        self.openSettings = openSettings
        reviews.onFinish = { [weak self] id, title, body, failed in
            self?.finished(id: id, title: title, body: body, failed: failed)
        }
    }

    /// Where a report hung on a task takes you to see it.
    var openTask: ((UUID) -> Void)? {
        get { state.openTask }
        set { state.openTask = newValue }
    }

    /// Opens the window on a review, or on the form for a new one when `id` is nil.
    func show(selecting id: String?) {
        reviews.reload()
        state.selection = id.map { [$0] } ?? []
        DockPresence.show(window)
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    /// Opens the form for a new review, in `repository` when one is given. Without one,
    /// a draft keeps the repository already picked for it.
    func newReview(in repository: String?) {
        if let repository { state.repository = repository }
        show(selecting: nil)
    }

    /// Whether the panel or work window shows this review's progress to the user now.
    var isWatchedInPanel: (String) -> Bool = { _ in false }

    /// Reviews run for minutes: say when one ends, unless the user is looking at it.
    private func finished(id: String, title: String, body: String, failed: Bool) {
        guard !(NSApp.isActive && window.isKeyWindow && state.selection == [id]), !isWatchedInPanel(id) else { return }
        store.notifier.postBackground(.review, id: id, title: title, body: body, kind: failed ? .failed : .done)
    }
}

private struct ReviewView: View {
    let store: SessionStore
    let reviews: ReviewStore
    @Bindable var state: ReviewWindowState
    let openSettings: () -> Void

    @ViewState private var pendingDeletion: Set<String> = []
    /// The running review the user asked to stop, from its page or the list's menu.
    @ViewState private var pendingStop: String?

    var body: some View {
        NavigationSplitView {
            ReviewSidebar(reviews: reviews, selection: $state.selection, store: store,
                          delete: { pendingDeletion = deletable($0) }, stop: { pendingStop = $0 })
                .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 360)
        } detail: {
            detail
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button {
                    state.selection = []
                } label: {
                    Label("新建代码审查", systemImage: "square.and.pencil")
                }
                .help("新建代码审查（⌘N）")
                .keyboardShortcut("n")
            }
        }
        .confirmationDialog(
            pendingDeletion.count > 1 ? "删除 \(pendingDeletion.count) 条审查记录？" : "删除这条审查记录？",
            isPresented: Binding(get: { !pendingDeletion.isEmpty }, set: { if !$0 { pendingDeletion = [] } })
        ) {
            Button("删除", role: .destructive) {
                reviews.delete(pendingDeletion)
                state.selection.subtract(pendingDeletion)
                pendingDeletion = []
            }
        } message: {
            Text("报告文件和审查用的检出代码会一起删除，无法恢复。")
        }
        .confirmationDialog(
            "停止这次审查？",
            isPresented: Binding(get: { pendingStop != nil }, set: { if !$0 { pendingStop = nil } })
        ) {
            Button("停止审查", role: .destructive) {
                if let id = pendingStop { reviews.cancel(id) }
                pendingStop = nil
            }
        } message: {
            Text("已经花掉的用量不会退回，也不会保存报告。")
        }
        .onAppear { reviews.reload() }
    }

    @ViewBuilder private var detail: some View {
        if state.selection.count > 1 {
            ContentUnavailableView {
                Label("已选择 \(state.selection.count) 项", systemImage: "doc.on.doc")
            } actions: {
                Button("删除…", role: .destructive) { pendingDeletion = deletable(state.selection) }
                    .disabled(deletable(state.selection).isEmpty)
            }
        } else if let id = state.selection.first, let job = reviews.job(id) {
            JobDetail(job: job, reviews: reviews, stop: { pendingStop = job.id },
                      remove: { reviews.delete([job.id]) }, openSettings: openSettings)
        } else if let id = state.selection.first, let record = reviews.record(id) {
            ReportDetail(record: record, reviews: reviews, store: store,
                         openTask: { state.openTask?($0) },
                         delete: { pendingDeletion = [record.id] })
        } else {
            NewReviewForm(store: store, reviews: reviews, state: state, openSettings: openSettings)
        }
    }

    /// Running reviews are stopped, not deleted.
    private func deletable(_ ids: Set<String>) -> Set<String> {
        ids.filter { reviews.job($0)?.running != true }
    }
}

private struct ReviewSidebar: View {
    let reviews: ReviewStore
    @Binding var selection: Set<String>
    let store: SessionStore
    let delete: (Set<String>) -> Void
    let stop: (String) -> Void

    @State private var query = ""

    private var running: [ReviewStore.Job] {
        ReportSearch.filter(reviews.jobs.filter(\.running), query: query, text: JobRow.searchText)
    }
    private var failed: [ReviewStore.Job] {
        ReportSearch.filter(reviews.jobs.filter { !$0.running }, query: query, text: JobRow.searchText)
    }
    private var records: [ReviewRecord] {
        ReportSearch.filter(reviews.records, query: query, text: RecordRow.searchText)
    }

    var body: some View {
        List(selection: $selection) {
            if !running.isEmpty {
                Section("进行中") {
                    ForEach(running) { JobRow(job: $0).tag($0.id) }
                }
            }
            if !failed.isEmpty || !records.isEmpty {
                Section("已结束") {
                    ForEach(failed) { JobRow(job: $0).tag($0.id) }
                    ForEach(records) { RecordRow(record: $0).tag($0.id) }
                }
            }
        }
        .searchable(text: $query, placement: .sidebar, prompt: "搜索仓库、分支、MR 或提交人")
        .overlay {
            if reviews.jobs.isEmpty && reviews.records.isEmpty {
                ContentUnavailableView("还没有审查", systemImage: "text.magnifyingglass",
                                       description: Text("审查完成后，报告会保存在这里。"))
            } else if running.isEmpty && failed.isEmpty && records.isEmpty {
                ContentUnavailableView("没有匹配的记录", systemImage: "magnifyingglass")
            }
        }
        .contextMenu(forSelectionType: String.self) { ids in
            menu(for: ids)
        }
        .onDeleteCommand { delete(selection) }
    }

    @ViewBuilder private func menu(for ids: Set<String>) -> some View {
        if ids.count == 1, let id = ids.first, let record = reviews.record(id) {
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
            Button("删除…", role: .destructive) { delete(ids) }
        } else if ids.count == 1, let id = ids.first, let job = reviews.job(id) {
            if job.running {
                Button("停止审查…") { stop(id) }
            } else {
                Button("重试") { reviews.retry(id) }
                Button("移除", role: .destructive) { reviews.delete(ids) }
            }
        } else if ids.count > 1 {
            Button("删除 \(ids.count) 项…", role: .destructive) { delete(ids) }
        }
    }
}

/// A review still running or failed, in the window's list and on the panel's 代码审查 page.
struct JobRow: View {
    let job: ReviewStore.Job

    /// The row's words, for the lists' search.
    static func searchText(_ job: ReviewStore.Job) -> [String] {
        [job.repositoryName, job.range ?? job.message, job.model.title]
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            // A failed one lines up with the saved reports it is listed among; 失败 says it.
            if job.running {
                ProgressView().controlSize(.small).frame(width: 16)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(job.repositoryName).fontWeight(.medium)
                Text(job.range ?? job.message).lineLimit(1).foregroundStyle(.secondary)
                status.font(.rowMeta).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .help(job.range ?? job.message)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var status: some View {
        switch job.stage {
        case .preparing:
            Text("准备中 · \(job.model.title)")
        case .reviewing:
            TimelineView(.periodic(from: job.startedAt, by: 1)) { context in
                Text("审查中 \(ReviewActions.elapsed(since: job.startedAt, now: context.date)) · \(job.model.title)")
                    .monospacedDigit()
            }
        case .failed:
            Label("失败", systemImage: "exclamationmark.triangle.fill").labelStyle(TightLabelStyle())
                .foregroundStyle(Color.bellRed)
        }
    }
}

/// A saved report, in the window's list and on the panel's 代码审查 page.
struct RecordRow: View {
    let record: ReviewRecord

    /// The row's words, for the lists' search.
    static func searchText(_ record: ReviewRecord) -> [String] {
        [record.repositoryName, record.range, finished(record), record.model.title,
         record.mergeRequestNumber.map { "!\($0)" } ?? "", record.mergeRequestTitle ?? "", record.mergeRequestAuthor ?? ""]
    }

    /// What the MR is about: its title, which reviews keep from 2.23 on, else the range.
    private static func headline(_ record: ReviewRecord) -> String {
        record.mergeRequestTitle ?? record.range
    }

    /// Where and when: the repository and MR, the range when the title took its line,
    /// the author, and the day. The model is in the report and the search.
    private static func meta(_ record: ReviewRecord, now: Date) -> String {
        ([record.repositoryName + (record.mergeRequestNumber.map { " !\($0)" } ?? ""),
          record.mergeRequestTitle.map { _ in record.range }, record.mergeRequestAuthor.map { "提交人 \($0)" },
          day(record.finishedAt, now: now)] as [String?])
            .compactMap { $0 }.joined(separator: " · ")
    }

    private static func finished(_ record: ReviewRecord) -> String {
        record.finishedAt.formatted(date: .abbreviated, time: .shortened)
    }

    /// 今天 19:12, 昨天 14:28, else the date and weekday.
    static func day(_ date: Date, now: Date) -> String {
        SessionHistory.dayTitle(date, now: now) + " " + date.formatted(date: .omitted, time: .shortened)
    }

    var body: some View {
        TimelineView(.everyMinute) { context in
            VStack(alignment: .leading, spacing: 2) {
                Text(Self.headline(record)).fontWeight(.medium).lineLimit(1)
                Text(Self.meta(record, now: context.date))
                    .font(.rowMeta)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.vertical, 2)
        }
        // The title in full, as the row cuts it short.
        .help(Self.headline(record) + "\n" + Self.finished(record) + " · " + record.model.title)
        .accessibilityElement(children: .combine)
    }
}
