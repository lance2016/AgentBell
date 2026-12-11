import AppKit
import BellCore
import BellUI
import SwiftUI

/// 提交: every change in the workspace (`git add -A`) as one commit on the branch it is
/// on, or folded into the last one. The list follows the workspace, and the commit is
/// refused when the changes moved since it was read (`WorkspaceGit.commit(shown:)`). The
/// repository's commit hooks run as in a terminal; when they fail, what they printed
/// stays in the sheet. 取消 stops a commit still running.
struct CommitSheet: View {
    let status: WorkspaceGit.Status
    let live: Session?
    let actions: TaskActions
    let close: () -> Void

    /// Nil until read.
    @ViewState private var files: [GitSnapshot.FileChange]?
    @ViewState private var message = ""
    @ViewState private var amend = false
    /// The last commit's message, put in by ticking amend, so unticking takes it out again.
    @ViewState private var amendMessage: String?
    @ViewState private var work: Task<Void, Never>?
    @ViewState private var startedAt: Date?
    @ViewState private var failure: WorkspaceGit.Failure?

    private var running: Bool { work != nil }
    private var branch: String { status.branch ?? "" }
    /// The last commit is on origin already: amending it means a force push later.
    private var lastCommitPushed: Bool { status.remoteHead != nil && status.ahead == 0 }
    private var canCommit: Bool {
        guard !running, let files else { return false }
        return !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (!files.isEmpty || amend)
    }

    var body: some View {
        GitSheetFrame {
            GitSheetHeading(title: amend ? "修改上一次提交" : "提交", detail: status.root)
            DestinationBox(lines: [("分支", branch)])
            if status.isProtected {
                Note("你在 \(branch) 上直接提交。团队走 MR 的话，应该先切到功能分支。", color: .amberText)
            }
            VStack(alignment: .leading, spacing: 4) {
                if let files {
                    Text("会提交全部 \(files.count) 个改动").font(.rowDetail).foregroundStyle(.secondary)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(files, id: \.path) { file in
                                Text("\(Self.mark(file.kind))  \(file.path)")
                                    .font(.toolCode)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 110)
                } else {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在读取改动…").font(.rowDetail).foregroundStyle(.secondary)
                    }
                }
            }
            MultilineField(placeholder: "提交信息，比如 fix: shorten long lines", label: "提交信息", text: $message,
                           font: .toolCode, minHeight: 36, maxHeight: 110)
            if status.head != nil {
                Toggle("修改上一次提交（amend）", isOn: $amend)
                    .toggleStyle(.checkbox)
                    .font(.rowDetail)
                    .onChange(of: amend) { _, on in amendChanged(on) }
                if amend && lastCommitPushed {
                    Note("上一次提交已经推送到 origin，修改后需要强制推送。", color: .amberText)
                }
            }
            if status.preCommitHookMissing {
                Note("仓库配了 pre-commit，但本机没装提交钩子，这次提交不会检查格式。", color: .amberText)
            }
            CommandText("git add -A && git commit\(amend ? " --amend" : "") -m …")
            if let failure {
                FailureView(failure: failure, live: live, actions: actions,
                            hint: "钩子自动改了格式的话，再提交一次就行；行太长这类问题要手改，可以把输出贴给会话处理。")
            }
        } buttons: {
            GitSheetButtons(running: running, runningText: "正在提交，会跑仓库的提交钩子…", since: startedAt,
                            close: close, cancel: { work?.cancel() }) {
                Button(action: commit) {
                    HStack(spacing: 6) {
                        Text(failure == nil ? "提交" : "再提交一次")
                        KeyCap(keys: "⌘↩")
                    }
                }
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.borderedProminent)
                .disabled(!canCommit)
            }
        }
        .interactiveDismissDisabled(running)
        // Read again whenever the workspace's status moves, so the list is what is committed.
        .task(id: status) { files = await GitSnapshot.load(cwd: status.root)?.changes ?? [] }
    }

    private func amendChanged(_ on: Bool) {
        guard on else {
            if let amendMessage, message == amendMessage { message = "" }
            amendMessage = nil
            return
        }
        guard message.isEmpty else { return }
        Task {
            let last = await WorkspaceGit.lastMessage(cwd: status.root)
            guard amend, message.isEmpty else { return }
            message = last
            amendMessage = last
        }
    }

    private func commit() {
        guard canCommit, let shown = files else { return }
        failure = nil
        startedAt = Date()
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        work = Task {
            do {
                try await WorkspaceGit.commit(cwd: status.root, message: text, amend: amend, shown: shown)
                work = nil
                close()
                return
            } catch where Task.isCancelled {
                // Stopped with 取消: nothing to report. What was staged stays staged.
            } catch {
                failure = error as? WorkspaceGit.Failure ?? WorkspaceGit.Failure(error.localizedDescription)
            }
            work = nil
            // A task of its own: this one may be cancelled, which would stop the read.
            Task { files = await GitSnapshot.load(cwd: status.root)?.changes ?? [] }
        }
    }

    private static func mark(_ kind: GitSnapshot.FileChange.Kind) -> String {
        switch kind {
        case .modified: "M"
        case .added: "A"
        case .deleted: "D"
        case .renamed: "R"
        case .conflicted: "U"
        case .untracked: "?"
        }
    }
}

