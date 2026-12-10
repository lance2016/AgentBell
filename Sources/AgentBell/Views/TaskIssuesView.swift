import AppKit
import BellCore
import BellUI
import SwiftUI

/// Open issues first, with handled issues a click away. Editing takes place in a sheet.
struct TaskIssuesView: View {
    let task: DevTask
    let store: SessionStore
    let state: PanelState
    let actions: TaskActions
    @Binding var draft: IssueDraft
    /// Outcomes being confirmed, by issue number: kept in `PanelState`, so closing the
    /// sheet or leaving the tab loses nothing.
    @Binding var outcomes: [Int: String]

    private struct Selection: Identifiable {
        let id: Int
    }

    @ViewState private var selection: Selection?
    @ViewState private var showsClosed: Bool?
    /// Picking open issues to hand to one session; nil when not picking.
    @ViewState private var picked: Set<Int>?

    private var tasks: TaskStore { store.tasks }
    private var adding: Bool { state.addingIssueTo == task.id }

    var body: some View {
        let open = task.issues.filter { $0.status == .open }
        let closed = task.issues.filter { $0.status != .open }
        let closedAreVisible = showsClosed ?? open.isEmpty
        TaskRecordRow(title: "问题列表") {
            if task.issues.isEmpty && !adding {
                Text("暂无问题")
            } else if !adding && !open.isEmpty {
                Text("\(open.count) 条待处理")
                    .monospacedDigit()
            }
        } actions: {
            headingActions(openCount: open.count)
        } content: {
            if selection == nil {
                IssueAttachmentFailure(taskID: task.id, tasks: tasks)
                    .padding(.horizontal, 12)
            }
            if adding {
                CardDivider(leading: 12)
                IssueComposer(repositories: task.repositoryChoices, onSave: { issue, attachments in
                    tasks.addIssue(issue, attachments: attachments, to: task.id)
                    state.addingIssueTo = nil
                    draft = IssueDraft()
                }, onCancel: { _ = state.cancelTaskForm(in: task) }, draft: $draft)
                .padding(12)
            }
            ForEach(open) { issue in
                CardDivider(leading: 12)
                if let picked {
                    pickRow(issue, picked: picked.contains(issue.number))
                } else {
                    row(issue)
                }
            }
            if let picked {
                CardDivider(leading: 12)
                pickBar(picked)
            }
            if !closed.isEmpty {
                CardDivider(leading: 12)
                closedToggle(count: closed.count, isExpanded: closedAreVisible)
                if closedAreVisible {
                    ForEach(closed) { issue in
                        CardDivider(leading: 12)
                        row(issue)
                    }
                }
            }
        }
        .sheet(item: $selection) { selected in
            IssueEditorSheet(number: selected.id, taskID: task.id, tasks: tasks, actions: actions,
                             outcome: Binding(get: { outcomes[selected.id] }, set: { outcomes[selected.id] = $0 })) {
                selection = nil
            }
        }
        .dismissedByEscape(picked != nil, in: state) { picked = nil }
    }

    @ViewBuilder private func headingActions(openCount: Int) -> some View {
        if openCount > 1 && picked == nil && !adding {
            Button {
                picked = Set(task.openIssues.map(\.number))
            } label: {
                Label("交给新会话…", systemImage: "play")
                    .font(.rowDetail)
                    .padding(.horizontal, 6)
                    .frame(height: BellLayout.inlineControlSize)
            }
            .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
            .help("挑几条待处理的问题，交给一个新会话")
        }
        if !adding && picked == nil {
            Button { state.addingIssueTo = task.id } label: {
                Label("添加问题", systemImage: "plus")
                    .font(.rowDetail)
                    .padding(.horizontal, 6)
                    .frame(height: BellLayout.inlineControlSize)
            }
            .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
            .help("贴一段文字或拖进截图，记成一条问题")
        }
    }

