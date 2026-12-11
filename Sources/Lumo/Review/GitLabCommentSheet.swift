import AppKit
import BellCore
import BellUI
import SwiftUI

/// 发到 GitLab: the report's conclusion and findings as candidates, none ticked. Each
/// says whether it would sit on a line of the diff or go out as a thread, and why.
/// Nothing reaches GitLab until 发布 is pressed.
struct GitLabCommentSheet: View {
    let record: ReviewRecord
    let report: String
    /// Called with the ids posted, or none when closed without posting.
    let done: ([String]) -> Void

    private enum Phase: Equatable {
        case loading
        case failed(String)
        case ready(CommentTarget)
        case publishing(CommentTarget)
        case published(count: Int, onLines: Int)
    }

    @State private var phase = Phase.loading
    @State private var chosen: Set<String> = []
    @State private var previewing: Set<String> = []
    @State private var publishError: String?
    @State private var postedIDs: [String] = []
    private let posted: [String: Date]

    init(record: ReviewRecord, report: String, done: @escaping ([String]) -> Void) {
        self.record = record
        self.report = report
        self.done = done
        posted = CommentLog().load()[record.id] ?? [:]
    }

    private var target: CommentTarget? {
        switch phase {
        case .ready(let target), .publishing(let target): target
        case .loading, .failed, .published: nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("发到 GitLab").font(.title3.weight(.semibold))
                Text("!\(record.mergeRequestNumber.map(String.init) ?? "") \(record.mergeRequestTitle ?? record.range)")
                    .foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(20)
            Divider()
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            footer.padding(16)
        }
        .frame(width: 580, height: 560)
        .task { await load() }
    }

    @ViewBuilder private var content: some View {
        switch phase {
        case .loading:
            ProgressView("正在读 MR 的改动…")
        case .failed(let reason):
            ContentUnavailableView {
                Label("没法发到这个 MR", systemImage: "exclamationmark.triangle")
            } description: {
                Text(reason)
                ToolSetupHint(message: reason)
            } actions: {
                Button("重试") { Task { await load() } }
            }
        case .published(let count, let onLines):
            ContentUnavailableView {
                Label("已发布 \(count) 条评论", systemImage: "checkmark.circle")
            } description: {
                Text(onLines > 0 ? "其中 \(onLines) 条挂在代码行上，其余作为讨论发出。" : "都作为讨论发出。")
            } actions: {
                if let url = record.mergeRequest.flatMap(URL.init(string:)) {
                    Button("在浏览器打开 MR") { NSWorkspace.shared.open(url) }
                }
            }
        case .ready(let target), .publishing(let target):
            list(target)
        }
    }

    private func list(_ target: CommentTarget) -> some View {
        let candidates = GitLabComments.candidates(report: report, reviewedHead: record.head, target: target)
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if target.pendingDrafts > 0 {
                    InlineError("你在这个 MR 上还有 \(target.pendingDrafts) 条没发布的草稿评论。发布时会把它们一起发出去，所以请先在 GitLab 上发布或删除。")
                }
                if candidates.isEmpty {
                    ContentUnavailableView(
                        "报告里没找到可以发的条目", systemImage: "doc.text.magnifyingglass",
                        description: Text("只认带「结论」或「总结」的二级标题（如「## 结论」），和「### P1-1 标题」这样从 P0 到 P3 编号的问题标题。可以先编辑报告，改好标题再来。"))
                } else {
                    Text("勾选要发的条目。没勾选的不会发出。")
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(candidates.enumerated()), id: \.element.id) { index, candidate in
                            if index > 0 { CardDivider(leading: 12) }
                            row(candidate)
                        }
                    }
                    .modifier(SessionGroupSurface())
                }
            }
            .padding(20)
        }
    }

    private func row(_ candidate: CommentCandidate) -> some View {
        let sentAt = posted[candidate.id]
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                // Ticking one shows what will be posted, so nothing goes out unread.
                Toggle(isOn: Binding(get: { chosen.contains(candidate.id) },
                                     set: { picked in
                                         if picked {
                                             chosen.insert(candidate.id)
                                             previewing.insert(candidate.id)
                                         } else {
                                             chosen.remove(candidate.id)
                                         }
                                     })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(candidate.id == CommentCandidate.summaryID ? candidate.title : "\(candidate.id) \(candidate.title)")
                            .fontWeight(.medium).lineLimit(2)
                        Text(placement(candidate, sentAt: sentAt))
                            .font(.rowMeta)
                            .foregroundStyle(sentAt == nil && candidate.fallback != nil ? Color.amberText : .secondary)
                    }
                }
                .toggleStyle(.checkbox)
                .disabled(sentAt != nil || isPublishing)
                Spacer(minLength: 8)
                Button(previewing.contains(candidate.id) ? "收起" : "预览") {
                    if previewing.contains(candidate.id) { previewing.remove(candidate.id) } else { previewing.insert(candidate.id) }
                }
                .buttonStyle(.borderless)
            }
            if previewing.contains(candidate.id) {
                Text(candidate.note)
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(BellLayout.insetFill, in: RoundedRectangle(cornerRadius: 6))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private func placement(_ candidate: CommentCandidate, sentAt: Date?) -> String {
        if let sentAt { return "已在 \(sentAt.formatted(date: .abbreviated, time: .shortened)) 发过" }
        if let position = candidate.position { return "挂到 \(position.newPath):\(position.newLine)" }
        if let fallback = candidate.fallback { return fallback }
        return candidate.id == CommentCandidate.summaryID ? "作为一条总评论发出" : "作为讨论发出"
    }

    private var isPublishing: Bool {
        if case .publishing = phase { return true }
        return false
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if let publishError {
                InlineError(publishError).lineLimit(3)
            } else if target != nil {
                Text("以你的 GitLab 账号发出，同事都能看到，发出后要到 GitLab 上才能删除。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if case .published = phase {
                Button("完成") { done(postedIDs) }.keyboardShortcut(.defaultAction)
            } else {
                Button("取消") { done([]) }.keyboardShortcut(.cancelAction).disabled(isPublishing)
                Button(isPublishing ? "正在发布…" : chosen.isEmpty ? "发布" : "发布 \(chosen.count) 条") { Task { await publish() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(chosen.isEmpty || isPublishing || (target?.pendingDrafts ?? 1) > 0)
            }
        }
    }

    private func load() async {
        phase = .loading
        guard let mergeRequest = record.mergeRequest else {
            phase = .failed("这份报告没有记录 MR。")
            return
        }
        do {
            phase = .ready(try await GitLabComments.target(of: mergeRequest))
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    /// Async like `load()`: writing `@State` from inside a `Task` closure does not compile
    /// with Swift 6.4 ("self is immutable").
    private func publish() async {
        guard case .ready(let target) = phase else { return }
        let candidates = GitLabComments.candidates(report: report, reviewedHead: record.head, target: target)
            .filter { chosen.contains($0.id) }
        phase = .publishing(target)
        publishError = nil
        do {
            let onLines = try await GitLabComments.publish(candidates, to: target)
            postedIDs = candidates.map(\.id)
            phase = .published(count: candidates.count, onLines: onLines)
        } catch {
            publishError = error.localizedDescription
            phase = .ready(target)
        }
    }
}