/// 推送 and 强制推送: fetches the branch, shows where it goes and what it sends or drops,
/// runs the repository's 推送前检查, then pushes. Nothing is sent before the button. The
/// check can be stopped with 取消; the push, once sent, cannot. When origin holds someone
/// else's commits, the way on is a rebase onto origin's copy, then an ordinary push.
struct PushSheet: View {
    let cwd: String
    let live: Session?
    let actions: TaskActions
    /// Hands a rebase stopped on clashes to Claude.
    let handOff: () -> Void
    let close: () -> Void

    private enum Phase {
        case loading
        case ready(WorkspaceGit.PushPlan)
        case checking(WorkspaceGit.PushPlan)
        case pushing(WorkspaceGit.PushPlan)
        case amending(WorkspaceGit.PushPlan)
        case rebasing(WorkspaceGit.PushPlan)
        /// The rebase stopped on clashes; the plan is the one it started from.
        case stopped(WorkspaceGit.PushPlan, WorkspaceGit.Rebase)
        case failed(WorkspaceGit.PushPlan?, WorkspaceGit.Failure)
    }

    @ViewState private var phase: Phase = .loading
    @ViewState private var check: String?
    /// The check is being set, in this sheet's place rather than in a sheet over it.
    @ViewState private var settingCheck = false
    /// The last check failed only because it fixed files in place, left uncommitted.
    @ViewState private var checkFixedFiles = false
    @ViewState private var work: Task<Void, Never>?
    @ViewState private var startedAt: Date?

    var body: some View {
        Group {
            if settingCheck {
                ProjectCheckSheet(cwd: cwd) {
                    settingCheck = false
                    Task { await loadCheck() }
                }
            } else {
                plan
            }
        }
        .interactiveDismissDisabled(isRunning)
        .task { await load() }
    }

