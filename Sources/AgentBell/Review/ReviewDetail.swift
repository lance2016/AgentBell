import AppKit
import BellCore
import SwiftUI

/// What can be done with a saved review, from its page, the toolbar or the list's menu.
@MainActor
enum ReviewActions {
    static func open(_ record: ReviewRecord) {
        NSWorkspace.shared.open(record.reportURL)
    }

    static func reveal(_ record: ReviewRecord) {
        NSWorkspace.shared.activateFileViewerSelecting([record.reportURL])
    }

    /// Copies the report as it is on disk, edits made elsewhere included.
    static func copy(_ record: ReviewRecord, from archive: ReviewArchive) -> Bool {
        guard let report = archive.report(record) else { return false }
        NSPasteboard.general.clearContents()
        return NSPasteboard.general.setString(report, forType: .string)
    }

    /// The checkout the session ran in is pruned after a few days.
    static func canResume(_ record: ReviewRecord) -> Bool {
        record.sessionID != nil && FileManager.default.fileExists(atPath: record.checkout)
    }

    /// Opens the review's own session in the terminal, in the checkout it ran in.
    static func resume(_ record: ReviewRecord, store: SessionStore) {
        guard let sessionID = record.sessionID, canResume(record) else { return }
        guard case .ready(let executable) = store.claude else {
            alert("找不到 Claude Code", "请先在 \(AppBrand.displayName) 通用设置选择可用的 Claude。")
            return
        }
        Task {
            do {
                try await TerminalJumper.launchClaude(
                    in: .current, executable: executable, directory: record.checkout, resumeSessionID: sessionID,
                    extraArguments: ReviewRunner.isolationArguments
                ) {}
                store.pollNow()
            } catch {
                alert("无法在终端继续", error.localizedDescription)
            }
        }
    }

    static func elapsed(since start: Date, now: Date = Date()) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(start)))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    private static func alert(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.runModal()
    }
}

/// A review still running, or one that failed in this run.
struct JobDetail: View {
    let job: ReviewStore.Job
    let reviews: ReviewStore
    /// Asks before stopping: the window holds the confirmation, shared with the list's menu.
    let stop: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Spacer()
            switch job.stage {
            case .preparing, .reviewing:
                ProgressView().controlSize(.large)
                TimelineView(.periodic(from: job.startedAt, by: 1)) { context in
                    Text("\(job.stage == .preparing ? "正在拉取审查范围" : "Claude 正在审查")（\(ReviewActions.elapsed(since: job.startedAt, now: context.date))）")
                        .font(.title3)
                        .monospacedDigit()
                }
                Text("可以关闭窗口或开始其他审查，完成后会通知你。")
                    .foregroundStyle(.secondary)
                Button("停止审查…", action: stop)
            case .failed(let message):
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 36))
                    .foregroundStyle(Color.bellRed)
                    .accessibilityHidden(true)
                Text("审查失败").font(.title3)
                Text(message)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
                    .frame(maxWidth: 440)
                HStack {
                    Button("移除") { reviews.delete([job.id]) }
                    Button("重试") { reviews.retry(job.id) }
                        .buttonStyle(.borderedProminent)
                }
            }
            Spacer()
            summary
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle(job.repositoryName)
        .navigationSubtitle(job.range ?? "")
    }

    private var summary: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
            GridRow { Text("仓库").foregroundStyle(.secondary); Text(job.directory.path).textSelection(.enabled) }
            if let plan = job.plan {
                GridRow { Text("范围").foregroundStyle(.secondary); Text("\(plan.sourceBranch) → \(plan.targetBranch)") }
                GridRow { Text("源提交").foregroundStyle(.secondary); Text(String(plan.head.prefix(12))).monospaced() }
            }
            GridRow { Text("模型").foregroundStyle(.secondary); Text(job.model.title) }
            if !job.focus.isEmpty {
                GridRow { Text("关注点").foregroundStyle(.secondary); Text(job.focus) }
            }
        }
        .font(.callout)
    }
}

/// A saved report, read from its file each time it is shown.
struct ReportDetail: View {
    let record: ReviewRecord
    let reviews: ReviewStore
    let store: SessionStore
    let openTask: (UUID) -> Void
    let delete: () -> Void
    var embedded = false
    /// In the panel the report's bar also leads back to the list and out to the window.
    var back: (() -> Void)? = nil
    var detach: (() -> Void)? = nil

