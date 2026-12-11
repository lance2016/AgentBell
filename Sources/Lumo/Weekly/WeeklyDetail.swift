import AppKit
import BellCore
import BellUI
import SwiftUI

/// What can be done with a saved report, from its page, the toolbar or the list's menu.
@MainActor
enum WeeklyActions {
    static func open(_ record: WeeklyRecord) {
        NSWorkspace.shared.open(record.reportURL)
    }

    static func reveal(_ record: WeeklyRecord) {
        NSWorkspace.shared.activateFileViewerSelecting([record.reportURL])
    }

    static func canResume(_ record: WeeklyRecord) -> Bool {
        record.sessionID != nil && FileManager.default.fileExists(atPath: record.workspace)
    }

    /// Opens the report's own session in the terminal, to ask for changes in words.
    static func resume(_ record: WeeklyRecord, store: SessionStore) {
        guard let sessionID = record.sessionID, canResume(record) else { return }
        guard case .ready(let executable) = store.claude else {
            alert("找不到 Claude Code", "请先在 \(AppBrand.displayName) 通用设置选择可用的 Claude。")
            return
        }
        Task {
            do {
                try await TerminalJumper.launchClaude(
                    in: .current, executable: executable, directory: record.workspace, resumeSessionID: sessionID
                ) {}
                store.pollNow()
            } catch {
                alert("无法在终端继续", error.localizedDescription)
            }
        }
    }

    static func alert(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.runModal()
    }
}

/// Picks the week and shows how much there is to write from before anything is sent.
struct NewWeeklyForm: View {
    let store: SessionStore
    let weekly: WeeklyStore
    @Bindable var state: WeeklyWindowState
    let openSettings: () -> Void

    /// The sessions read for a week, and when: reading them again takes seconds.
    private struct Read {
        let period: WeeklyPeriod
        let material: WeeklyMaterial
        let reviews: [ReviewedWork]
        /// Weekly reports already written for weeks of the month; 0 for a week.
        let weeklyReports: Int
        let at: Date
    }

    /// A read older than this is done again when the report starts.
    private static let freshness: TimeInterval = 300

    @AppStorage(WeeklyPreference.model) private var defaultModel = ClaudeModel.recommended
    @ViewState private var read: Read?
    @ViewState private var problem: String?
    @ViewState private var excluded = WeeklyPreference.excludedProjects
    @ViewState private var sources = WeeklyPreference.sources

    private var model: Binding<ClaudeModel> {
        Binding(get: { state.model ?? defaultModel }, set: { state.model = $0 })
    }

    private var current: Read? { read?.period == state.period ? read : nil }

    /// The week's material as the report would merge it, from the projects ticked.
    private func merged(_ read: Read) -> ReportMaterial {
        ReportMaterial(interval: read.period.interval(), sessions: read.material.excluding(excluded),
                       tasks: WeeklyStore.tasks(store.tasks.tasks, excluding: excluded), reviews: read.reviews)
    }