    private func closedToggle(count: Int, isExpanded: Bool) -> some View {
        Button { showsClosed = !isExpanded } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                Text("已处理的 \(count) 条")
                Spacer(minLength: 0)
            }
            .font(.rowDetail)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .frame(height: 34)
            .contentShape(Rectangle())
        }
        .buttonStyle(BellButtonStyle(radius: 0))
        .accessibilityValue(isExpanded ? "已展开" : "已折叠")
    }

    private func pickRow(_ issue: TaskIssue, picked isPicked: Bool) -> some View {
        Toggle(isOn: Binding(
            get: { isPicked },
            set: { on in
                if on { picked?.insert(issue.number) } else { picked?.remove(issue.number) }
            }
        )) {
            Text(MarkdownReport.inline(issue.title.isEmpty ? "未命名问题" : issue.title))
                .font(.rowTitle)
                .lineLimit(1)
        }
        .toggleStyle(.checkbox)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func pickBar(_ numbers: Set<Int>) -> some View {
        HStack(spacing: 8) {
            Text("新会话会在任务的工作区开始，带上任务说明和所选问题。")
                .font(.rowMeta)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button("取消") { picked = nil }
            Button("交给新会话（\(numbers.count) 条）") {
                actions.startIssues(task.id, numbers.sorted())
                picked = nil
            }
            .buttonStyle(.borderedProminent)
            .disabled(numbers.isEmpty)
        }
        .padding(12)
    }

    private func row(_ issue: TaskIssue) -> some View {
        Button { selection = Selection(id: issue.number) } label: {
            IssueSummary(issue: issue, showsRepository: task.spansRepositories)
        }
        .buttonStyle(BellButtonStyle(radius: 0))
        .accessibilityHint("打开问题详情")
    }
}

private struct IssueAttachmentFailure: View {
    let taskID: UUID
    let tasks: TaskStore

    var body: some View {
        if let failure = tasks.attachmentFailures[taskID] {
            HStack {
                Label(failure, systemImage: "exclamationmark.circle")
                    .foregroundStyle(Color.bellRed)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("关闭提示") { tasks.dismissAttachmentFailure(of: taskID) }
            }
            .font(.rowDetail)
            .padding(.vertical, 8)
        }
    }
}