    @ViewState private var report: String?
    @ViewState private var loaded = false
    @ViewState private var copied = false
    @ViewState private var editing = false
    @ViewState private var confirmDiscard = false
    @ViewState private var editError: String?

    private var archive: ReviewArchive { reviews.archive }
    private var draft: ReviewStore.ReportEditDraft? { reviews.reportDrafts[record.reportURL] }
    private var draftText: Binding<String> {
        Binding(get: { draft?.text ?? "" }, set: { text in
            guard var draft else { return }
            draft.text = text
            reviews.reportDrafts[record.reportURL] = draft
        })
    }

    private var missing: Bool { loaded && report == nil }

    var body: some View {
        Group {
            if editing {
                VStack(alignment: .leading, spacing: 0) {
                    if let editError {
                        InlineError(editError)
                            .padding(.horizontal, 16)
                            .padding(.top, 10)
                    }
                    TextEditor(text: draftText)
                        .font(.system(.body, design: .monospaced))
                        .scrollContentBackground(.hidden)
                        .padding(.vertical, 16)
                        .centeredColumn(maxWidth: BellLayout.reportWidth)
                        .accessibilityLabel("审查报告内容")
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        header
                        Divider()
                        if let report {
                            MarkdownReport(report)
                        } else if loaded {
                            ContentUnavailableView("找不到报告文件", systemImage: "doc.questionmark",
                                                   description: Text(record.reportURL.path))
                        }
                    }
                    .workspaceColumn(maxWidth: BellLayout.reportWidth)
                }
            }
        }
        .navigationTitle(record.repositoryName)
        .navigationSubtitle(record.range)
        .task(id: record.id) {
            copied = false
            editing = false
            editError = nil
            report = archive.report(record)
            loaded = true
        }
        .onChange(of: draft?.text) { old, new in
            if old != nil && new == nil {
                editing = false
                report = archive.report(record)
            }
        }
        .alert("放弃这次修改？", isPresented: $confirmDiscard) {
            Button("继续编辑", role: .cancel) {}
            Button("放弃草稿", role: .destructive) {
                reviews.reportDrafts.removeValue(forKey: record.reportURL)
                editError = nil
                editing = false
            }
        } message: {
            Text("未保存的文字将被清除，报告文件不会改动。")
        }
        // "已复制" is a moment's answer, as on a task's review reply, not a state.
        .task(id: copied) {
            guard copied else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            copied = false
        }
        .toolbar {
            if !embedded {
                ToolbarItemGroup(placement: .primaryAction) {
                    if !editing { editButton }
                    reportActions
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if embedded || editing {
                WorkspaceToolbar(columnWidth: BellLayout.reportWidth) {
                    if let back { ReportBackButton(action: back) }
                    Text(editing ? "编辑审查报告" : "审查报告").font(.rowTitle)
                } trailing: {
                    if let detach { ReportDetachButton(action: detach) }
                    if editing {
                        Button("收起") { editing = false }
                            .help("收起编辑器并保留草稿")
                        Menu("草稿操作", systemImage: "ellipsis.circle") {
                            Button("复制草稿") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(draft?.text ?? "", forType: .string)
                            }
                            Button("放弃草稿…", role: .destructive) { confirmDiscard = true }
                        }
                        .fixedSize()
                        Button("保存", action: saveReport)
                            .buttonStyle(.borderedProminent)
                            .keyboardShortcut("s", modifiers: .command)
                            .help("保存到报告文件（⌘S）")
                            .disabled(draft?.text == draft?.original)
                    } else {
                        editButton
                        Menu("更多操作", systemImage: "ellipsis.circle") { reportActions }
                            .fixedSize()
                    }
                }
            }
        }
    }

    private var editButton: some View {
        Button {
            if draft == nil {
                guard let original = archive.report(record) else { return }
                reviews.reportDrafts[record.reportURL] = .init(original: original, text: original)
            }
            editing = true
        } label: {
            Label(draft == nil ? "编辑报告" : "继续编辑", systemImage: "pencil")
        }
        .disabled(missing && draft == nil)
    }

    private func saveReport() {
        guard let draft else { return }
        do {
            try archive.write(draft.text, to: record, replacing: draft.original)
            report = draft.text
            reviews.reportDrafts.removeValue(forKey: record.reportURL)
            editError = nil
            editing = false
        } catch {
            editError = error.localizedDescription
        }
    }

