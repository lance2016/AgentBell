import AppKit
import BellCore
import SwiftUI

/// A task's issues: what is still open first, what was dealt with folded below. Each
/// opens in place to edit; everything saves as you type.
struct TaskIssuesView: View {
    let task: DevTask
    let store: SessionStore
    let state: PanelState
    let actions: TaskActions

    @ViewState private var expanded: Int?
    @ViewState private var showsClosed = false
    /// Picking open issues to hand to one session; nil when not picking.
    @ViewState private var picked: Set<Int>?

    private var tasks: TaskStore { store.tasks }
    private var adding: Bool { state.addingIssueTo == task.id }

    var body: some View {
        let open = task.issues.filter { $0.status == .open }
        let closed = task.issues.filter { $0.status != .open }
        VStack(alignment: .leading, spacing: 0) {
            heading(openCount: open.count)
            if adding {
                CardDivider()
                IssueComposer(onSave: { issue, attachments in
                    tasks.addIssue(issue, attachments: attachments, to: task.id)
                    state.addingIssueTo = nil
                }, onCancel: { state.addingIssueTo = nil })
                .padding(12)
            }
            if task.issues.isEmpty && !adding {
                CardDivider()
                Text("还没有问题。测试提的 bug、评审意见、补充要求、待跟进的事，都可以记在这里。")
                    .font(.rowDetail)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(12)
            }
            ForEach(open) { issue in
                CardDivider(leading: open.first?.id == issue.id ? 0 : 12)
                if let picked {
                    pickRow(issue, picked: picked.contains(issue.number))
                } else {
                    row(issue)
                }
            }
            if let picked {
                CardDivider()
                pickBar(picked)
            }
            if !closed.isEmpty {
                CardDivider()
                closedToggle(count: closed.count)
                if showsClosed {
                    ForEach(closed) { issue in
                        CardDivider(leading: 12)
                        row(issue)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(SessionGroupSurface())
    }

    private func heading(openCount: Int) -> some View {
        HStack(spacing: 8) {
            Text("问题").font(.groupName)
            if openCount > 0 {
                Text("\(openCount) 条待处理").font(.rowDetail.monospacedDigit()).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if openCount > 1 && picked == nil && !adding {
                Button { picked = Set(task.openIssues.map(\.number)) } label: {
                    Label("开始处理…", systemImage: "play")
                        .font(.rowDetail)
                        .padding(.horizontal, 6)
                        .frame(height: BellLayout.inlineControlSize)
                }
                .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
                .help("挑几条待处理的问题，交给一个新会话")
            }
            if !adding && picked == nil {
                Button { state.addingIssueTo = task.id } label: {
                    Label("记一条", systemImage: "plus")
                        .font(.rowDetail)
                        .padding(.horizontal, 6)
                        .frame(height: BellLayout.inlineControlSize)
                }
                .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
                .help("贴一段文字或拖进截图，记成一条问题")
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .frame(height: 40)
        .accessibilityElement(children: .contain)
    }

    private func closedToggle(count: Int) -> some View {
        Button { showsClosed.toggle() } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .rotationEffect(.degrees(showsClosed ? 90 : 0))
                Text("已处理的 \(count) 条")
                Spacer(minLength: 0)
            }
            .font(.rowDetail)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .frame(height: 34)
            .contentShape(Rectangle())
        }
        .buttonStyle(BellButtonStyle(radius: 0, hovers: false))
        .accessibilityValue(showsClosed ? "已展开" : "已折叠")
    }

    private func pickRow(_ issue: TaskIssue, picked isPicked: Bool) -> some View {
        Toggle(isOn: Binding(
            get: { isPicked },
            set: { on in
                if on { picked?.insert(issue.number) } else { picked?.remove(issue.number) }
            }
        )) {
            Text(issue.title.isEmpty ? "未命名问题" : issue.title)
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
            Button("开始处理 \(numbers.count) 条") {
                actions.startIssues(task.id, numbers.sorted())
                picked = nil
            }
            .buttonStyle(.borderedProminent)
            .disabled(numbers.isEmpty)
        }
        .padding(12)
    }

    @ViewBuilder private func row(_ issue: TaskIssue) -> some View {
        let isExpanded = expanded == issue.number
        VStack(alignment: .leading, spacing: 0) {
            Button { expanded = isExpanded ? nil : issue.number } label: {
                IssueSummary(issue: issue, expanded: isExpanded)
            }
            .buttonStyle(BellButtonStyle(radius: 0))
            .accessibilityHint(isExpanded ? "收起" : "展开编辑")
            if isExpanded {
                IssueEditor(issue: issue, task: task, tasks: tasks, actions: actions) { expanded = nil }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
            }
        }
    }
}

/// One line per issue: where it stands, its title, where it came from.
private struct IssueSummary: View {
    let issue: TaskIssue
    let expanded: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 12))
                .foregroundStyle(symbolColor)
                .frame(width: 14)
                .accessibilityLabel(issue.status.title)
            VStack(alignment: .leading, spacing: 2) {
                Text(issue.title.isEmpty ? "未命名问题" : issue.title)
                    .font(.rowTitle)
                    .foregroundStyle(issue.status == .open ? .primary : .secondary)
                    .lineLimit(expanded ? 3 : 1)
                    .multilineTextAlignment(.leading)
                Text(caption)
                    .font(.rowMeta)
                    .foregroundStyle(issue.needsReason ? Color.red : .secondary)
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
        var parts = [issue.source.title]
        switch issue.status {
        case .open: if !issue.sessionIDs.isEmpty { parts.append("已交给会话处理") }
        case .resolved: parts.append("已解决")
        case .dropped: parts.append(issue.needsReason ? "不处理，还没写理由" : "不处理：\(issue.reason)")
        }
        return parts.joined(separator: " · ")
    }
}

/// Every field of an issue, edited in place.
private struct IssueEditor: View {
    let issue: TaskIssue
    let task: DevTask
    let tasks: TaskStore
    let actions: TaskActions
    let collapse: () -> Void

    /// The outcome being confirmed before it is written; nil when not backfilling.
    @ViewState private var outcome: String?
    @ViewState private var noReply = false
    @ViewState private var linksText = ""
    @ViewState private var confirmingDelete = false
    @FocusState private var reasonFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            field("标题", text: binding(\.title))
            TextField("描述、复现步骤", text: binding(\.detail), axis: .vertical)
                .modifier(IssueFieldStyle())
                .lineLimit(2...12)
                .accessibilityLabel("描述")
            HStack(spacing: 8) {
                Picker("来源", selection: sourceBinding) {
                    ForEach(TaskIssue.Source.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
                .help("来源")
                statusMenu
                Spacer(minLength: 0)
            }
            if issue.status == .open && !issue.sessionIDs.isEmpty {
                backfill
            }
            if issue.status == .resolved || !issue.resolution.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("怎么解决的").font(.rowMeta).foregroundStyle(.secondary)
                    TextField("改了哪里、为什么", text: binding(\.resolution), axis: .vertical)
                        .modifier(IssueFieldStyle())
                        .lineLimit(1...12)
                        .accessibilityLabel("怎么解决的")
                }
            }
            if issue.status == .dropped {
                TextField("不处理的理由（必填）", text: binding(\.reason))
                    .modifier(IssueFieldStyle())
                    .focused($reasonFocused)
                    .accessibilityLabel("不处理的理由")
            }
            TextField("链接，一行一个", text: $linksText, axis: .vertical)
                .modifier(IssueFieldStyle())
                .lineLimit(1...6)
                .accessibilityLabel("链接")
                .onChange(of: linksText) { _, text in
                    let links = text.components(separatedBy: .newlines)
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                        .filter { !$0.isEmpty }
                    guard links != issue.links else { return }
                    tasks.updateIssue(issue.number, of: task.id) { current in
                        var next = current
                        next.links = links
                        return next
                    }
                }
            attachmentList
            HStack {
                AttachMenu { tasks.attach($0, toIssue: issue.number, of: task.id) }
                if issue.status == .open {
                    Button("开始处理", systemImage: "play") { actions.startIssues(task.id, [issue.number]) }
                        .help("在任务的工作区开一个新会话，带上任务说明和这条问题")
                }
                Spacer(minLength: 0)
                Button("删除…", role: .destructive) { confirmingDelete = true }
                    .help("删除这条问题")
            }
        }
        .onAppear { linksText = issue.links.joined(separator: "\n") }
        .onDrop(of: [.fileURL, .image], isTargeted: nil) { providers in
            IssueAttachment.load(providers) { tasks.attach($0, toIssue: issue.number, of: task.id) }
            return true
        }
        .confirmationDialog("删除「\(issue.title.isEmpty ? "未命名问题" : issue.title)」？",
                            isPresented: $confirmingDelete) {
            Button("删除问题", role: .destructive) {
                collapse()
                tasks.removeIssue(issue.number, of: task.id)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("问题文件和它的附件会移到废纸篓。")
        }
    }

    /// The session's answer about this issue, shown to confirm or edit before it is
    /// written as how the issue was resolved.
    @ViewBuilder private var backfill: some View {
        if let current = outcome {
            VStack(alignment: .leading, spacing: 8) {
                Text("会话的处理结果，确认后写进记录，问题标为已解决")
                    .font(.rowMeta)
                    .foregroundStyle(.secondary)
                TextField("怎么解决的", text: Binding(get: { current }, set: { outcome = $0 }), axis: .vertical)
                    .modifier(IssueFieldStyle())
                    .lineLimit(3...16)
                    .accessibilityLabel("处理结果")
                HStack {
                    Spacer(minLength: 0)
                    Button("取消") { outcome = nil }
                    Button("确认回填") {
                        tasks.resolveIssue(issue.number, of: task.id, with: current)
                        outcome = nil
                        collapse()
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
                Button("回填解决办法…", systemImage: "arrow.down.doc") {
                    if let reply = tasks.lastReply(forIssue: issue.number, of: task.id) {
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
            Text(issue.status.title)
        }
        .menuStyle(.button)
        .fixedSize()
        .help("状态")
    }

    private var attachmentList: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(issue.attachments, id: \.self) { name in
                let url = tasks.attachmentURL(name, of: task.id)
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
                    Button("移除附件", systemImage: "minus.circle", role: .destructive) {
                        tasks.removeAttachment(name, fromIssue: issue.number, of: task.id)
                    }
                }
            }
        }
    }

    private func field(_ label: String, text: Binding<String>) -> some View {
        TextField(label, text: text)
            .modifier(IssueFieldStyle())
            .accessibilityLabel(label)
    }

    private func binding(_ keyPath: WritableKeyPath<TaskIssue, String>) -> Binding<String> {
        Binding(
            get: { issue[keyPath: keyPath] },
            set: { value in
                tasks.updateIssue(issue.number, of: task.id) { current in
                    var next = current
                    next[keyPath: keyPath] = value
                    return next
                }
            }
        )
    }

    private var sourceBinding: Binding<TaskIssue.Source> {
        Binding(
            get: { issue.source },
            set: { value in
                tasks.updateIssue(issue.number, of: task.id) { current in
                    var next = current
                    next.source = value
                    return next
                }
            }
        )
    }

    private func set(_ status: TaskIssue.Status, reason: String = "") {
        tasks.updateIssue(issue.number, of: task.id) { $0.setting(status, reason: reason, at: Date()) }
    }
}

/// A plain field on a light fill. The rounded-border style stays one line high on macOS,
/// so a multi-line field would hide all but its first line.
private struct IssueFieldStyle: ViewModifier {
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