/// One line per issue: where it stands, its title, where it came from.
private struct IssueSummary: View {
    let issue: TaskIssue
    /// For a task over several repositories: which one the issue is about leads the caption.
    var showsRepository = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 12))
                .foregroundStyle(symbolColor)
                .frame(width: 14)
                .accessibilityLabel(issue.status.title)
            VStack(alignment: .leading, spacing: 2) {
                Text(MarkdownReport.inline(issue.title.isEmpty ? "未命名问题" : issue.title))
                    .font(.rowTitle)
                    .foregroundStyle(issue.status == .open ? .primary : .secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(caption)
                    .font(.rowMeta)
                    .foregroundStyle(issue.needsReason ? Color.bellRed : .secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if !issue.attachments.isEmpty {
                Label("\(issue.attachments.count)", systemImage: "paperclip")
                    .labelStyle(TightLabelStyle())
                    .font(.rowMeta.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("\(issue.attachments.count) 个附件")
            }
            Image(systemName: "chevron.right")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var symbol: String {
        switch issue.status {
        case .open: "circle"
        case .resolved: "checkmark.circle.fill"
        case .dropped: "minus.circle"
        }
    }

    private var symbolColor: Color {
        issue.status == .resolved ? .greenLamp : .secondary
    }

    private var caption: String {
        var parts = showsRepository ? [issue.repository ?? "通用"] : []
        parts.append(issue.source.title)
        switch issue.status {
        case .open: if !issue.sessionIDs.isEmpty { parts.append("已交给会话处理") }
        case .resolved: parts.append("已解决")
        case .dropped: parts.append(issue.needsReason ? "不处理，还没写理由" : "不处理：\(issue.reason)")
        }
        return parts.joined(separator: " · ")
    }
}

private struct IssueEditorSheet: View {
    let number: Int
    let taskID: UUID
    let tasks: TaskStore
    let actions: TaskActions
    @Binding var outcome: String?
    let close: () -> Void

    var body: some View {
        if let issue = tasks.task(taskID)?.issues.first(where: { $0.number == number }) {
            IssueEditor(issue: issue, taskID: taskID, tasks: tasks, actions: actions, outcome: $outcome, close: close)
        } else {
            VStack(spacing: 12) {
                Text("这条问题已移除")
                Button("关闭", action: close)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(20)
        }
    }
}

/// A focused, scrollable editor. Changes are still saved as they are made.
private struct IssueEditor: View {
    let issue: TaskIssue
    let taskID: UUID
    let tasks: TaskStore
    let actions: TaskActions
    /// The outcome being confirmed before it is written; nil when not backfilling.
    @Binding var outcome: String?
    let close: () -> Void

    @ViewState private var noReply = false
    /// The window the sheet hangs from: the sheet stays inside the menu bar panel.
    @ViewState private var parentSize: CGSize?
    @ViewState private var linksText = ""
    @ViewState private var confirmingDelete = false
    /// The issue as the sheet opened on it: changes save as they are made, so 还原 is
    /// the way back.
    @ViewState private var snapshot: TaskIssue?
    /// The attachment whose × was clicked, waiting for its confirmation.
    @ViewState private var removingAttachment: String?
    @FocusState private var reasonFocused: Bool

    private var changed: Bool {
        snapshot.map { issue.restoring($0) != issue } ?? false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("问题详情").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                statusMenu
            }
            .padding(16)
            CardDivider()
            // The heading and the buttons take about 120 pt of the height the sheet may have.
            ScrollView { fields.padding(16) }
                .frame(idealHeight: 330, maxHeight: SheetHeight.limit(parent: parentSize?.height) - 120)
            CardDivider()
            footer
        }
        .frame(width: SheetHeight.width(540, parent: parentSize?.width))
        .background(SheetParentSize { parentSize = $0 })
        .onAppear {
            linksText = issue.links.joined(separator: "\n")
            if snapshot == nil { snapshot = issue }
        }
        .onDrop(of: [.fileURL, .image], isTargeted: nil) { providers in
            IssueAttachment.load(providers) { tasks.attach($0, toIssue: issue.number, of: taskID) }
            return true
        }
        .confirmationDialog("删除「\(issue.title.isEmpty ? "未命名问题" : issue.title)」？",
                            isPresented: $confirmingDelete) {
            Button("删除问题", role: .destructive) {
                close()
                tasks.removeIssue(issue.number, of: taskID)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("问题文件和它的附件会移到废纸篓。")
        }
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("标题").font(.rowMeta).foregroundStyle(.secondary)
                TextField("问题标题", text: binding(\.title), axis: .vertical)
                    .modifier(IssueFieldStyle())
                    .lineLimit(1...4)
                    .accessibilityLabel("问题标题")
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("描述").font(.rowMeta).foregroundStyle(.secondary)
                MultilineField(placeholder: "补充现象或复现步骤", label: "描述", text: binding(\.detail), minHeight: 44)
            }
            sourceMenu
            if let choices = tasks.task(taskID)?.repositoryChoices, !choices.isEmpty {
                RepositoryPicker(repositories: choices, selection: Binding(get: { issue.repository }, set: { repository in
                    tasks.updateIssue(issue.number, of: taskID) { current in
                        var next = current
                        next.repository = repository
                        return next
                    }
                }))
            }
            if issue.status == .open && !issue.sessionIDs.isEmpty {
                backfill
            }
            if issue.status == .resolved || !issue.resolution.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("怎么解决的").font(.rowMeta).foregroundStyle(.secondary)
                    MultilineField(placeholder: "改了哪里、为什么", label: "怎么解决的", text: binding(\.resolution))
                }
            }
            if issue.status == .dropped {
                TextField("不处理的理由（必填）", text: binding(\.reason))
                    .modifier(IssueFieldStyle())
                    .focused($reasonFocused)
                    .accessibilityLabel("不处理的理由")
            }
            MultilineField(placeholder: "链接，一行一个", label: "链接", text: $linksText, maxHeight: 120)
                .onChange(of: linksText) { _, text in
                    let links = text.components(separatedBy: .newlines)
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                        .filter { !$0.isEmpty }
                    guard links != issue.links else { return }
                    tasks.updateIssue(issue.number, of: taskID) { current in
                        var next = current
                        next.links = links
                        return next
                    }
                }
            VStack(alignment: .leading, spacing: 6) {
                Text("附件").font(.rowMeta).foregroundStyle(.secondary)
                if !issue.attachments.isEmpty { attachmentList }
                AttachmentControls { tasks.attach($0, toIssue: issue.number, of: taskID) }
                IssueAttachmentFailure(taskID: taskID, tasks: tasks)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Menu {
                Button("删除问题…", role: .destructive) { confirmingDelete = true }
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: BellLayout.inlineControlSize, height: BellLayout.inlineControlSize)
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
            .accessibilityLabel("更多操作")
            Button("还原") { restore() }
                .disabled(!changed)
                .help("改回打开这个窗口时的样子，附件不变")
            Spacer(minLength: 0)
            if issue.status == .open {
                Button("交给新会话", systemImage: "play") {
                    close()
                    actions.startIssues(taskID, [issue.number])
                }
                    .help("在任务的工作区开一个新会话，带上任务说明和这条问题")
            }
            // Changes save as they are made: 完成 only closes, so it is not the blue default.
            Button("完成", action: close)
                .keyboardShortcut(.cancelAction)
        }
        .padding(12)
    }

    private func restore() {
        guard let snapshot else { return }
        tasks.updateIssue(issue.number, of: taskID) { $0.restoring(snapshot) }
        linksText = snapshot.links.joined(separator: "\n")
    }

    /// The session's answer about this issue, shown to confirm or edit before it is
    /// written as how the issue was resolved.
    @ViewBuilder private var backfill: some View {
        if let current = outcome {
            VStack(alignment: .leading, spacing: 8) {
                Text("会话的处理结果，确认后写进记录，问题标为已解决")
                    .font(.rowMeta)
                    .foregroundStyle(.secondary)
                MultilineField(placeholder: "怎么解决的", label: "处理结果",
                               text: Binding(get: { current }, set: { outcome = $0 }), minHeight: 60, maxHeight: 280)
                HStack {
                    Spacer(minLength: 0)
                    Button("放弃") { outcome = nil }
                        .help("丢掉这段处理结果，不写进记录")
                    Button("保存解决办法") {
                        tasks.resolveIssue(issue.number, of: taskID, with: current)
                        outcome = nil
                        close()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(10)
            .background(Color.bellAccent.opacity(0.08),
                        in: RoundedRectangle(cornerRadius: BellLayout.controlRadius, style: .continuous))
        } else {
            HStack(spacing: 8) {
                Button("填写解决办法…", systemImage: "arrow.down.doc") {
                    if let reply = tasks.lastReply(forIssue: issue.number, of: taskID) {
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
    }

    /// 不处理 asks why: the usual reasons, or one of your own written below.
    private var statusMenu: some View {
        Menu {
            Button(TaskIssue.Status.open.title) { set(.open) }
            Button(TaskIssue.Status.resolved.title) { set(.resolved) }
            Menu(TaskIssue.Status.dropped.title) {
                ForEach(TaskIssue.dropReasons, id: \.self) { reason in
                    Button(reason) { set(.dropped, reason: reason) }
                }
                Divider()
                Button("其他理由…") {
                    set(.dropped, reason: issue.status == .dropped ? issue.reason : "")
                    reasonFocused = true
                }
            }
        } label: {
            Text("状态：\(issue.status.title)")
        }
        .menuStyle(.button)
        .fixedSize()
        .help("待处理、已解决或不处理")
    }

    private var attachmentList: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(issue.attachments, id: \.self) { name in
                let url = tasks.attachmentURL(name, of: taskID)
                HStack(spacing: 6) {
                    Button {
                        if let url { NSWorkspace.shared.open(url) }
                    } label: {
                        Label(name, systemImage: IssueDocument.isImage(name) ? "photo" : "doc")
                            .labelStyle(TightLabelStyle())
                            .font(.rowDetail)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("打开")
                    .contextMenu {
                        if let url {
                            Button("打开", systemImage: "arrow.up.forward.app") { NSWorkspace.shared.open(url) }
                            Button("在访达中显示", systemImage: "folder") {
                                NSWorkspace.shared.activateFileViewerSelecting([url])
                            }
                        }
                        Divider()
                        Button("移除附件…", systemImage: "minus.circle", role: .destructive) {
                            removingAttachment = name
                        }
                    }
                    // Visible as in the composer, so removing is not a right-click secret.
                    Button { removingAttachment = name } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .help("移除附件")
                    .accessibilityLabel("移除 \(name)")
                }
            }
        }
        // The file goes to the Trash at once, so it is asked first.
        .confirmationDialog("移除附件「\(removingAttachment ?? "")」？",
                            isPresented: Binding(get: { removingAttachment != nil },
                                                 set: { if !$0 { removingAttachment = nil } }),
                            presenting: removingAttachment) { name in
            Button("移除附件", role: .destructive) {
                tasks.removeAttachment(name, fromIssue: issue.number, of: taskID)
            }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("文件会移到废纸篓。")
        }
    }

    private func binding(_ keyPath: WritableKeyPath<TaskIssue, String>) -> Binding<String> {
        Binding(
            get: { issue[keyPath: keyPath] },
            set: { value in
                tasks.updateIssue(issue.number, of: taskID) { current in
                    var next = current
                    next[keyPath: keyPath] = value
                    return next
                }
            }
        )
    }

    private var sourceMenu: some View {
        IssueSourceControl(source: Binding(get: { issue.source }, set: { source in
            tasks.updateIssue(issue.number, of: taskID) { current in
                var next = current
                next.source = source
                return next
            }
        }))
    }

    private func set(_ status: TaskIssue.Status, reason: String = "") {
        tasks.updateIssue(issue.number, of: taskID) { $0.setting(status, reason: reason, at: Date()) }
    }
}

/// Text that runs over several lines, on the same fill as `IssueFieldStyle`: ↩ starts a
/// new line, as in the composers. `TextField(axis: .vertical)` takes ↩ as done on macOS.
/// It grows with its text up to `maxHeight`, then scrolls.
struct MultilineField: View {
    let placeholder: String
    let label: String
    @Binding var text: String
    var font: Font = .system(size: 13)
    var minHeight: CGFloat = 36
    var maxHeight: CGFloat = 220
    var focus: FocusState<Bool>.Binding?

    var body: some View {
        // The hidden text sizes the box: the editor itself does not report its text's height.
        Text(text.isEmpty || text.hasSuffix("\n") ? text + " " : text)
            .font(font)
            .padding(.horizontal, 5)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(minHeight: minHeight, maxHeight: maxHeight, alignment: .top)
            .hidden()
            .overlay(alignment: .topLeading) {
                editor
                    .font(font)
                    .scrollContentBackground(.hidden)
                    .accessibilityLabel(label)
                if text.isEmpty {
                    Text(placeholder)
                        .font(font)
                        .foregroundStyle(.tertiary)
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 3)
            .padding(.vertical, 6)
            .background(BellLayout.controlFill,
                        in: RoundedRectangle(cornerRadius: BellLayout.controlRadius, style: .continuous))
    }

    @ViewBuilder private var editor: some View {
        if let focus {
            TextEditor(text: $text).focused(focus)
        } else {
            TextEditor(text: $text)
        }
    }
}

/// A plain field on a light fill. The rounded-border style stays one line high on macOS,
/// so a multi-line field would hide all but its first line.
struct IssueFieldStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(BellLayout.controlFill,
                        in: RoundedRectangle(cornerRadius: BellLayout.controlRadius, style: .continuous))
    }
}