    private var plan: some View {
        GitSheetFrame {
            switch phase {
            case .loading:
                GitSheetHeading(title: "推送", detail: cwd)
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在读取 origin 上的分支…").font(.rowDetail).foregroundStyle(.secondary)
                }
            case .ready(let plan):
                planView(plan, failure: nil)
            case .checking(let plan), .pushing(let plan), .amending(let plan), .rebasing(let plan):
                planView(plan, failure: nil)
            case .stopped(let plan, let rebase):
                GitSheetHeading(title: "变基到 origin/\(plan.branch)", detail: plan.directory)
                RebaseStoppedView(cwd: cwd, rebase: rebase, handOff: { handOff(); close() }) { await afterRebaseStep(plan) }
            case .failed(let plan, let failure):
                if let plan {
                    planView(plan, failure: failure)
                } else {
                    GitSheetHeading(title: "推送", detail: cwd)
                    FailureView(failure: failure, live: live, actions: actions, hint: nil)
                }
            }
        } buttons: {
            switch phase {
            case .loading:
                GitSheetButtons(running: false, runningText: "", close: close) { EmptyView() }
            case .ready(let plan), .checking(let plan), .pushing(let plan), .amending(let plan), .rebasing(let plan):
                planButtons(plan, failure: nil)
            case .stopped:
                GitSheetButtons(running: false, runningText: "", close: close) { EmptyView() }
            case .failed(let plan, let failure):
                if let plan {
                    planButtons(plan, failure: failure)
                } else {
                    GitSheetButtons(running: false, runningText: "", close: close) {
                        Button("重试") { Task { await load() } }
                    }
                }
            }
        }
    }

    private var isRunning: Bool {
        switch phase {
        case .checking, .pushing, .amending, .rebasing: true
        default: false
        }
    }

    /// The check and the amend can be stopped; a push already sent cannot.
    private var canStop: Bool {
        switch phase {
        case .checking, .amending: true
        default: false
        }
    }

    /// 取消 while running: nil once the push is sent.
    private var stopAction: (() -> Void)? {
        guard canStop else { return nil }
        return {
            // Checked again at the click: the phase may have moved on to the push since.
            guard canStop else { return }
            work?.cancel()
        }
    }

    private var runningText: String {
        switch phase {
        case .checking: return "正在运行推送前检查…"
        case .amending: return "正在并入上一次提交…"
        case .rebasing: return "正在变基…"
        default: return "正在推送…"
        }
    }

    private func load() async {
        phase = .loading
        checkFixedFiles = false
        do {
            let plan = try await WorkspaceGit.preparePush(cwd: cwd)
            await loadCheck()
            phase = .ready(plan)
        } catch {
            phase = .failed(nil, error as? WorkspaceGit.Failure ?? WorkspaceGit.Failure(error.localizedDescription))
        }
    }

    private func loadCheck() async {
        if let status = await WorkspaceGit.status(cwd: cwd) {
            check = ProjectChecks.command(for: status.repositoryKey)
        }
    }

    @ViewBuilder private func planView(_ plan: WorkspaceGit.PushPlan, failure: WorkspaceGit.Failure?) -> some View {
        GitSheetHeading(title: plan.force ? "强制推送" : "推送", detail: plan.directory)
        DestinationBox(lines: [("本地分支", plan.branch), ("推到", "origin/" + plan.branch)])
        if let warning = plan.fetchWarning { Note(warning, color: .amberText) }
        if !plan.outgoing.isEmpty {
            CommitList(title: "要推送的提交（\(plan.outgoing.count)）", commits: plan.outgoing, color: .primary)
        }
        if plan.needsRebase {
            CommitList(title: "origin 上本地还没有的提交（\(plan.overwritten.count)）", commits: plan.overwritten, color: .primary)
        } else if plan.force && !plan.overwritten.isEmpty {
            CommitList(title: "origin 上会被覆盖的提交（\(plan.overwritten.count)）", commits: plan.overwritten, color: .bellRed)
            if plan.refusal == nil {
                Note("这些是你之前推上去的版本（修改或变基之前）。强制推送后 origin 上只留本地的提交。"
                     + "用的是 --force-with-lease：这期间有人往 origin/\(plan.branch) 推了新提交的话，推送会失败，不会覆盖。",
                     color: .secondary)
            }
        }
        if let refusal = plan.refusal { Note(refusal, color: plan.needsRebase ? .secondary : .bellRed) }
        if plan.refusal == nil {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(check == nil ? "没有设置推送前检查" : "推送前检查").font(.rowDetail.weight(.medium))
                    Spacer(minLength: 8)
                    Button(check == nil ? "设置…" : "修改…") { settingCheck = true }
                        .controlSize(.small)
                        .disabled(isRunning)
                }
                if let check { CommandText(check) }
                Text("推送命令").font(.rowDetail.weight(.medium)).padding(.top, 4)
                CommandText(plan.commandLine)
            }
        }
        if let failure {
            FailureView(failure: failure, live: live, actions: actions,
                        hint: plan.force ? "origin 上什么都没覆盖。可以把输出贴给会话处理，改好后再推送"
                                         : "可以把输出贴给会话处理，改好后再推送")
        }
    }

    private func planButtons(_ plan: WorkspaceGit.PushPlan, failure: WorkspaceGit.Failure?) -> some View {
        GitSheetButtons(running: isRunning, runningText: runningText, since: startedAt, close: close,
                        cancel: stopAction) {
            if failure != nil {
                let amends = checkFixedFiles && !plan.isProtected
                let reload = Button("重新读取") { Task { await load() } }
                    .help("重新读取分支和要推送的提交，再点推送会重新检查")
                if amends {
                    reload
                } else {
                    // Nothing else to do here: reading again is the way on.
                    reload.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                }
                if amends {
                    Button("并入上一次提交") { amend(plan) }
                        .buttonStyle(.borderedProminent)
                        .help("把检查改好的文件并入上一次提交（git commit --amend --no-edit），再重新读取推送。不会自动推送。")
                }
            } else if plan.needsRebase {
                Button { rebase(plan) } label: {
                    HStack(spacing: 6) {
                        Text("变基到 origin/\(plan.branch)")
                        KeyCap(keys: "⌘↩")
                    }
                }
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.borderedProminent)
                .disabled(isRunning)
                .help("把你的提交接到 origin 的提交后面（git rebase），之后再推送。工作区要先没有未提交的改动")
            } else if plan.refusal == nil {
                Button { push(plan) } label: {
                    HStack(spacing: 6) {
                        Text(plan.force ? "强制推送" : "推送")
                        KeyCap(keys: "⌘↩")
                    }
                }
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.borderedProminent)
                .tint(plan.force ? Color.bellRed : nil)
                .disabled(isRunning)
            }
        }
    }

    private func push(_ plan: WorkspaceGit.PushPlan) {
        let command = check
        startedAt = Date()
        work = Task {
            do {
                if let command {
                    phase = .checking(plan)
                    guard let status = await WorkspaceGit.status(cwd: cwd) else {
                        throw WorkspaceGit.Failure("读取分支状态失败。")
                    }
                    let result = try await WorkspaceGit.runCheck(command, status: status)
                    checkFixedFiles = result.leftChanges
                    guard result.passed else {
                        throw WorkspaceGit.Failure(WorkspaceGit.checkFailureMessage(result.output), output: result.output)
                    }
                }
                // The last moment 取消 counts: from here on the push is sent and runs to its end.
                try Task.checkCancellation()
                phase = .pushing(plan)
                try await WorkspaceGit.push(plan)
                work = nil
                close()
                return
            } catch where Task.isCancelled {
                phase = .ready(plan)
            } catch {
                phase = .failed(plan, error as? WorkspaceGit.Failure ?? WorkspaceGit.Failure(error.localizedDescription))
            }
            work = nil
        }
    }

    /// Replays the local commits on origin's copy of the branch, then reads the push again:
    /// an ordinary push now. A clash stops the rebase in the sheet.
    private func rebase(_ plan: WorkspaceGit.PushPlan) {
        phase = .rebasing(plan)
        startedAt = Date()
        work = Task {
            do {
                switch try await WorkspaceGit.rebase(cwd: cwd, onto: plan.branch) {
                case .done:
                    work = nil
                    await load()
                    return
                case .stopped:
                    await afterRebaseStep(plan)
                }
            } catch {
                phase = .failed(plan, error as? WorkspaceGit.Failure ?? WorkspaceGit.Failure(error.localizedDescription))
            }
            work = nil
        }
    }

    /// Still stopped: the files now left; ended or put back: the push read again.
    private func afterRebaseStep(_ plan: WorkspaceGit.PushPlan) async {
        if let rebase = await WorkspaceGit.status(cwd: cwd)?.rebase {
            phase = .stopped(plan, rebase)
        } else {
            await load()
        }
    }

    /// Folds the check's fixes into the last commit, then reads the push again: an amended
    /// commit already on origin turns it into a force push, which still waits for the button.
    private func amend(_ plan: WorkspaceGit.PushPlan) {
        checkFixedFiles = false
        phase = .amending(plan)
        startedAt = Date()
        work = Task {
            do {
                try await WorkspaceGit.amendTrackedChanges(cwd: cwd)
                work = nil
                await load()
                return
            } catch where Task.isCancelled {
                // Stopped with 取消: read the branch again in a task that is not cancelled.
                Task { await load() }
            } catch {
                phase = .failed(plan, error as? WorkspaceGit.Failure ?? WorkspaceGit.Failure(error.localizedDescription))
            }
            work = nil
        }
    }
}

