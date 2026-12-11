import AppKit
import BellCore
import BellUI
import SwiftUI
import UniformTypeIdentifiers

struct TaskReviewSelection: Equatable {
    let taskID: UUID
    let number: Int
}

/// 审查: the review reports hung on a task, a round each. A report opens in place to read
/// it, hand it to a new session, fill in what was done, and copy that back to the reviewer.
struct TaskReviewsView: View {
    let task: DevTask
    let tasks: TaskStore
    let actions: TaskActions
    /// Holds whether the box for a report is open, so Esc closes the box, not the page.
    let state: PanelState
    @Binding var draft: String
    /// Outcomes being confirmed, by round: kept in `PanelState`, so folding the report or
    /// leaving the tab loses nothing.
    @Binding var outcomes: [Int: String]

    private var adding: Bool { state.addingReviewTo == task.id }
    @ViewState private var expanded: Int?

    var body: some View {
        TaskRecordRow(title: "审查") {
            detail
        } actions: {
            if !adding {
                addButton { state.addingReviewTo = task.id }
            }
        } content: {
            if adding {
                CardDivider(leading: 12)
                ReviewComposer(onSave: { text in
                    tasks.addReview(TaskReview(report: text, createdAt: Date()), to: task.id)
                    state.addingReviewTo = nil
                    draft = ""
                }, onCancel: { _ = state.cancelTaskForm(in: task) }, text: $draft)
                .padding(12)
            }
            // Newest round first: it is the one being worked on.
            ForEach(task.reviews.reversed()) { review in
                CardDivider(leading: 12)
                row(review)
            }
        }
        .onChange(of: state.reviewToOpen, initial: true) { _, selection in
            guard let selection, selection.taskID == task.id else { return }
            expanded = selection.number
            state.reviewToOpen = nil
        }
        .dismissedByEscape(expanded != nil, in: state) { expanded = nil }
    }

    private func addButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label("添加审查报告", systemImage: "text.badge.checkmark")
                .font(.rowDetail)
                .padding(.horizontal, 6)
                .frame(height: BellLayout.inlineControlSize)
        }
        .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
        .help("贴进或读入一份审查报告，之后开会话逐条处理")
    }

    @ViewBuilder private var detail: some View {
        let open = task.reviews.count { !$0.isHandled }
        if task.reviews.isEmpty && !adding {
            Text("添加报告或粘贴审查意见")
        } else if open > 0 {
            Text("\(open) 份待处理").monospacedDigit()
        }
    }

    @ViewBuilder private func row(_ review: TaskReview) -> some View {
        let isExpanded = expanded == review.number
        VStack(alignment: .leading, spacing: 0) {
            Button { expanded = isExpanded ? nil : review.number } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: review.isHandled ? "checkmark.circle.fill" : "text.bubble")
                        .font(.system(size: 12))
                        .foregroundStyle(review.isHandled ? Color.greenLamp : .secondary)
                        .frame(width: 14)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(review.title).font(.rowTitle).lineLimit(isExpanded ? 3 : 1)
                        Text(caption(review)).font(.rowMeta).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(BellButtonStyle(radius: 0))
            .accessibilityHint(isExpanded ? "收起" : "展开")
            if isExpanded {
                ReviewEditor(review: review, task: task, tasks: tasks, actions: actions,
                             outcome: Binding(get: { outcomes[review.number] },
                                              set: { outcomes[review.number] = $0 })) { expanded = nil }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
            }
        }
    }

    private func caption(_ review: TaskReview) -> String {
        var parts = ["第 \(review.number) 轮", review.createdAt.formatted(.dateTime.month().day())]
        if task.spansRepositories, let repository = task.repository(of: review) { parts.insert(repository, at: 0) }
        if let head = review.head { parts.append(String(head.prefix(8))) }
        if review.isHandled {
            parts.append("已处理")
        } else if !review.sessionIDs.isEmpty {
            parts.append("已交给会话处理")
        }
        return parts.joined(separator: " · ")
    }
}

/// One report: read it, start a session on it, fill in and copy what was done.
private struct ReviewEditor: View {
    let review: TaskReview
    let task: DevTask
    let tasks: TaskStore
    let actions: TaskActions
    @Binding var outcome: String?
    let collapse: () -> Void

