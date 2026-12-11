import AppKit
import BellCore
import BellUI
import SwiftUI

/// 待我审查: the MRs waiting on the user first; reviewed, handled, draft and quiet ones
/// folded away. A row readies a review of its MR, shows the one under way, or opens the
/// report when the latest commit has one.
struct AssignedList: View {
    let assigned: AssignedReviewStore
    let peers: PeerExchange
    @Binding var query: String
    var searchFocusRequest = 0
    /// The projects on this Mac, to mark the MRs none of them is a checkout of.
    let repositories: [String]
    let review: (AssignedMergeRequest) -> Void
    let openReport: (String) -> Void

    @State private var showsOthers = false
    /// The GitLab projects the repositories are checkouts of; nil until known.
    @State private var localProjects: Set<String>?

    var body: some View {
        let requests = ReportSearch.filter(assigned.requests, query: query, text: Self.searchText)
        let waiting = requests.filter { AssignedReviews.waits($0, standing: assigned.standing(of: $0)) }
        let others = requests.filter { !waiting.contains($0) }
        VStack(spacing: 0) {
            if !assigned.requests.isEmpty {
                ReportSearchField(prompt: "搜索 MR 标题或提交人", text: $query, focusRequest: searchFocusRequest)
                    .padding(.top, BellLayout.inset)
                    .centeredColumn(maxWidth: BellLayout.readingWidth)
            }
            statusBar
                .padding(.top, assigned.requests.isEmpty ? BellLayout.inset : 6)
                .centeredColumn(maxWidth: BellLayout.readingWidth)
            ScrollView {
                VStack(spacing: BellLayout.sectionGap) {
                    if assigned.requests.isEmpty {
                        empty
                    } else if requests.isEmpty {
                        ContentUnavailableView("没有匹配的 MR", systemImage: "magnifyingglass")
                    } else {
                        if waiting.isEmpty {
                            Text("没有等你审查的 MR").foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 12)
                        } else {
                            card {
                                WaitingHeader(title: "等你审查 \(waiting.count)",
                                              note: "看过不会减少，审过或标为已处理后才不计数")
                                CardDivider(leading: 12)
                                rows(waiting)
                            }
                        }
                        if !others.isEmpty {
                            card { othersSection(others) }
                        }
                    }
                }
                .workspaceColumn(maxWidth: BellLayout.readingWidth, top: 10)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { assigned.refreshIfStale() }
        .task(id: repositories) {
            let paths = await ReviewRunner.originPaths(of: repositories.map { URL(fileURLWithPath: $0, isDirectory: true) })
            localProjects = Set(paths.map { $0.lowercased() })
        }
    }

    /// What the search matches: the MR's number and title, and its author.
    private static func searchText(_ request: AssignedMergeRequest) -> [String] {
        ["!\(request.iid) \(request.title)", request.author]
    }

    /// When GitLab was last asked, or why it could not be, and 刷新.
    private var statusBar: some View {
        HStack(spacing: 8) {
            switch assigned.phase {
            case .checking:
                ProgressView().controlSize(.small)
                Text("正在查 GitLab…").foregroundStyle(.secondary)
            case .failed(let reason) where !assigned.requests.isEmpty:
                // Says how old the list kept is, as it is not this moment's.
                let failure = "没能更新" + (assigned.checkedAt.map { "，列表停在 \(RecordRow.day($0, now: Date()))" } ?? "")
                    + "：\(reason)"
                Text(failure).foregroundStyle(Color.bellRed).lineLimit(1).help(failure)
            case .idle, .failed:
                if let checkedAt = assigned.checkedAt {
                    Text("\(RecordRow.day(checkedAt, now: Date())) 查过，每小时自动查一次")
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            Button {
                assigned.refresh()
            } label: {
                Label("刷新", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .disabled(assigned.phase == .checking)
            .help("现在去 GitLab 查一次")
        }
        .font(.rowMeta)
        .padding(.horizontal, 12)
        .frame(minHeight: 24)
    }

    @ViewBuilder private var empty: some View {
        switch assigned.phase {
        case .failed(let reason):
            ContentUnavailableView {
                Label("查不到等你审查的 MR", systemImage: "exclamationmark.triangle")
            } description: {
                Text(reason)
                ToolSetupHint(message: reason)
            } actions: {
                Button("重试") { assigned.refresh() }
            }
        case .checking where assigned.checkedAt == nil:
            ProgressView().padding(.top, 40)
        case .idle, .checking:
            ContentUnavailableView(
                "没有等你审查的 MR", systemImage: "checkmark.circle",
                description: Text("同事在 GitLab 上把你设为审查人后，MR 会出现在这里。点一下会填好审查表单，确认后开始审查。"))
        }
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) { content() }
            .modifier(SessionGroupSurface())
    }

    @ViewBuilder private func rows(_ requests: [AssignedMergeRequest]) -> some View {
        ForEach(Array(requests.enumerated()), id: \.element.id) { index, request in
            if index > 0 { CardDivider(leading: 12) }
            row(request)
        }
    }

    private func row(_ request: AssignedMergeRequest) -> some View {
        let standing = assigned.standing(of: request)
        let muted = peers.isMuted(request.url)
        return HStack(spacing: 4) {
            Button { primary(request, standing) } label: {
                AssignedRow(request: request, standing: standing, nudges: peers.nudges.received(for: request.url),
                            muted: muted,
                            missingRepository: localProjects.map { !$0.contains(request.project.lowercased()) } ?? false)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 12)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
            }
            .buttonStyle(BellButtonStyle())
            // The title in full, as the row cuts it short; what a click does is the hint.
            .help("!\(request.iid) \(request.title)")
            .accessibilityHint(Self.primaryTitle(standing))
            Button {
                openInBrowser(request)
            } label: {
                Label("在浏览器打开", systemImage: "arrow.up.forward.square").labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
            .help("在浏览器打开 MR")
            .padding(.trailing, 8)
        }
        .contextMenu {
            switch standing {
            case .reviewing(let id), .failed(let id):
                // Not a second review of it: the one under way or failed is where to go.
                Button(Self.primaryTitle(standing)) { openReport(id) }
            case .unreviewed, .updated, .reviewed, .handled:
                Button("开始审查…") { review(request) }
            }
            if let id = standing.reportID {
                Button("打开上次的报告") { openReport(id) }
            }
            switch standing {
            case .handled:
                Button("移回待审") { assigned.setHandled(request, false) }
            case .unreviewed, .updated, .failed:
                Button("标为已处理") { assigned.setHandled(request, true) }
            case .reviewing, .reviewed:
                EmptyView()
            }
            Divider()
            Button(muted ? "恢复戳一戳提醒" : "不再提醒这个 MR") { peers.setMuted(request.url, !muted) }
            if !muted {
                Text("同事再戳时，会看到你关了这个 MR 的提醒")
            }
            Divider()
            Button("在浏览器打开") { openInBrowser(request) }
            Button("复制链接") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(request.url, forType: .string)
            }
        }
    }

    private func primary(_ request: AssignedMergeRequest, _ standing: ReviewStanding) {
        switch standing {
        case .reviewed(let id), .reviewing(let id), .failed(let id): openReport(id)
        case .unreviewed, .updated, .handled: review(request)
        }
    }

    private static func primaryTitle(_ standing: ReviewStanding) -> String {
        switch standing {
        case .unreviewed, .handled: "开始审查…"
        case .updated: "有新提交，再审一次…"
        case .reviewed: "打开报告"
        case .reviewing: "看进度"
        case .failed: "查看失败原因"
        }
    }

    private func openInBrowser(_ request: AssignedMergeRequest) {
        if let url = URL(string: request.url) { NSWorkspace.shared.open(url) }
    }

    @ViewBuilder private func othersSection(_ requests: [AssignedMergeRequest]) -> some View {
        Button {
            showsOthers.toggle()
        } label: {
            HStack(spacing: 8) {
                Label("其他 \(requests.count)", systemImage: showsOthers ? "chevron.down" : "chevron.right")
                    .font(.groupName)
                Text("已审过、已处理、草稿，或 \(AssignedReviews.recentDays) 天没有更新")
                    .font(.rowMeta).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 12)
        .frame(height: 40)
        .help(showsOthers ? "收起" : "展开")
        if showsOthers {
            CardDivider(leading: 12)
            rows(requests)
        }
    }
}

/// One MR in 待我审查: which MR, whose, and whether it has been reviewed.
struct AssignedRow: View {
    let request: AssignedMergeRequest
    let standing: ReviewStanding
    /// The nudges about it in the last day, latest first.
    var nudges: [NudgeNote] = []
    /// Its nudges are turned down.
    var muted = false
    /// No project on this Mac is a checkout of its repository.
    var missingRepository = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(isFailed ? Color.bellRed : .secondary)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text("!\(request.iid) \(request.title)").fontWeight(.medium).lineLimit(1)
                Text("提交人 \(request.author) · \(request.repositoryName)").lineLimit(1).foregroundStyle(.secondary)
                Text(detail).font(.rowMeta).foregroundStyle(.secondary).lineLimit(1)
                if let nudge = nudges.first {
                    Label(nudges.count == 1 ? "\(nudge.person) 戳了戳你" : "\(nudge.person) 等人戳了你 \(nudges.count) 次",
                          systemImage: "hand.point.right")
                        .font(.rowMeta).foregroundStyle(Color.amberText).lineLimit(1)
                }
                if muted {
                    Label("已关掉这个 MR 的戳一戳", systemImage: "bell.slash")
                        .font(.rowMeta).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var isFailed: Bool {
        if case .failed = standing { return true }
        return false
    }

    private var icon: String {
        switch standing {
        case .unreviewed: "text.magnifyingglass"
        case .updated: "arrow.triangle.2.circlepath"
        case .reviewed, .handled: "checkmark.circle"
        case .reviewing: "hourglass"
        case .failed: "exclamationmark.triangle"
        }
    }

    private var detail: String {
        var parts: [String] = []
        switch standing {
        case .unreviewed: parts.append("未审")
        case .updated: parts.append("审过后有新提交")
        case .reviewed: parts.append("已审")
        case .reviewing: parts.append("审查中")
        case .failed: parts.append("审查失败")
        case .handled: parts.append("已标为处理，有新提交时再出现")
        }
        if missingRepository { parts.append("本机没有这个仓库") }
        if request.isDraft { parts.append("草稿") }
        parts.append("更新于 " + request.updatedAt.formatted(.relative(presentation: .named)))
        return parts.joined(separator: " · ")
    }
}
