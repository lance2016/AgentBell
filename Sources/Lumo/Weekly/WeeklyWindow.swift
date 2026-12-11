import AppKit
import BellCore
import BellUI
import Observation
import SwiftUI

/// What the weekly window shows, kept outside its views so a selection and the form's
/// choices survive closing the window.
@MainActor
@Observable
final class WeeklyWindowState {
    var selection: Set<String> = []
    var period: WeeklyPeriod = .thisWeek
    /// The panel's list search, kept while other pages are open.
    var query = ""
    /// Nil until the user picks one: the default from Settings applies.
    var model: ClaudeModel?
}

@MainActor
final class WeeklyWindowController {
    private let store: SessionStore
    private let weekly: WeeklyStore
    private let state = WeeklyWindowState()
    private let openSettings: () -> Void
    private lazy var window: NSWindow = {
        let host = NSHostingController(rootView: WeeklyView(
            store: store, weekly: weekly, state: state, openSettings: openSettings
        ))
        host.sceneBridgingOptions = [.toolbars]
        let window = NSWindow(contentViewController: host)
        window.title = "周报"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 700, height: 440)
        if !window.setFrameUsingName(Self.frameName) {
            window.setContentSize(NSSize(width: 900, height: 620))
            window.center()
        }
        window.setFrameAutosaveName(Self.frameName)
        return window
    }()

    private static let frameName = "Lumo.Weekly"

    init(store: SessionStore, weekly: WeeklyStore, openSettings: @escaping () -> Void) {
        self.store = store
        self.weekly = weekly
        self.openSettings = openSettings
        weekly.onFinish = { [weak self] id, title, body, failed in
            self?.finished(id: id, title: title, body: body, failed: failed)
        }
    }

    /// Opens the window on a report, or on the form for a new one when `id` is nil.
    func show(selecting id: String?) {
        weekly.reload()
        state.selection = id.map { [$0] } ?? []
        DockPresence.show(window)
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    /// Whether the panel or work window shows this report's progress to the user now.
    var isWatchedInPanel: (String) -> Bool = { _ in false }

    /// Say when a report is done, unless the user is looking at it.
    private func finished(id: String, title: String, body: String, failed: Bool) {
        guard !(NSApp.isActive && window.isKeyWindow && state.selection == [id]), !isWatchedInPanel(id) else { return }
        store.notifier.postBackground(.weekly, id: id, title: title, body: body, kind: failed ? .failed : .done)
    }
}

private struct WeeklyView: View {
    let store: SessionStore
    let weekly: WeeklyStore
    @Bindable var state: WeeklyWindowState
    let openSettings: () -> Void

    @ViewState private var pendingDeletion: Set<String> = []
    /// The report being written that the user asked to stop, from its page or the list's menu.
    @ViewState private var pendingStop: String?

    var body: some View {
        NavigationSplitView {
            WeeklySidebar(weekly: weekly, store: store, selection: $state.selection, delete: { pendingDeletion = deletable($0) },
                          stop: { pendingStop = $0 })
                .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 360)
        } detail: {
            detail
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button {
                    state.selection = []
                } label: {
                    Label("生成周报", systemImage: "square.and.pencil")
                }
                .help("生成周报（⌘N）")
                .keyboardShortcut("n")
            }
        }
        .confirmationDialog(
            pendingDeletion.count > 1 ? "删除 \(pendingDeletion.count) 份报告？" : "删除这份\(kind(pendingDeletion.first))？",
            isPresented: Binding(get: { !pendingDeletion.isEmpty }, set: { if !$0 { pendingDeletion = [] } })
        ) {
            Button("删除", role: .destructive) {
                weekly.delete(pendingDeletion)
                state.selection.subtract(pendingDeletion)
                pendingDeletion = []
            }
        } message: {
            Text("报告文件会一起删除，无法恢复，也不能再在终端继续这次会话。")
        }
        .confirmationDialog(
            "停止生成这份\(kind(pendingStop))？",
            isPresented: Binding(get: { pendingStop != nil }, set: { if !$0 { pendingStop = nil } })
        ) {
            Button("停止生成", role: .destructive) {
                if let id = pendingStop { weekly.cancel(id) }
                pendingStop = nil
            }
        } message: {
            Text("已经花掉的用量不会退回，也不会保存\(kind(pendingStop))。")
        }
        .onAppear { weekly.reload() }
    }

    /// 周报 or 月报, for what is asked about.
    private func kind(_ id: String?) -> String {
        id.flatMap { weekly.record($0)?.period ?? weekly.job($0)?.period }?.kind ?? "周报"
    }

    @ViewBuilder private var detail: some View {
        if state.selection.count > 1 {
            ContentUnavailableView {
                Label("已选择 \(state.selection.count) 项", systemImage: "doc.on.doc")
            } actions: {
                Button("删除…", role: .destructive) { pendingDeletion = deletable(state.selection) }
                    .disabled(deletable(state.selection).isEmpty)
            }
        } else if let id = state.selection.first, let job = weekly.job(id) {
            WeeklyJobDetail(job: job, weekly: weekly, stop: { pendingStop = job.id },
                            remove: { weekly.delete([job.id]) })
        } else if let id = state.selection.first, let record = weekly.record(id) {
            WeeklyReportDetail(record: record, weekly: weekly, store: store,
                               delete: { pendingDeletion = [record.id] })
        } else {
            NewWeeklyForm(store: store, weekly: weekly, state: state, openSettings: openSettings)
        }
    }

    /// Reports still being written are stopped, not deleted.
    private func deletable(_ ids: Set<String>) -> Set<String> {
        ids.filter { weekly.job($0)?.running != true }
    }
}

