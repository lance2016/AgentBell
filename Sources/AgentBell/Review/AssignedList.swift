import AppKit
import BellCore
import SwiftUI

/// 待我审查: the MRs waiting on the user first; reviewed, draft and quiet ones folded away.
/// A row starts a review of its MR, or opens the report when the latest commit has one.
struct AssignedList: View {
    let assigned: AssignedReviewStore
    let peers: PeerExchange
    let review: (AssignedMergeRequest) -> Void
    let openReport: (String) -> Void

    @State private var showsOthers = false

    var body: some View {
        let requests = assigned.requests
        let waiting = requests.filter { AssignedReviews.waits($0, standing: assigned.standing(of: $0)) }
        let others = requests.filter { !waiting.contains($0) }
        VStack(spacing: 0) {
            statusBar
                .padding(.top, BellLayout.inset)
                .centeredColumn(maxWidth: BellLayout.readingWidth)
            ScrollView {
                VStack(spacing: BellLayout.sectionGap) {
                    if requests.isEmpty {
                        empty
                    } else {
                        if waiting.isEmpty {
                            Text("没有等你审查的 MR").foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 12)
                        } else {
                            card { rows(waiting) }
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
    }

    /// When GitLab was last asked, or why it could not be, and 刷新.
    private var statusBar: some View {
        HStack(spacing: 8) {
            switch assigned.phase {
            case .checking:
                ProgressView().controlSize(.small)
                Text("正在查 GitLab…").foregroundStyle(.secondary)
            case .failed(let reason) where !assigned.requests.isEmpty:
                Text("没能更新：\(reason)").foregroundStyle(Color.bellRed).lineLimit(1).help(reason)
            case .idle, .failed:
                if let checkedAt = assigned.checkedAt {
                    Text("\(checkedAt.formatted(date: .omitted, time: .shortened)) 查过，每小时自动查一次")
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
            } actions: {
                Button("重试") { assigned.refresh() }
            }
        case .checking where assigned.checkedAt == nil:
            ProgressView().padding(.top, 40)
        case .idle, .checking:
            ContentUnavailableView(
                "没有等你审查的 MR", systemImage: "checkmark.circle",
                description: Text("同事在 GitLab 上把你设为审查人后，MR 会出现在这里，点一下就能开始审查。"))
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
        return HStack(spacing: 4) {
            Button { primary(request, standing) } label: {
                AssignedRow(request: request, standing: standing, nudges: peers.nudges.received(for: request.url))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 12)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
            }
            .buttonStyle(BellButtonStyle())
            .help(Self.primaryTitle(standing))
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
            Button("开始审查") { review(request) }
            if let id = standing.reportID {
                Button("打开上次的报告") { openReport(id) }
            }
            Divider()
            let muted = peers.isMuted(request.url)
            Button(muted ? "恢复戳一戳提醒" : "不再提醒这个 MR") { peers.setMuted(request.url, !muted) }
            Divider()
            Button("在浏览器打开") { openInBrowser(request) }
            Button("复制链接") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(request.url, forType: .string)
            }
        }
    }

    private func primary(_ request: AssignedMergeRequest, _ standing: ReviewStanding) {
        if case .reviewed(let id) = standing { openReport(id) } else { review(request) }
    }

    private static func primaryTitle(_ standing: ReviewStanding) -> String {
        switch standing {
        case .unreviewed: "开始审查"
        case .updated: "有新提交，再审一次"
        case .reviewed: "打开报告"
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
                Text("已审过、草稿，或 \(AssignedReviews.recentDays) 天没有更新")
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

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon).foregroundStyle(.secondary).frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text("!\(request.iid) \(request.title)").fontWeight(.medium).lineLimit(1)
                Text("提交人 \(request.author) · \(request.repositoryName)").lineLimit(1).foregroundStyle(.secondary)
                Text(detail).font(.rowMeta).foregroundStyle(.secondary).lineLimit(1)
                if let nudge = nudges.first {
                    Label(nudges.count == 1 ? "\(nudge.person) 戳了你" : "\(nudge.person) 等人戳了你 \(nudges.count) 次",
                          systemImage: "hand.point.right")
                        .font(.rowMeta).foregroundStyle(Color.amberText).lineLimit(1)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var icon: String {
        switch standing {
        case .unreviewed: "text.magnifyingglass"
        case .updated: "arrow.triangle.2.circlepath"
        case .reviewed: "checkmark.circle"
        }
    }

    private var detail: String {
        var parts: [String] = []
        switch standing {
        case .unreviewed: parts.append("未审")
        case .updated: parts.append("审过后有新提交")
        case .reviewed: parts.append("已审")
        }
        if request.isDraft { parts.append("草稿") }
        parts.append("更新于 " + request.updatedAt.formatted(.relative(presentation: .named)))
        return parts.joined(separator: " · ")
    }
}
