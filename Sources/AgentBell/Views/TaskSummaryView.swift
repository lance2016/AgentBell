import AppKit
import BellCore
import SwiftUI

/// 小结: what changed, why, and what was left out, written by Claude from the task's
/// sessions on request and editable in place. The problems it found wait under it until
/// they are kept as issues or dismissed.
struct TaskSummaryView: View {
    let task: DevTask
    let store: SessionStore
    let actions: TaskActions

    @FocusState private var focused: Bool
    @ViewState private var confirmingRegenerate = false
    @ViewState private var confirmingDelete = false
    /// Problems left unticked; all are ticked to start with.
    @ViewState private var unpicked: Set<String> = []
    @ViewState private var copied = false

    private var summaries: TaskSummaries { store.summaries }
    private var stage: TaskSummaries.Stage? { summaries.stages[task.id] }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            heading
            CardDivider()
            content
            if let problems = summaries.problems[task.id], !problems.isEmpty {
                CardDivider()
                problemsList(problems)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(SessionGroupSurface())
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

    private var heading: some View {
        HStack(spacing: 8) {
            Text("小结").font(.groupName)
            if let run = task.summaryRun, !task.summary.isEmpty {
                Text(run.at.formatted(.dateTime.month().day().hour().minute()) + " 生成")
                    .font(.rowDetail)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if stage?.running == true {
                inlineButton("停止", symbol: "stop") { summaries.cancel(task.id) }
                    .help("停止生成，不保存")
            } else if task.summary.isEmpty {
                inlineButton("生成小结", symbol: "doc.text") { summaries.start(task.id) }
                    .help("读这个任务所有会话的提问和回答，写出改了什么、为什么、哪些没做")
            } else {
                copyButton
                    .help("把小结复制到剪贴板，贴进 MR 描述")
                moreMenu
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .frame(height: 40)
        .accessibilityElement(children: .contain)
    }

    private var moreMenu: some View {
        Menu {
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

    /// Keeps the width of its longer label while it says 已复制, so the heading never shifts.
    private var copyButton: some View {
        Button { copy(task.summary) } label: {
            ZStack {
                Label("复制为 MR 描述", systemImage: "doc.on.doc")
                    .opacity(copied ? 0 : 1)
                    .accessibilityHidden(copied)
                Label("已复制", systemImage: "checkmark")
                    .opacity(copied ? 1 : 0)
                    .accessibilityHidden(!copied)
            }
            .font(.rowDetail)
            .padding(.horizontal, 6)
            .frame(height: BellLayout.inlineControlSize)
        }
        .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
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
        case nil:
            // Emptied while typing, the field stays until it loses focus.
            if task.summary.isEmpty && !focused {
                Text("从这个任务所有会话的提问和回答，写出改了什么、为什么这么做、哪些故意没做，可以复制成 MR 描述。开发中踩过的坑会单独列出来，确认后记成问题。")
                    .font(.rowDetail)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(12)
            } else {
                TextField("小结", text: Binding(get: { task.summary }, set: { setSummary($0) }), axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .lineLimit(1...40)
                    .focused($focused)
                    .padding(12)
                    .accessibilityLabel("小结")
            }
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
                        Text(problem.title).font(.rowTitle)
                        Text(problem.isSolved ? problem.resolution : "未解决，记成待处理")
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
        copied = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            copied = false
        }
    }
}
