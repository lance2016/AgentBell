import AppKit
import BellCore
import SwiftUI

/// 小结: what changed, why, and what was left out, written by Claude from the task's
/// sessions on request. Folded to its line outside the stages it matters in; 打开 reads
/// and edits it in a window of its own, 编辑 in place. The problems it found wait under
/// it until they are kept as issues or dismissed.
struct TaskSummaryView: View {
    let task: DevTask
    let store: SessionStore
    let actions: TaskActions
    /// Nil while there is nothing to fold: no summary, none being written.
    let fold: RecordFold?

    @FocusState private var focused: Bool
    /// The Markdown source is in a field; ends with 完成, Esc or a click elsewhere.
    @ViewState private var editing = false
    @ViewState private var confirmingRegenerate = false
    @ViewState private var confirmingDelete = false
    /// Problems left unticked; all are ticked to start with.
    @ViewState private var unpicked: Set<String> = []

    private var summaries: TaskSummaries { store.summaries }
    private var stage: TaskSummaries.Stage? { summaries.stages[task.id] }
    /// The latest linked directory still on disk: where the MR's branch is read.
    private var mergeRequestDirectory: String? {
        task.recentDirectories.first { FileManager.default.fileExists(atPath: $0) }
    }

    var body: some View {
        TaskRecordRow(title: "小结", fold: fold, note: warning) {
            detail
        } actions: {
            headingActions
        } content: {
            if !idleAndEmpty {
                CardDivider(leading: 12)
                content
            }
            if let problems = summaries.problems[task.id], !problems.isEmpty {
                CardDivider(leading: 12)
                problemsList(problems)
            }
        }
        .confirmationDialog("重新生成小结？", isPresented: $confirmingRegenerate) {
            Button("重新生成") { summaries.start(task.id) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("新的小结会替换现在这份，手改过的内容也会被替换。")
        }
        .confirmationDialog("删除小结？", isPresented: $confirmingDelete) {
            Button("删除小结", role: .destructive) { setSummary("") }
            Button("取消", role: .cancel) {}
        } message: {
            Text("summary.md 会移到废纸篓。")
        }
    }

    // MARK: - Heading

    /// Nothing written and nothing running: the row is its hint alone.
    /// Emptied while typing, the field stays until editing ends.
    private var idleAndEmpty: Bool { stage == nil && task.summary.isEmpty && !editing }

    @ViewBuilder private var detail: some View {
        if idleAndEmpty {
            Text("从会话里整理出改了什么、为什么这么做，可以直接当 MR 描述")
        } else if stage?.running == true {
            Text("正在生成…")
        } else if case .failed = stage {
            Text("生成失败，展开看原因").foregroundStyle(Color.bellRed)
        } else if !task.summary.isEmpty {
            Text(task.summaryRun.map { $0.at.formatted(.dateTime.month().day().hour().minute()) + " 生成" } ?? "手写")
        }
    }

    /// What may make the summary out of date, on a line of its own under the heading so
    /// a narrow card wraps it instead of cutting it off.
    private var warning: Text? {
        guard !idleAndEmpty, stage?.running != true, !task.summary.isEmpty else { return nil }
        if case .failed = stage { return nil }
        var parts: [String] = []
        if task.sessionsAfterSummary > 0 { parts.append("生成之后又有 \(task.sessionsAfterSummary) 个会话") }
        if let problems = summaries.problems[task.id], !problems.isEmpty {
            parts.append("\(problems.count) 个问题待确认")
        }
        return parts.isEmpty ? nil : Text(parts.joined(separator: "，")).foregroundStyle(Color.amberText)
    }

    @ViewBuilder private var headingActions: some View {
        if stage?.running == true {
            inlineButton("停止", symbol: "stop") { summaries.cancel(task.id) }
                .help("停止生成，不保存")
        } else if editing {
            inlineButton("完成", symbol: "checkmark") { editing = false }
                .help("结束编辑（Esc）")
        } else if task.summary.isEmpty {
            inlineButton("生成小结", symbol: "doc.text") { summaries.start(task.id) }
                .help("读这个任务所有会话的提问和回答，写出改了什么、为什么、哪些没做")
        } else {
            inlineButton("打开", symbol: "macwindow") { actions.openSummary(task.id) }
                .help("在单独的窗口里看全文和编辑，可以和终端并排放")
            // Create or update is only known once the branch is read: the form says which.
            inlineButton("提交 MR", symbol: "arrow.triangle.pull") {
                if let mergeRequestDirectory { store.mergeRequests.open(task.id, directory: mergeRequestDirectory) }
            }
            .disabled(mergeRequestDirectory == nil)
            .help(mergeRequestDirectory == nil
                  ? "任务没有关联的工作区，不知道提交哪个分支"
                  : "检查分支后，用小结作描述提交 GitLab MR，可以指定指派人和评审人")
            moreMenu
        }
    }

    private var moreMenu: some View {
        Menu {
            Button("在这里编辑", systemImage: "pencil") {
                fold?.set(true)
                editing = true
            }
            Button("复制为 MR 描述", systemImage: "doc.on.doc") { copy(task.summary) }
            if let mergeRequest = task.mergeRequest, let url = URL(string: mergeRequest.url) {
                Button("打开 MR", systemImage: "safari") { NSWorkspace.shared.open(url) }
            }
            Divider()
            Button("重新生成…", systemImage: "arrow.clockwise") { confirmingRegenerate = true }
            if let run = task.summaryRun, run.sessionID != nil {
                Button("在终端继续", systemImage: "terminal") { actions.continueSummary(run) }
            }
            Divider()
            Button("删除小结…", systemImage: "trash", role: .destructive) { confirmingDelete = true }
        } label: {
            Image(systemName: "ellipsis")
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
        .fixedSize()
        .frame(width: BellLayout.inlineControlSize, height: BellLayout.inlineControlSize)
        .help("更多")
        .accessibilityLabel("小结的更多操作")
    }

    // MARK: - Content

    @ViewBuilder private var content: some View {
        switch stage {
        case .reading, .writing:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(stage == .reading ? "正在读会话记录…" : "正在写小结，通常要一两分钟…")
                    .font(.rowDetail)
                    .foregroundStyle(.secondary)
            }
            .padding(12)
        case .failed(let message):
            VStack(alignment: .leading, spacing: 8) {
                Text(message)
                    .font(.rowDetail)
                    .foregroundStyle(Color.bellRed)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                HStack(spacing: 8) {
                    Button("重试") { summaries.start(task.id) }
                    Button("关闭") { summaries.dismissFailure(task.id) }
                }
                .controlSize(.small)
            }
            .padding(12)
        case nil where editing:
            TextField("小结", text: Binding(get: { task.summary }, set: { setSummary($0) }), axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 13, design: .monospaced))
                .lineLimit(1...40)
                .focused($focused)
                .onExitCommand { editing = false }
                .onChange(of: focused) { _, isFocused in
                    if !isFocused { editing = false }
                }
                // After the field is on screen.
                .onAppear { Task { @MainActor in focused = true } }
                .padding(12)
                .accessibilityLabel("小结")
        case nil:
            MarkdownReport(task.summary)
                .padding(12)
        }
    }