    @ViewState private var noReply = false
    @ViewState private var showsReport = false
    @ViewState private var copied = false
    @ViewState private var confirmingDelete = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let mr = review.mergeRequest, let url = URL(string: mr) {
                Link(mr, destination: url).font(.rowDetail).lineLimit(1).truncationMode(.middle).webLinksOnly()
            }
            reportBox
            if !review.sessionIDs.isEmpty && outcome == nil {
                backfillButton
            }
            if let current = outcome {
                confirmBox(current)
            }
            if review.isHandled || !review.disposition.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("处置").font(.rowMeta).foregroundStyle(.secondary)
                    MultilineField(placeholder: "每条意见怎么处理的", label: "处置", text: dispositionBinding,
                                   maxHeight: 280)
                }
            }
            HStack(spacing: 8) {
                Button("交给新会话", systemImage: "play") { actions.startReview(task.id, review.number) }
                    .help("在任务的工作区开一个新会话：先逐条给出处置，确认后再改")
                if !review.disposition.isEmpty {
                    Button(copied ? "已复制" : "复制回复", systemImage: copied ? "checkmark" : "doc.on.doc") {
                        copyReply()
                    }
                    .help("复制一段回复发给审查人")
                }
                Spacer(minLength: 0)
                Button("删除…", role: .destructive) { confirmingDelete = true }
                    .help("删除这份审查报告")
            }
        }
        .confirmationDialog("删除「\(review.title)」？", isPresented: $confirmingDelete) {
            Button("删除报告", role: .destructive) {
                collapse()
                tasks.removeReview(review.number, of: task.id)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("报告文件和它的处置会移到废纸篓。")
        }
    }

    /// Folded to a few lines: the report is long, and the actions are what is looked for.
    private var reportBox: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(review.report)
                .font(.toolCode)
                .lineLimit(showsReport ? nil : 6)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(BellLayout.insetFill,
                            in: RoundedRectangle(cornerRadius: BellLayout.controlRadius, style: .continuous))
            // A text action in the secondary colour, as UI_DESIGN.md §2.1 asks, not a link.
            Button { showsReport.toggle() } label: {
                Text(showsReport ? "收起报告" : "展开报告")
                    .font(.rowDetail)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .frame(height: BellLayout.inlineControlSize)
            }
            .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
            .padding(.leading, -6)
        }
    }

    private var backfillButton: some View {
        HStack(spacing: 8) {
            Button(review.isHandled ? "重新填写处理结果…" : "填写处理结果…", systemImage: "arrow.down.doc") {
                if let reply = tasks.lastReply(forReview: review.number, of: task.id) {
                    noReply = false
                    outcome = reply
                } else {
                    noReply = true
                }
            }
            .help("取处理它的会话最后的回复，确认后写进记录")
            if noReply {
                Text("会话还没有回复，或者会话记录已经清理。")
                    .font(.rowMeta)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func confirmBox(_ current: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("会话的处置结果，确认后写进记录")
                .font(.rowMeta)
                .foregroundStyle(.secondary)
            MultilineField(placeholder: "处置", label: "处置结果",
                           text: Binding(get: { current }, set: { outcome = $0 }), minHeight: 60, maxHeight: 280)
            HStack {
                Spacer(minLength: 0)
                Button("放弃") { outcome = nil }
                    .help("丢掉这段处置结果，不写进记录")
                Button("保存处理结果") {
                    tasks.dispose(review.number, of: task.id, with: current)
                    outcome = nil
                }
                .buttonStyle(.borderedProminent)
                .disabled(current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(10)
        .background(Color.bellAccent.opacity(0.08),
                    in: RoundedRectangle(cornerRadius: BellLayout.controlRadius, style: .continuous))
    }

    private var dispositionBinding: Binding<String> {
        Binding(
            get: { review.disposition },
            set: { value in
                tasks.updateReview(review.number, of: task.id) { current in
                    var next = current
                    next.disposition = value
                    return next
                }
            }
        )
    }

    private func copyReply() {
        var text = "审查意见处理情况"
        if let head = review.head { text += "（基于 \(head.prefix(8))）" }
        text += "：\n\n" + review.disposition
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            copied = false
        }
    }
}

/// The box for a review report: paste it, or read it in from a file.
struct ReviewComposer: View {
    var context: String?
    var saveTitle = "保存审查报告"
    /// Something else still missing, such as the folder to start a session in.
    var blocked = false
    /// A pane of its own, as on the tasks page: 取消 rather than 收起, and a taller box.
    var fillsPane = false
    let onSave: (String) -> Void
    let onCancel: () -> Void

    @Binding var text: String
    @Environment(\.presentOpenPanel) private var presentOpenPanel
    @State private var readError = false
    @FocusState private var focused: Bool

    private var canSave: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !blocked }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let context {
                Text(context).font(.rowDetail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            editor
            if readError {
                Text("无法读取文件，请选择 UTF-8 文本或 Markdown 文件。")
                    .font(.rowMeta)
                    .foregroundStyle(Color.bellRed)
            }
            HStack(spacing: 8) {
                Button("导入文件…", systemImage: "doc") { readFile() }
                    .help("读入一份 Markdown 或文本格式的报告")
                Spacer(minLength: 0)
                Button(fillsPane ? "取消" : "收起", action: onCancel).help(fillsPane ? "Esc，写了的内容会留着" : "Esc")
                Button { if canSave { onSave(text) } } label: {
                    HStack(spacing: 6) {
                        Text(saveTitle)
                        KeyCap(keys: "⌘↩")
                    }
                }
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.borderedProminent)
                .disabled(!canSave)
                .help(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "先贴进或导入报告"
                      : blocked ? "先选好开会话的目录" : "⌘↩")
            }
        }
        .onAppear { focused = true }
    }

    private var editor: some View {
        let shape = RoundedRectangle(cornerRadius: BellLayout.controlRadius, style: .continuous)
        return ZStack(alignment: .topLeading) {
            TextEditor(text: $text)
                .font(.toolCode)
                .scrollContentBackground(.hidden)
                .focused($focused)
                .accessibilityLabel("审查报告")
            if text.isEmpty {
                Text("贴进审查报告。\(AppBrand.displayName) 审查生成的报告会带上分支和源提交。")
                    .font(.toolCode)
                    .foregroundStyle(.tertiary)
                    .padding(.leading, 5)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .frame(minHeight: fillsPane ? 160 : 120, maxHeight: fillsPane ? 480 : 240)
        .padding(6)
        .background(BellLayout.controlFill, in: shape)
        .overlay { shape.strokeBorder(focused ? BellLayout.focusRing : BellLayout.hairline).allowsHitTesting(false) }
    }

    private func readFile() {
        let panel = NSOpenPanel()
        panel.title = "选择审查报告"
        panel.allowedContentTypes = [.plainText, UTType(filenameExtension: "md") ?? .plainText]
        panel.allowsMultipleSelection = false
        presentOpenPanel(panel) { urls in
            guard let url = urls.first else { return }
            guard let contents = try? String(contentsOf: url, encoding: .utf8) else {
                readError = true
                return
            }
            readError = false
            text = contents
        }
    }
}
