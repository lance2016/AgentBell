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
    /// Takes a failed review off the list; the panel also leaves its page.
    let remove: () -> Void
    let openSettings: () -> Void

    /// What a missing or logged-out glab needs, to copy into a terminal.
    private static let glabCommands = "brew install glab\nglab auth login"

    var body: some View {
        // Left-aligned in the report's column, as a saved report reads.
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                switch job.stage {
                case .preparing, .reviewing:
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        TimelineView(.periodic(from: job.startedAt, by: 1)) { context in
                            Text("\(job.stage == .preparing ? "正在拉取审查范围" : "Claude 正在审查")（\(ReviewActions.elapsed(since: job.startedAt, now: context.date))）")
                                .font(.title3)
                                .monospacedDigit()
                        }
                    }
                    Text("可以关闭窗口或开始其他审查，完成后会通知你。")
                        .foregroundStyle(.secondary)
                    Button("停止审查…", action: stop)
                case .failed(let message):
                    Label("审查失败", systemImage: "exclamationmark.triangle.fill")
                        .font(.title3)
                        .foregroundStyle(Color.bellRed)
                        .accessibilityAddTraits(.isHeader)
                    Text(message)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    if message.contains("glab") {
                        HStack(alignment: .top, spacing: 8) {
                            Text(Self.glabCommands)
                                .font(.system(.callout, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            CopyReportButton(report: Self.glabCommands, compact: true, prefixed: false)
                        }
                        .padding(10)
                        .background(BellLayout.insetFill, in: RoundedRectangle(cornerRadius: 6))
                    }
                    HStack {
                        Button("审查设置…", action: openSettings)
                        Spacer(minLength: 0)
                        Button("移除", action: remove)
                        Button("重试") { reviews.retry(job.id) }
                            .buttonStyle(.borderedProminent)
                    }
                }
                Divider()
                summary
            }
            .workspaceColumn(maxWidth: BellLayout.reportWidth)
        }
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
    @ViewState private var commenting = false
    /// Which findings went to GitLab, and when.
    @ViewState private var commented: [String: Date] = [:]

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
            commented = CommentLog().load()[record.id] ?? [:]
        }
        .sheet(isPresented: $commenting) {
            if let report {
                GitLabCommentSheet(record: record, report: report) { ids in
                    if !ids.isEmpty {
                        commented = (try? CommentLog().add(ids, for: record.id))?[record.id] ?? commented
                    }
                    commenting = false
                }
            }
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
                    if !editing {
                        editButton
                        sendMenu
                        if record.mergeRequest != nil { gitLabButton }
                    }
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
                        sendMenu
                        // Out on the bar beside 发给同事 when there is an MR to post to.
                        if record.mergeRequest != nil { gitLabButton }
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
        // While editing it would copy the file, not the words on screen.
        if !editing {
            Button {
                copied = ReviewActions.copy(record, from: archive)
                if copied { AccessibilityNotification.Announcement("已复制").post() }
            } label: {
                Label(copied ? "已复制" : "复制报告", systemImage: copied ? "checkmark" : "doc.on.doc")
            }
            .help("复制报告的 Markdown 内容")
        }
        taskMenu
        if record.mergeRequest == nil { gitLabButton }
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

    /// Both ways out send the file, so neither goes while a draft differs from it.
    private var draftBlocks: String? { draft == nil ? nil : "先保存或放弃草稿" }

    private var gitLabButton: some View {
        Button { commenting = true } label: { Label("发到 GitLab…", systemImage: "text.bubble") }
            .help(record.mergeRequest == nil
                  ? "这份报告不是审查 MR 得来的，没有可以发的 MR"
                  : draftBlocks ?? "挑几条问题，作为评论发到 MR 上")
            .disabled(record.mergeRequest == nil || report == nil || draft != nil)
    }

    /// Out on the bar, not under 更多操作: sending to the MR's author is the usual next step.
    private var sendMenu: some View {
        PeerSendMenu(store: store, report: report, repository: record.repositoryName, reviewID: record.id,
                     unavailable: draftBlocks)
            .fixedSize()
    }

    private var taskMenu: some View {
        ReviewTaskMenu(report: report, head: record.head, branch: record.sourceBranch,
                       repository: record.repository,
                       repositoryName: ProjectInfo.lookup(cwd: record.repository).name,
                       tasks: store.tasks, attached: openTask, openTask: openTask)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(record.repositoryName) · \(record.range)").font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            if let number = record.mergeRequestNumber {
                Text("!\(number) " + (record.mergeRequestTitle ?? "")).font(.headline)
            }
            HStack(spacing: 6) {
                if let author = record.mergeRequestAuthor {
                    Text("提交人 \(author)")
                    Text("·")
                }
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
            if let last = commented.values.max() {
                Text("已发到 GitLab \(commented.count) 条（\(last.formatted(date: .abbreviated, time: .shortened))）")
                    .foregroundStyle(.secondary)
            }
            if let notes = store.peers.sent[record.id], !notes.isEmpty {
                Text("已发给 " + notes.map { "\($0.name)（\($0.at.formatted(date: .abbreviated, time: .shortened))）" }
                    .joined(separator: "、"))
                    .foregroundStyle(.secondary)
            }
            Text((record.reportURL.path as NSString).abbreviatingWithTildeInPath)
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
    }
}

/// A read-only rendering of the report's Markdown: headings, paragraphs, lists, quotes,
/// rules, code blocks and tables, with inline styles. The file stays the source.
struct MarkdownReport: View {
    enum Block: Equatable {
        case heading(Int, String)
        case text(String)
        /// `indent` levels in, behind its marker: •, 1. or a.
        case listItem(indent: Int, marker: String, text: String)
        case quote(String)
        case rule
        case code(String)
        case table(rows: [[String]], header: Bool)
    }