    private func problemsList(_ problems: [TaskSummary.Problem]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("会话里还提到 \(problems.count) 个开发中遇到的问题，要记下吗？")
                .font(.rowDetail)
                .foregroundStyle(.secondary)
            ForEach(problems) { problem in
                Toggle(isOn: Binding(
                    get: { !unpicked.contains(problem.title) },
                    set: { on in
                        if on { unpicked.remove(problem.title) } else { unpicked.insert(problem.title) }
                    }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(MarkdownReport.inline(problem.title)).font(.rowTitle)
                        Text(MarkdownReport.inline(problem.isSolved ? problem.resolution : "未解决，记成待处理"))
                            .font(.rowDetail)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.checkbox)
            }
            HStack(spacing: 8) {
                let picked = problems.filter { !unpicked.contains($0.title) }
                Button("记下 \(picked.count) 条") {
                    summaries.keep(picked, for: task.id)
                    unpicked = []
                }
                .disabled(picked.isEmpty)
                Button("不用了") {
                    summaries.dismissProblems(task.id)
                    unpicked = []
                }
            }
            .controlSize(.small)
        }
        .padding(12)
    }

    // MARK: - Pieces

    private func inlineButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.rowDetail)
                .padding(.horizontal, 6)
                .frame(height: BellLayout.inlineControlSize)
        }
        .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
    }

    private func setSummary(_ text: String) {
        store.tasks.update(task.id) { current in
            var next = current
            next.summary = text
            return next
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