    /// Starting needs no finished read; it only waits out a period with nothing picked.
    private var canStart: Bool {
        guard let current else { return true }
        return current.weeklyReports > 0 || !merged(current).isEmpty(for: sources)
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    Picker("时间", selection: $state.period) {
                        ForEach(WeeklyPeriod.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    LabeledContent("日期", value: WeeklyPeriod.days(state.period.interval()))
                    LabeledContent("会话记录") { materialStatus }
                    if let current, current.period.isMonth {
                        LabeledContent("已有周报", value: current.weeklyReports == 0
                                       ? "没有，各周都从会话记录整理" : "\(current.weeklyReports) 份，其余几周从会话记录补")
                    }
                } header: {
                    Text("生成\(state.period.kind)")
                }
                if let current {
                    sourcesSection(merged(current))
                }
                if let projects = current?.material.projects, !projects.isEmpty {
                    Section {
                        ForEach(projects) { project in
                            projectToggle(project, among: projects)
                        }
                    } header: {
                        Text("项目")
                    } footer: {
                        Text("不勾选的项目不会写进\(state.period.kind)，下次也会保持不勾选。")
                            .foregroundStyle(.secondary)
                    }
                }
                Section {
                    Picker("模型", selection: model) {
                        ForEach(ClaudeModel.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                } footer: {
                    Text("会把勾选的素材交给所选模型整理：会话里的提问和每轮最后的回答、开发任务的小结和处理过的问题、审查记录。\(AppBrand.displayName) 发起的审查、周报和小结会话本身不算在会话记录里。")
                        .foregroundStyle(.secondary)
                }
                if let problem {
                    InlineError(problem).textSelection(.enabled)
                }
            }
            .formStyle(.grouped)
            .formColumn()

            Divider()
            HStack {
                Button("周报设置…", action: openSettings)
                Spacer()
                // ⌘↩, as 开始审查 starts a review.
                Button("生成\(state.period.kind)", action: start)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: .command)
                    .help("生成\(state.period.kind)（⌘↩）")
                    .disabled(!canStart)
            }
            .padding(.vertical, 16)
            .pageColumn(maxWidth: BellLayout.reportWidth)
        }
        .navigationTitle("生成\(state.period.kind)")
        .task(id: state.period) {
            problem = nil
            let period = state.period
            let interval = period.interval()
            let material = await WeeklyStore.collect(interval)
            guard !Task.isCancelled else { return }
            let reports = period.isMonth
                ? WeeklyPeriod.weeks(in: interval).count { week in
                    MonthlyMaterial.report(for: week, in: interval, among: weekly.records) != nil
                }
                : 0
            read = Read(period: period, material: material, reviews: WeeklyStore.reviews(in: interval),
                        weeklyReports: reports, at: Date())
        }
    }