/// 推送前检查 for the workspace's repository: one command, run in its top folder before
/// AgentBell pushes. Empty for none.
struct ProjectCheckSheet: View {
    let cwd: String
    let close: () -> Void

    @ViewState private var status: WorkspaceGit.Status?
    /// The repository has been read, or failed to be.
    @ViewState private var loaded = false
    @ViewState private var command = ""

    var body: some View {
        GitSheetFrame {
            GitSheetHeading(title: "推送前检查", detail: status?.root ?? cwd)
            Text("在 \(AppBrand.displayName) 里推送、强制推送或提交 MR 之前，先在仓库根目录用登录 shell 运行这条命令，失败就不推送、不提交。检查只对已提交的内容负责：工作区有未提交的改动，或者检查自动改了文件，都算失败。一般填流水线第一步的格式检查。留空表示不检查。"
                 + "$BASE_SHA 是当前分支和 origin 默认分支的分叉点，和 GitLab CI 脚本里常用的一样。同一个仓库的 worktree 共用这条设置。")
                .font(.rowDetail)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("命令", text: $command, prompt: Text("比如 make lint"), axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .font(.toolCode)
                .lineLimit(1...4)
            if let root = status?.root, let suggestion = WorkspaceGit.suggestedCheck(root: root), suggestion != command {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("按仓库里的配置建议：").font(.rowDetail).foregroundStyle(.secondary)
                    Text(suggestion).font(.toolCode).textSelection(.enabled)
                    Spacer(minLength: 8)
                    Button("用这条") { command = suggestion }.controlSize(.small)
                }
            }
            if loaded && status == nil {
                InlineError("读不到这个目录的 Git 仓库，没法保存。")
            }
        } buttons: {
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button("取消", action: close).keyboardShortcut(.cancelAction)
                Button {
                    if let key = status?.repositoryKey { ProjectChecks.set(command, for: key) }
                    close()
                } label: {
                    HStack(spacing: 6) {
                        Text("保存")
                        KeyCap(keys: "⌘↩")
                    }
                }
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.borderedProminent)
                .disabled(status == nil)
                .help(status != nil ? "保存（⌘↩）" : loaded ? "读不到 Git 仓库，没法保存" : "正在读取仓库…")
            }
        }
        .task {
            status = await WorkspaceGit.status(cwd: cwd)
            command = status.flatMap { ProjectChecks.command(for: $0.repositoryKey) } ?? ""
            loaded = true
        }
    }
}