    @ViewBuilder private var reportActions: some View {
        Button {
            copied = ReviewActions.copy(record, from: archive)
        } label: {
            Label(copied ? "已复制" : "复制报告", systemImage: copied ? "checkmark" : "doc.on.doc")
        }
        .help("复制报告的 Markdown 内容")
        taskMenu
        Button { ReviewActions.reveal(record) } label: { Label("在访达中显示", systemImage: "folder") }
            .help("在访达中显示 report.md")
            .disabled(missing)
        Button { ReviewActions.open(record) } label: { Label("用默认应用打开", systemImage: "arrow.up.forward.app") }
            .help("用默认应用打开 report.md，可以在那里编辑")
            .disabled(missing)
        Button { ReviewActions.resume(record, store: store) } label: { Label("在终端继续", systemImage: "terminal") }
            .help(ReviewActions.canResume(record)
                  ? "在终端里接着这次审查的会话追问"
                  : "审查用的检出代码已清理，无法继续这个会话")
            .disabled(!ReviewActions.canResume(record))
        Button(role: .destructive, action: delete) { Label("删除…", systemImage: "trash") }
            .help("删除这条审查记录")
    }

    /// 挂到任务: the open tasks on the reviewed branch first, then a new task, then the
    /// other open ones. A task that already has this report is shown instead.
    private var taskMenu: some View {
        let tasks = store.tasks
        let attached = tasks.tasks.filter { task in
            task.reviews.contains { $0.head == record.head && $0.branch == record.sourceBranch }
        }
        let header = ReviewHeader(report ?? "")
        let matching = header?.matchingTasks(tasks.tasks, repository: record.repository) ?? []
        let others = DevTask.listOrder(tasks.tasks)
            .filter { $0.status != .done && !matching.map(\.id).contains($0.id) }
        return Menu {
            if !attached.isEmpty {
                Section("已挂到") {
                    ForEach(attached) { task in Button(Self.name(task)) { openTask(task.id) } }
                }
            }
            if !matching.isEmpty {
                Section("分支对得上的任务") {
                    ForEach(matching) { task in Button(Self.name(task)) { attach(to: task.id) } }
                }
            }
            Button("新建任务", systemImage: "plus") {
                guard let report else { return }
                let task = tasks.addTask(forReview: TaskReview(report: report,
                                                               repository: ProjectInfo.lookup(cwd: record.repository).name,
                                                               createdAt: Date()),
                                         project: record.repository)
                openTask(task.id)
            }
            if !others.isEmpty {
                Section("其他进行中的任务") {
                    ForEach(others) { task in Button(Self.name(task)) { attach(to: task.id) } }
                }
            }
        } label: {
            Label("挂到任务", systemImage: "checklist")
        }
        .disabled(report == nil)
        .help("把这份报告挂到开发任务下面，之后开会话逐条处理")
    }

    private func attach(to id: UUID) {
        guard let report else { return }
        let repository = ProjectInfo.lookup(cwd: record.repository).name
        store.tasks.addReview(TaskReview(report: report, repository: repository, createdAt: Date()), to: id)
        openTask(id)
    }

    private static func name(_ task: DevTask) -> String {
        task.title.isEmpty ? "未命名任务" : task.title
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(record.repositoryName) · \(record.range)").font(.title2.weight(.semibold))
            HStack(spacing: 6) {
                Text(record.finishedAt.formatted(date: .abbreviated, time: .shortened))
                Text("·")
                Text(record.model.title)
                if let link = record.mergeRequest, let url = URL(string: link) {
                    Text("·")
                    Link("打开 MR", destination: url)
                }
            }
            .foregroundStyle(.secondary)
            if !record.focus.isEmpty {
                Text("关注点：\(record.focus)").foregroundStyle(.secondary)
            }
            Text((record.reportURL.path as NSString).abbreviatingWithTildeInPath)
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
    }
}

/// A read-only rendering of the report's Markdown: headings, paragraphs, lists, code
/// blocks and tables, with inline styles. The file stays the source.
struct MarkdownReport: View {
    private enum Block {
        case heading(Int, String)
        case text(String)
        case code(String)
        case table(rows: [[String]], header: Bool)
    }