    @ViewBuilder private var materialStatus: some View {
        if let material = current?.material {
            let picked = material.excluding(excluded)
            if material.sessionCount == 0 {
                Text("这段时间没有会话记录").foregroundStyle(.secondary)
            } else if picked.sessionCount == 0 {
                Text("没有勾选项目").foregroundStyle(.secondary)
            } else {
                Text("\(picked.sessionCount) 个会话 · \(picked.turnCount) 轮对话 · \(picked.projectCount) 个项目")
            }
        } else {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("正在读取…").foregroundStyle(.secondary)
            }
        }
    }

    /// The sources with something in them this period, each with what it holds. Kept
    /// across reports, like the projects.
    @ViewBuilder private func sourcesSection(_ material: ReportMaterial) -> some View {
        let shown = ReportSource.allCases.filter { material.count(of: $0) > 0 }
        if !shown.isEmpty {
            Section {
                ForEach(shown, id: \.self) { source in
                    Toggle(isOn: Binding(
                        get: { sources.contains(source) },
                        set: { on in
                            if on { sources.insert(source) } else { sources.remove(source) }
                            WeeklyPreference.sources = sources
                        }
                    )) {
                        Text(source.title)
                        Text(Self.describe(source, material))
                    }
                    .toggleStyle(.checkbox)
                }
            } header: {
                Text("素材")
            } footer: {
                Text("关联到任务的会话写在任务下面，其余按项目写，同一个会话只出现一次。")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private static func describe(_ source: ReportSource, _ material: ReportMaterial) -> String {
        switch source {
        case .sessions: "\(material.sessions.sessionCount) 个会话 · \(material.sessions.turnCount) 轮对话"
        case .tasks: "\(material.tasks.count) 个任务：" + material.tasks.prefix(3).map(\.title).joined(separator: "、")
            + (material.tasks.count > 3 ? "…" : "")
        case .reviews: "\(material.reviews.count) 次审查"
        }
    }

    /// A project of the same name as another says where it is.
    private func projectToggle(_ project: WeeklyMaterial.Project, among all: [WeeklyMaterial.Project]) -> some View {
        let included = Binding(
            get: { !excluded.contains(project.root) },
            set: { include in
                if include { excluded.remove(project.root) } else { excluded.insert(project.root) }
                WeeklyPreference.excludedProjects = excluded
            }
        )
        let duplicated = all.contains { $0.root != project.root && $0.name == project.name }
        return Toggle(isOn: included) {
            Text(project.name)
            Text(duplicated
                 ? "\(project.sessionCount) 个会话 · \(project.turnCount) 轮对话 · \((project.root as NSString).abbreviatingWithTildeInPath)"
                 : "\(project.sessionCount) 个会话 · \(project.turnCount) 轮对话")
        }
        .toggleStyle(.checkbox)
        .help((project.root as NSString).abbreviatingWithTildeInPath)
    }

    private func start() {
        guard canStart else { return }
        guard case .ready = store.claude else {
            problem = "找不到 Claude Code。请先在 \(AppBrand.displayName) 通用设置选择可用的 Claude。"
            return
        }
        let fresh = current.flatMap { Date().timeIntervalSince($0.at) < Self.freshness ? $0.material : nil }
        let id = weekly.start(state.period, model: model.wrappedValue, material: fresh)
        state.model = nil
        state.selection = [id]
    }
}

/// A report still being written, or one that failed in this run.
struct WeeklyJobDetail: View {
    let job: WeeklyStore.Job
    let weekly: WeeklyStore
    /// Asks before stopping: the window holds the confirmation, shared with the list's menu.
    let stop: () -> Void
    /// Takes a failed report off the list; the panel also leaves its page.
    let remove: () -> Void

    var body: some View {
        // Left-aligned in the report's column, as a saved report reads.
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                switch job.stage {
                case .collecting, .writing:
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        TimelineView(.periodic(from: job.startedAt, by: 1)) { context in
                            Text("\(job.stage == .collecting ? "正在读取会话记录" : "Claude 正在写\(job.period.kind)")（\(ReviewActions.elapsed(since: job.startedAt, now: context.date))）")
                                .font(.title3)
                                .monospacedDigit()
                        }
                    }
                    Text("可以关闭窗口，写好后会通知你。")
                        .foregroundStyle(.secondary)
                    Button("停止生成…", action: stop)
                case .failed(let message):
                    Label("\(job.period.kind)没写成", systemImage: "exclamationmark.triangle.fill")
                        .font(.title3)
                        .foregroundStyle(Color.bellRed)
                        .accessibilityAddTraits(.isHeader)
                    Text(message)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Spacer(minLength: 0)
                        Button("移除", action: remove)
                        Button("重试") { weekly.retry(job.id) }
                            .buttonStyle(.borderedProminent)
                    }
                }
                Divider()
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                    GridRow { Text("时间").foregroundStyle(.secondary); Text("\(job.period.title) · \(WeeklyPeriod.days(job.interval))") }
                    if let material = job.material {
                        GridRow { Text("素材").foregroundStyle(.secondary); Text("\(material.sessionCount) 个会话 · \(material.turnCount) 轮对话") }
                    }
                    GridRow { Text("模型").foregroundStyle(.secondary); Text(job.model.title) }
                }
                .font(.callout)
            }
            .workspaceColumn(maxWidth: BellLayout.reportWidth)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle(job.title)
    }
}

/// A saved report: read as Markdown, or edited in place. Edits are saved to `report.md`
/// as you type, so there is nothing to forget to save.
struct WeeklyReportDetail: View {
    let record: WeeklyRecord
    let weekly: WeeklyStore
    let store: SessionStore
    let delete: () -> Void
    var embedded = false
    /// In the panel the report's bar also leads back to the list.
    var back: (() -> Void)? = nil
    var detach: (() -> Void)? = nil

    private enum Mode: Hashable { case preview, edit }

    /// Typing pauses this long before the file is written.
    private static let saveDelay: Duration = .milliseconds(600)

    @ViewState private var mode = Mode.preview
    @ViewState private var text = ""
    /// What the file holds, and whose file it is: the view outlives a change of record.
    @ViewState private var saved = ""
    @ViewState private var loaded: WeeklyRecord?
    @ViewState private var missing = false
    @ViewState private var copied = false
    /// The last write failed: said once with an alert, then in the subtitle until one works.
    @ViewState private var saveFailed = false
    @AppStorage(WeeklyPreference.reviseRequest) private var reviseRequest = "更简洁：每条一句话，只写做成了什么，去掉过程和细节。"
    @ViewState private var asking = false