// MARK: - Pieces

/// The tallest a sheet may be: what the window it hangs from leaves, so its buttons stay
/// in sight in the 520-pt menu bar panel while a large window gives the form room.
enum SheetHeight {
    /// Until the window is known: fits the menu bar panel with room for its arrow.
    static let fallback: CGFloat = 480
    /// Beyond this a sheet reads as a page, not a dialog.
    static let ceiling: CGFloat = 720
    static let floor: CGFloat = 320

    static func limit(parent: CGFloat?) -> CGFloat {
        guard let parent else { return fallback }
        return min(ceiling, max(floor, parent - 40))
    }

    /// The width a sheet may take: its own, narrowed to stay inside the 400-pt menu bar
    /// panel it hangs from.
    static func width(_ ideal: CGFloat, parent: CGFloat?) -> CGFloat {
        guard let parent else { return ideal }
        return min(ideal, max(floor, parent - 24))
    }
}

/// Reports the size of the window the sheet it sits in hangs from; nil until the sheet
/// is attached, or when it is not a sheet.
struct SheetParentSize: NSViewRepresentable {
    let onChange: (CGSize?) -> Void

    func makeNSView(context: Context) -> Probe { Probe(onChange: onChange) }
    func updateNSView(_ view: Probe, context: Context) {}

    final class Probe: NSView {
        let onChange: (CGSize?) -> Void

        init(onChange: @escaping (CGSize?) -> Void) {
            self.onChange = onChange
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // The sheet window is attached to its parent just after its views move in.
            DispatchQueue.main.async { [weak self] in
                self?.onChange(self?.window?.sheetParent?.frame.size)
            }
        }
    }
}

/// A Git sheet: its body scrolls once taller than the sheet may be, with the buttons
/// under it, always in sight. As tall as the body otherwise.
private struct GitSheetFrame<Content: View, Buttons: View>: View {
    @ViewBuilder let content: Content
    @ViewBuilder let buttons: Buttons

    @ViewState private var contentHeight: CGFloat = 0
    @ViewState private var parentSize: CGSize?

    /// Room the buttons take under the body.
    private var buttonsHeight: CGFloat { 56 }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) { content }
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(contentHeight, SheetHeight.limit(parent: parentSize?.height) - buttonsHeight))
            Divider()
            buttons
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
        }
        .frame(width: SheetHeight.width(GitSheetHeading.width, parent: parentSize?.width))
        .background(SheetParentSize { parentSize = $0 })
    }
}

