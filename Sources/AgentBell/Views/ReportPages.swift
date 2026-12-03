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

    @State private var pendingDeletion: String?
    @State private var pendingStop: String?

    var body: some View {
        Group {
            if state.showsReportDetail {
                ReportWorkspaceBar(back: state.closeReportDetail,
                                   detach: state.reportRecordID.map { id in { detach(id) } }) {
                    if let id = state.reportRecordID {
                        if let job = reviews.job(id) {
                            JobDetail(job: job, reviews: reviews, stop: { pendingStop = id })
                        } else if let record = reviews.record(id) {
                            ReportDetail(record: record, reviews: reviews, store: store,
                                         openTask: openTask, delete: { pendingDeletion = id }, embedded: true)
                                .id(id)
                        } else {
                            ContentUnavailableView("找不到审查记录", systemImage: "doc.questionmark")
                        }
                    } else {
                        NewReviewForm(store: store, reviews: reviews, state: state.reviewWorkspace,
                                      openSettings: openSettings)
                    }
                }
            } else {
                let running = reviews.jobs.filter(\.running).map(\.id)
                let finished = reviews.jobs.filter { !$0.running }.map(\.id) + reviews.records.map(\.id)
                ReportCards(running: ("进行中", running), finished: finished,
                            open: { state.openReportRecord($0, on: .reviews) }) { id in
                    if let job = reviews.job(id) {
                        JobRow(job: job)
                    } else if let record = reviews.record(id) {
                        RecordRow(record: record)
                    }
                } empty: {
                    ContentUnavailableView("还没有审查", systemImage: "text.magnifyingglass",
                                           description: Text("用「新建审查」发起，完成的报告会列在这里。"))
                }
            }
        }
        .onAppear { reviews.reload() }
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
}

/// Saved weekly reports keep the same inline Markdown editor used by the detached view.
struct WeeklyPage: View {
    let weekly: WeeklyStore
    let store: SessionStore
    let state: PanelState
    let detach: (String) -> Void
    let openSettings: () -> Void

    @State private var pendingDeletion: String?
    @State private var pendingStop: String?

    var body: some View {
        Group {
            if state.showsReportDetail {
                let activeJobID = state.reportRecordID.flatMap { weekly.job($0)?.id }
                ReportWorkspaceBar(back: state.closeReportDetail,
                                   detach: activeJobID.map { id in { detach(id) } }) {
                    if let id = state.reportRecordID {
                        if let job = weekly.job(id) {
                            WeeklyJobDetail(job: job, weekly: weekly, stop: { pendingStop = id })
                        } else if let record = weekly.record(id) {
                            WeeklyReportDetail(record: record, archive: weekly.archive, store: store,
                                               delete: { pendingDeletion = id }, embedded: true,
                                               detach: {
                                state.closeReportDetail()
                                detach(id)
                            })
                            .id(id)
                        } else {
                            ContentUnavailableView("找不到周报", systemImage: "doc.questionmark")
                        }
                    } else {
                        NewWeeklyForm(store: store, weekly: weekly, state: state.weeklyWorkspace,
                                      openSettings: openSettings)
                    }
                }
            } else {
                let running = weekly.jobs.filter(\.running).map(\.id)
                let finished = weekly.jobs.filter { !$0.running }.map(\.id) + weekly.records.map(\.id)
                ReportCards(running: ("进行中", running), finished: finished,
                            open: { state.openReportRecord($0, on: .weekly) }) { id in
                    if let job = weekly.job(id) {
                        WeeklyJobRow(job: job)
                    } else if let record = weekly.record(id) {
                        WeeklyRecordRow(record: record)
                    }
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
                Button(action: back) { Label("返回列表", systemImage: "chevron.left") }
                    .buttonStyle(.borderless)
            } trailing: {
                if let detach {
                    Button(action: detach) { Label("在独立窗口打开", systemImage: "macwindow") }
                        .buttonStyle(.borderless)
                }
            }
            content()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

/// What still runs on a card, the finished ones on a card under it.
private struct ReportCards<Row: View, Empty: View>: View {
    let running: (title: String, ids: [String])
    let finished: [String]
    let open: (String) -> Void
    @ViewBuilder let row: (String) -> Row
    @ViewBuilder let empty: () -> Empty

    var body: some View {
        ScrollView {
            VStack(spacing: BellLayout.sectionGap) {
                if running.ids.isEmpty && finished.isEmpty {
                    empty()
                }
                if !running.ids.isEmpty {
                    card(running.title, ids: running.ids)
                }
                if !finished.isEmpty {
                    card("已结束", ids: finished)
                }
            }
            .workspaceColumn(maxWidth: BellLayout.readingWidth)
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
            }
        }
        .modifier(SessionGroupSurface())
    }
}