    private var archive: WeeklyArchive { weekly.archive }
    /// Claude is rewriting the record shown; editing waits until it is back.
    private var revising: Bool { weekly.revisions.running.contains(record.id) }
    /// The text before the last rewrite of the record shown, to put back.
    private var original: String? { weekly.revisions.originals[record.id] }

    var body: some View {
        Group {
            if missing {
                ContentUnavailableView("找不到\(record.period.kind)文件", systemImage: "doc.questionmark",
                                       description: Text(record.reportURL.path))
            } else if mode == .edit {
                TextEditor(text: $text)
                    .font(.system(.body, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .padding(.vertical, 16)
                    .pageColumn(maxWidth: BellLayout.reportWidth)
                    .accessibilityLabel("\(record.period.kind)内容")
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        header
                        Divider()
                        MarkdownReport(text)
                    }
                    .workspaceColumn(maxWidth: BellLayout.reportWidth)
                }
            }
        }
        .navigationTitle(record.title)
        .navigationSubtitle(subtitle)
        .sheet(isPresented: $asking) {
            WeeklyReviseSheet(kind: record.period.kind, request: $reviseRequest) {
                asking = false
                revise()
            }
        }
        .task(id: record.id) { load() }
        // A rewrite or a restore wrote the file: show it, so the next keystroke saves on top of it.
        .onChange(of: weekly.revisions.landed[record.id]) { _, _ in
            // A change of record is `load`'s, which first saves what was typed in the last one.
            if loaded?.id == record.id { reread() }
        }
        .onChange(of: revising) { _, now in if now { mode = .preview } }
        .task(id: text) {
            do { try await Task.sleep(for: Self.saveDelay) } catch { return }
            save()
        }
        .onDisappear { save() }
        // "已复制" is a moment's answer, as on a task's review reply, not a state.
        .task(id: copied) {
            guard copied else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            copied = false
        }
        .toolbar {
            if !embedded {
                ToolbarItem(placement: .principal) { modePicker }
                ToolbarItemGroup(placement: .primaryAction) { reportActions }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if embedded {
                WorkspaceToolbar(columnWidth: BellLayout.workspaceWidth) {
                    if let back { ReportBackButton(action: back) }
                    modePicker.fixedSize()
                    if let saveStatus {
                        Text(saveStatus)
                            .font(.rowDetail)
                            .foregroundStyle(saveFailed && text != saved ? Color.bellRed : Color.secondary)
                            .lineLimit(1)
                    }
                } trailing: {
                    ReportBarActions {
                        if let detach {
                            ReportDetachButton {
                                // Asked for, so a failed save is said again rather than the click doing nothing.
                                save(sayingFailure: true)
                                if text == saved { detach() }
                            }
                        }
                        Menu("更多操作", systemImage: "ellipsis.circle") { reportActions }
                            .fixedSize()
                    }
                }
            }
        }
    }

    private var modePicker: some View {
        Picker("显示方式", selection: $mode) {
            Label("预览", systemImage: "doc.richtext").tag(Mode.preview)
            Label("编辑", systemImage: "pencil").tag(Mode.edit)
        }
        .pickerStyle(.segmented)
        .labelStyle(.titleOnly)
        .labelsHidden()
        .help("预览排版，或直接修改 Markdown")
        .disabled(missing || revising)
    }

    @ViewBuilder private var reportActions: some View {
        Button {
            NSPasteboard.general.clearContents()
            copied = NSPasteboard.general.setString(text, forType: .string)
            if copied { AccessibilityNotification.Announcement("已复制").post() }
        } label: {
            Label(copied ? "已复制" : "复制\(record.period.kind)", systemImage: copied ? "checkmark" : "doc.on.doc")
        }
        .help("复制\(record.period.kind)的 Markdown 内容")
        .disabled(missing)
        Button { asking = true } label: { Label("按要求重写…", systemImage: "wand.and.stars") }
            .help("写下要求（比如更简洁），让 Claude 改写这份\(record.period.kind)")
            .disabled(missing || revising)
        Button { WeeklyActions.reveal(record) } label: { Label("在访达中显示", systemImage: "folder") }
            .help("在访达中显示 report.md")
            .disabled(missing)
        Button { WeeklyActions.open(record) } label: { Label("用默认应用打开", systemImage: "arrow.up.forward.app") }
            .help("用默认应用打开 report.md")
            .disabled(missing)
        Button { WeeklyActions.resume(record, store: store) } label: { Label("在终端继续", systemImage: "terminal") }
            .help(WeeklyActions.canResume(record)
                  ? "在终端里接着这次会话，让 Claude 改\(record.period.kind)"
                  : "这次会话的目录已不在，无法继续")
            .disabled(!WeeklyActions.canResume(record))
        Button(role: .destructive, action: delete) { Label("删除…", systemImage: "trash") }
            .help("删除这份\(record.period.kind)")
    }

    private var subtitle: String {
        saveStatus ?? "\(record.sessionCount) 个会话 · \(record.model.title)"
    }

    /// Whether the edits reached the file: while editing, and after a failed write until
    /// one works.
    private var saveStatus: String? {
        if saveFailed && text != saved { return "保存失败，未保存" }
        guard mode == .edit else { return nil }
        return text == saved ? "已保存" : "正在保存…"
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(record.title).font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Text("\(record.period.title) · \(record.sessionCount) 个会话、\(record.turnCount) 轮对话 · \(record.model.title) · \(record.finishedAt.formatted(date: .abbreviated, time: .shortened))")
                .foregroundStyle(.secondary)
            Text((record.reportURL.path as NSString).abbreviatingWithTildeInPath)
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            if revising {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Claude 正在按要求改写，写好后替换下面的内容…").foregroundStyle(.secondary)
                }
            } else if original != nil {
                HStack(spacing: 8) {
                    Text("已按要求改写。").foregroundStyle(.secondary)
                    Button("恢复原稿", action: restore)
                    Button("再改一次…") { asking = true }
                }
            }
        }
    }

    /// Writes what is pending for the record shown before, then reads this one's file:
    /// it may have been edited elsewhere since.
    private func load() {
        save()
        copied = false
        reread()
    }

    /// Shows what the record's file holds now.
    private func reread() {
        saveFailed = false
        let report = archive.report(record)
        missing = report == nil
        text = report ?? ""
        saved = text
        loaded = record
    }

    private func save(sayingFailure: Bool = false) {
        // While Claude rewrites the file, its answer is what goes in.
        guard let loaded, text != saved, !weekly.revisions.running.contains(loaded.id) else { return }
        do {
            try archive.write(text, to: loaded)
            saved = text
            saveFailed = false
        } catch {
            // Autosave runs at every pause in typing: alert once, not at each retry.
            if !saveFailed || sayingFailure {
                WeeklyActions.alert("无法保存\(loaded.period.kind)", error.localizedDescription)
            }
            saveFailed = true
        }
    }

    /// Sends the text as it stands, edits included. The store writes the answer to the
    /// file: the page may show another record, or be closed, by the time it is back.
    private func revise() {
        guard case .ready(let executable) = store.claude else {
            WeeklyActions.alert("找不到 Claude Code", "请先在 \(AppBrand.displayName) 通用设置选择可用的 Claude。")
            return
        }
        save()
        mode = .preview
        weekly.revise(record, from: text, request: reviseRequest, claude: executable)
    }

    /// Puts back the text from before the rewrite.
    private func restore() {
        do {
            try weekly.revisions.restore(record)
        } catch {
            WeeklyActions.alert("无法恢复原稿", error.localizedDescription)
        }
    }
}

/// Asks what to change in a report before Claude rewrites it. The request is kept for
/// next time: it is usually the same, such as shorter.
struct WeeklyReviseSheet: View {
    let kind: String
    @Binding var request: String
    let start: () -> Void
    @Environment(\.dismiss) private var dismiss

    private var canStart: Bool { !request.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("按要求重写\(kind)").font(.title3.weight(.semibold))
            Text("Claude 会按要求改写当前内容（包括你改过的地方），写好后替换原稿。不满意可以恢复原稿。")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("要求", text: $request, prompt: Text("例如：更简洁，每条一句话"), axis: .vertical)
                .lineLimit(3...6)
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("重写", action: start)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canStart)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}