private struct GitSheetHeading: View {
    static let width: CGFloat = 440

    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.headline)
            Text((detail as NSString).abbreviatingWithTildeInPath)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.head)
        }
    }
}

/// Where the commit or push goes, in large monospaced text: the one thing to read first.
private struct DestinationBox: View {
    let lines: [(String, String)]

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
            ForEach(lines, id: \.0) { line in
                GridRow {
                    Text(line.0).font(.rowDetail).foregroundStyle(.secondary)
                    Text(line.1)
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .textSelection(.enabled)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(BellLayout.insetFill, in: RoundedRectangle(cornerRadius: BellLayout.controlRadius, style: .continuous))
    }
}

private struct CommitList: View {
    let title: String
    let commits: [WorkspaceGit.Commit]
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.rowDetail.weight(.medium)).foregroundStyle(color)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(commits) { commit in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(commit.hash).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                            Text(commit.subject).font(.system(size: 12)).lineLimit(1)
                            Spacer(minLength: 4)
                            Text(commit.author).font(.rowMeta).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
            }
            .frame(maxHeight: 100)
        }
    }
}

private struct Note: View {
    let text: String
    let color: Color

    init(_ text: String, color: Color) {
        self.text = text
        self.color = color
    }

    var body: some View {
        Text(text)
            .font(.rowDetail)
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct CommandText: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.toolCode)
            .foregroundStyle(.secondary)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// What failed, the command's output to read or copy, and the way back to the session
/// that can fix it.
private struct FailureView: View {
    let failure: WorkspaceGit.Failure
    let live: Session?
    let actions: TaskActions
    let hint: String?
    private static let end = "end"

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Note(failure.message, color: .bellRed)
            ToolSetupHint(message: failure.message + "\n" + failure.output)
            if !failure.output.isEmpty {
                // Above the output, so the sheet's height never pushes them out of sight.
                HStack(spacing: 8) {
                    if let hint { Note(hint, color: .secondary) }
                    Spacer(minLength: 8)
                    CopyOutputButton(output: failure.output)
                    if let live {
                        Button("回到终端") { actions.activate(live) }
                    }
                }
                .controlSize(.small)
                // Opens at the end: the error is usually the last thing a command prints.
                ScrollViewReader { reader in
                    ScrollView {
                        Text(failure.output)
                            .font(.toolCode)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Color.clear.frame(height: 0).id(Self.end)
                    }
                    .onAppear { reader.scrollTo(Self.end, anchor: .bottom) }
                    .onChange(of: failure) { reader.scrollTo(Self.end, anchor: .bottom) }
                }
                .frame(maxHeight: 160)
                .padding(8)
                .background(BellLayout.insetFill,
                            in: RoundedRectangle(cornerRadius: BellLayout.controlRadius, style: .continuous))
            }
        }
    }
}

/// 复制输出, answering 已复制 with a tick for a moment after the click.
struct CopyOutputButton: View {
    let output: String

    @ViewState private var copied = false

    var body: some View {
        Button(copied ? "已复制" : "复制输出", systemImage: copied ? "checkmark" : "doc.on.doc") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(output, forType: .string)
            copied = true
        }
        .task(id: copied) {
            guard copied else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            copied = false
        }
    }
}

/// 取消 and the sheet's action. While a step runs, how long it has taken, and 取消 stops
/// it when it still can be stopped; otherwise 取消 closes the sheet.
private struct GitSheetButtons<Primary: View>: View {
    let running: Bool
    let runningText: String
    /// When the running step began.
    var since: Date? = nil
    let close: () -> Void
    /// Stops the running step; nil when it can no longer be stopped, such as a push sent.
    var cancel: (() -> Void)? = nil
    @ViewBuilder let primary: Primary

    var body: some View {
        HStack(spacing: 8) {
            if running {
                ProgressView().controlSize(.small)
                Text(runningText).font(.rowDetail).foregroundStyle(.secondary)
                if let since {
                    Text(since, style: .timer).font(.rowTime).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            Button("取消") { if running { cancel?() } else { close() } }
                .keyboardShortcut(.cancelAction)
                .disabled(running && cancel == nil)
                .help(running ? (cancel == nil ? "推送已经发出，等它完成" : "停止，不再继续") : "")
            primary
        }
    }
}