    private let blocks: [Block]

    init(_ source: String) {
        blocks = Self.parse(source)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(blocks.indices, id: \.self) { index in
                switch blocks[index] {
                case .heading(let level, let text):
                    Text(Self.inline(text))
                        .font(level <= 2 ? .title3.weight(.semibold) : .headline)
                        .padding(.top, 8)
                case .text(let text):
                    Text(Self.inline(text))
                case .code(let text):
                    Text(text)
                        .font(.system(.callout, design: .monospaced))
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
                case .table(let rows, let header):
                    tableView(rows, header: header)
                }
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Cells in proportional type, so Chinese columns line up; the header row bold and
    /// ruled off. A row short of cells leaves the rest empty.
    private func tableView(_ rows: [[String]], header: Bool) -> some View {
        let columns = rows.map(\.count).max() ?? 0
        return Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 8) {
            ForEach(rows.indices, id: \.self) { row in
                GridRow {
                    ForEach(0..<columns, id: \.self) { column in
                        Text(Self.inline(column < rows[row].count ? rows[row][column] : ""))
                            .font(header && row == 0 ? .body.weight(.semibold) : .body)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if header && row == 0 { Divider() }
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
    }

    /// A run of `|` lines: their cells, without the `| --- |` rule, which when it comes
    /// second marks the first line as the header.
    nonisolated static func table(_ lines: [String]) -> (rows: [[String]], header: Bool) {
        func isRule(_ line: String) -> Bool {
            line.contains("-") && line.allSatisfy { "|:- ".contains($0) }
        }
        let rows = lines.filter { !isRule($0) }.map { line -> [String] in
            var cells = line.trimmingCharacters(in: .whitespaces)
            if cells.hasPrefix("|") { cells.removeFirst() }
            if cells.hasSuffix("|") { cells.removeLast() }
            return cells.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
        }
        return (rows, lines.count > 1 && isRule(lines[1]))
    }

    /// Inline styles only (code, bold, links), for one-line titles as well.
    static func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }

    private static func parse(_ source: String) -> [Block] {
        var blocks: [Block] = []
        var paragraph: [String] = []
        var code: [String]?
        var table: [String] = []

        func flush() {
            if !paragraph.isEmpty { blocks.append(.text(paragraph.joined(separator: "\n"))) }
            if !table.isEmpty {
                let parsed = Self.table(table)
                blocks.append(.table(rows: parsed.rows, header: parsed.header))
            }
            paragraph = []
            table = []
        }

        for line in source.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if let lines = code {
                    blocks.append(.code(lines.joined(separator: "\n")))
                    code = nil
                } else {
                    flush()
                    code = []
                }
            } else if code != nil {
                code?.append(line)
            } else if trimmed.isEmpty {
                flush()
            } else if trimmed.hasPrefix("|") {
                if !paragraph.isEmpty { flush() }
                table.append(trimmed)
            } else if let hashes = trimmed.firstIndex(where: { $0 != "#" }), hashes != trimmed.startIndex,
                      trimmed[hashes] == " " {
                flush()
                let level = trimmed.distance(from: trimmed.startIndex, to: hashes)
                blocks.append(.heading(level, String(trimmed[hashes...]).trimmingCharacters(in: .whitespaces)))
            } else if let item = listItem(line) {
                flush()
                blocks.append(.text(item))
            } else {
                if !table.isEmpty { flush() }
                paragraph.append(trimmed)
            }
        }
        if let lines = code { blocks.append(.code(lines.joined(separator: "\n"))) }
        flush()
        return blocks
    }

    /// "- x" and "* x" become bullets; numbered items ("1.") and lettered ones ("a.")
    /// keep their marker. Indented items keep their indent.
    private static func listItem(_ line: String) -> String? {
        let indent = String(repeating: "    ", count: line.prefix(while: { $0 == " " }).count / 2)
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
            return indent + "• " + trimmed.dropFirst(2)
        }
        if let dot = trimmed.firstIndex(of: "."), dot != trimmed.startIndex, trimmed[dot...].hasPrefix(". ") {
            let marker = trimmed[..<dot]
            let lettered = marker.count == 1 && marker.allSatisfy { $0.isASCII && $0.isLowercase }
            if marker.allSatisfy(\.isNumber) || lettered { return indent + trimmed }
        }
        return nil
    }
}