    private let blocks: [Block]
    /// Off where the whole text is a button, so a click opens rather than selects.
    private let selectable: Bool

    /// `maxBlocks` keeps only the first blocks, for a folded preview.
    init(_ source: String, selectable: Bool = true, maxBlocks: Int? = nil) {
        let all = Self.parse(source)
        blocks = maxBlocks.map { Array(all.prefix($0)) } ?? all
        self.selectable = selectable
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(blocks.indices, id: \.self) { index in
                switch blocks[index] {
                case .heading(let level, let text):
                    Text(Self.inline(text))
                        .font(level <= 2 ? .title3.weight(.semibold) : .headline)
                        .padding(.top, 8)
                        .accessibilityAddTraits(.isHeader)
                case .text(let text):
                    Text(Self.inline(text))
                case .listItem(let indent, let marker, let text):
                    // A wrapped line starts under the text, not under the marker.
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(marker)
                        Text(Self.inline(text)).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.leading, CGFloat(indent) * 18)
                case .quote(let text):
                    Text(Self.inline(text))
                        .foregroundStyle(.secondary)
                        .padding(.leading, 12)
                        .overlay(alignment: .leading) {
                            Rectangle().fill(.quaternary).frame(width: 3)
                        }
                case .rule:
                    Divider().padding(.vertical, 4)
                case .code(let text):
                    // Long lines scroll sideways rather than wrap, so code keeps its shape.
                    ScrollView(.horizontal) {
                        Text(text)
                            .font(.system(.callout, design: .monospaced))
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(10)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
                case .table(let rows, let header):
                    tableView(rows, header: header)
                }
            }
        }
        .modifier(Selectable(enabled: selectable))
        .frame(maxWidth: .infinity, alignment: .leading)
        // Reports come from colleagues, and quote code under review.
        .webLinksOnly()
    }

    private struct Selectable: ViewModifier {
        let enabled: Bool

        func body(content: Content) -> some View {
            if enabled { content.textSelection(.enabled) } else { content.textSelection(.disabled) }
        }
    }

    /// Cells in proportional type, so Chinese columns line up; the header row bold and
    /// ruled off. A row short of cells leaves the rest empty. Columns are as wide as their
    /// words; the last takes what is left.
    private func tableView(_ rows: [[String]], header: Bool) -> some View {
        let columns = rows.map(\.count).max() ?? 0
        return Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 8) {
            ForEach(rows.indices, id: \.self) { row in
                GridRow {
                    ForEach(0..<columns, id: \.self) { column in
                        Text(Self.inline(column < rows[row].count ? rows[row][column] : ""))
                            .font(header && row == 0 ? .body.weight(.semibold) : .body)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: column == columns - 1 ? .infinity : nil, alignment: .leading)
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

    nonisolated static func parse(_ source: String) -> [Block] {
        var blocks: [Block] = []
        var paragraph: [String] = []
        var code: [String]?
        var table: [String] = []
        var quote: [String] = []

        func flush() {
            if !paragraph.isEmpty { blocks.append(.text(paragraph.joined(separator: "\n"))) }
            if !table.isEmpty {
                let parsed = Self.table(table)
                blocks.append(.table(rows: parsed.rows, header: parsed.header))
            }
            if !quote.isEmpty { blocks.append(.quote(quote.joined(separator: "\n"))) }
            paragraph = []
            table = []
            quote = []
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
                if !paragraph.isEmpty || !quote.isEmpty { flush() }
                table.append(trimmed)
            } else if isRule(trimmed) {
                flush()
                blocks.append(.rule)
            } else if trimmed.hasPrefix(">") {
                if !paragraph.isEmpty || !table.isEmpty { flush() }
                let text = trimmed.dropFirst()
                quote.append(String(text.hasPrefix(" ") ? text.dropFirst() : text))
            } else if let hashes = trimmed.firstIndex(where: { $0 != "#" }), hashes != trimmed.startIndex,
                      trimmed[hashes] == " " {
                flush()
                let level = trimmed.distance(from: trimmed.startIndex, to: hashes)
                blocks.append(.heading(level, String(trimmed[hashes...]).trimmingCharacters(in: .whitespaces)))
            } else if let item = listItem(line) {
                flush()
                blocks.append(item)
            } else {
                if !table.isEmpty || !quote.isEmpty { flush() }
                paragraph.append(trimmed)
            }
        }
        if let lines = code { blocks.append(.code(lines.joined(separator: "\n"))) }
        flush()
        return blocks
    }

    /// `---`, `***` or `___`, spaced or not: a rule across the page.
    private nonisolated static func isRule(_ line: String) -> Bool {
        let marks = line.filter { $0 != " " }
        guard marks.count >= 3, let first = marks.first, "-*_".contains(first) else { return false }
        return marks.allSatisfy { $0 == first }
    }

    /// "- x" and "* x" become bullets; numbered items ("1.") and lettered ones ("a.")
    /// keep their marker. Two spaces of indent are a level.
    private nonisolated static func listItem(_ line: String) -> Block? {
        let indent = line.prefix(while: { $0 == " " }).count / 2
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
            return .listItem(indent: indent, marker: "•", text: String(trimmed.dropFirst(2)))
        }
        if let dot = trimmed.firstIndex(of: "."), dot != trimmed.startIndex, trimmed[dot...].hasPrefix(". ") {
            let marker = trimmed[..<dot]
            let lettered = marker.count == 1 && marker.allSatisfy { $0.isASCII && $0.isLowercase }
            if marker.allSatisfy(\.isNumber) || lettered {
                return .listItem(indent: indent, marker: marker + ".", text: String(trimmed[dot...].dropFirst(2)))
            }
        }
        return nil
    }
}