private struct WeeklySidebar: View {
    let weekly: WeeklyStore
    let store: SessionStore
    @Binding var selection: Set<String>
    let delete: (Set<String>) -> Void
    let stop: (String) -> Void

    @State private var query = ""

    private var running: [WeeklyStore.Job] {
        ReportSearch.filter(weekly.jobs.filter(\.running), query: query, text: WeeklyJobRow.searchText)
    }
    private var failed: [WeeklyStore.Job] {
        ReportSearch.filter(weekly.jobs.filter { !$0.running }, query: query, text: WeeklyJobRow.searchText)
    }
    private var records: [WeeklyRecord] {
        ReportSearch.filter(weekly.records, query: query, text: WeeklyRecordRow.searchText)
    }

    var body: some View {
        List(selection: $selection) {
            if !running.isEmpty {
                Section("进行中") {
                    ForEach(running) { WeeklyJobRow(job: $0).tag($0.id) }
                }
            }
            if !failed.isEmpty || !records.isEmpty {
                Section("已结束") {
                    ForEach(failed) { WeeklyJobRow(job: $0).tag($0.id) }
                    ForEach(records) {
                        WeeklyRecordRow(record: $0, revising: weekly.revisions.running.contains($0.id)).tag($0.id)
                    }
                }
            }
        }
        .searchable(text: $query, placement: .sidebar, prompt: "搜索周报和月报")
        .overlay {
            if weekly.jobs.isEmpty && weekly.records.isEmpty {
                ContentUnavailableView("还没有周报", systemImage: "calendar",
                                       description: Text("生成的周报会保存在这里，可以随时修改。"))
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
        if ids.count == 1, let id = ids.first, let record = weekly.record(id) {
            WeeklyRecordMenu(record: record, store: store, archive: weekly.archive)
            Divider()
            Button("删除…", role: .destructive) { delete(ids) }
        } else if ids.count == 1, let id = ids.first, let job = weekly.job(id) {
            if job.running {
                Button("停止生成…") { stop(id) }
            } else {
                Button("重试") { weekly.retry(id) }
                Button("移除", role: .destructive) { weekly.delete(ids) }
            }
        } else if ids.count > 1 {
            Button("删除 \(ids.count) 项…", role: .destructive) { delete(ids) }
        }
    }
}

/// A report still being written or failed, in the window's list and on the panel's page.
struct WeeklyJobRow: View {
    let job: WeeklyStore.Job

    /// The row's words, for the lists' search.
    static func searchText(_ job: WeeklyStore.Job) -> [String] {
        [job.title, job.model.title]
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            // A failed one lines up with the saved reports it is listed among; 失败 says it.
            if job.running {
                ProgressView().controlSize(.small).frame(width: 16)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(job.title).fontWeight(.medium).lineLimit(1)
                status.font(.rowMeta).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .help(job.title)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var status: some View {
        switch job.stage {
        case .collecting:
            Text("正在读取会话记录 · \(job.model.title)")
        case .writing:
            TimelineView(.periodic(from: job.startedAt, by: 1)) { context in
                Text("Claude 正在写 \(ReviewActions.elapsed(since: job.startedAt, now: context.date)) · \(job.model.title)")
                    .monospacedDigit()
            }
        case .failed:
            Label("失败", systemImage: "exclamationmark.triangle.fill").labelStyle(TightLabelStyle())
                .foregroundStyle(Color.bellRed)
        }
    }
}

/// A saved report, in the window's list and on the panel's page.
struct WeeklyRecordRow: View {
    let record: WeeklyRecord
    /// Claude is rewriting it as asked.
    var revising = false

    /// The row's words, for the lists' search.
    static func searchText(_ record: WeeklyRecord) -> [String] {
        [record.title, finished(record), record.model.title]
    }

    private static func finished(_ record: WeeklyRecord) -> String {
        record.finishedAt.formatted(date: .abbreviated, time: .shortened)
    }

    /// A title and one line of meta, as a saved review; the model is in the help and the search.
    var body: some View {
        TimelineView(.everyMinute) { context in
            VStack(alignment: .leading, spacing: 2) {
                Text(record.title).fontWeight(.medium).lineLimit(1)
                if revising {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text("Claude 正在按要求改写")
                    }
                    .font(.rowMeta)
                    .foregroundStyle(.secondary)
                } else {
                    Text("\(record.sessionCount) 个会话 · \(record.turnCount) 轮对话 · \(RecordRow.day(record.finishedAt, now: context.date))")
                        .font(.rowMeta)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.vertical, 2)
        }
        .help(record.title + "\n" + Self.finished(record) + " · " + record.model.title)
        .accessibilityElement(children: .combine)
    }
}

/// A saved report's actions in a list's menu, the same in the window and on the panel's
/// page, and as a review's: open, reveal, copy, continue in the terminal.
struct WeeklyRecordMenu: View {
    let record: WeeklyRecord
    let store: SessionStore
    let archive: WeeklyArchive

    var body: some View {
        Button("用默认应用打开") { WeeklyActions.open(record) }
        Button("在访达中显示") { WeeklyActions.reveal(record) }
        Button("复制\(record.period.kind)") {
            guard let report = archive.report(record) else { return }
            NSPasteboard.general.clearContents()
            if NSPasteboard.general.setString(report, forType: .string) {
                AccessibilityNotification.Announcement("已复制").post()
            }
        }
        Button("在终端继续") { WeeklyActions.resume(record, store: store) }
            .disabled(!WeeklyActions.canResume(record))
    }
}
