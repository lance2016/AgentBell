import BellCore
import BellUI
import SwiftUI

/// 分支和推送前检查 in the MR form, run as soon as it opens: whether the branch holds the
/// latest of the target (else 变基 rebases it here, then a branch already pushed is force
/// pushed once confirmed), and the repository's 推送前检查, the format or lint step its
/// pipeline starts with. Set per repository and optional: with none it is skipped.
/// `passed` turns true only once both are through.
struct MergeRequestChecks: View {
    let directory: String
    let branch: String
    let target: String
    @Binding var passed: Bool
    /// A rebase step under way or waiting on a click, so the form is not closed on it unseen.
    @Binding var hold: Hold?
    /// Hands a rebase stopped on clashes to Claude.
    let handOff: () -> Void
    /// The branch has new commits: the form's own check is read again.
    let branchMoved: () -> Void

    private enum Base: Equatable {
        case checking
        case done(MergeRequestPublisher.BaseState)
        case failed(String)
    }

    private enum Format: Equatable {
        case loading
        /// No 推送前检查 set for the repository.
        case none
        case running(String)
        case passed(String)
        case failed(String, output: String)
    }

    @ViewState private var base: Base = .checking
    @ViewState private var format: Format = .loading
    @ViewState private var baseRun = 0
    @ViewState private var formatRun = 0
    @ViewState private var settingCheck = false
    @ViewState private var rebase: RebaseStep?

    /// Bringing the branch up to the target, once 变基 is clicked.
    private enum RebaseStep {
        case running(String)
        case stopped(WorkspaceGit.Rebase)
        /// Rebased a branch already on origin: the push that replaces it waits for a click.
        case forcePush(WorkspaceGit.PushPlan)
        case failed(WorkspaceGit.Failure)
    }

    /// What closing the form would walk away from.
    enum Hold: Equatable {
        /// git is running: closing waits for it.
        case running
        /// Stopped on clashes or waiting for the force push: closing asks first, saying where
        /// it carries on.
        case waiting(String)
    }

    private var currentHold: Hold? {
        switch rebase {
        case nil, .failed: nil
        case .running: .running
        case .stopped: .waiting("变基停在冲突上。关掉之后，到任务「会话」页这个工作区下面继续或放弃变基。")
        case .forcePush: .waiting("变基后还没强制推送，origin 上还是旧的提交。关掉之后，到任务「会话」页这个工作区下面强制推送。")
        }
    }

    /// Typing in 合并到 settles before origin is asked.
    private static let typingPause: Duration = .milliseconds(600)

    private var trimmedTarget: String { target.trimmingCharacters(in: .whitespaces) }

    private var allPassed: Bool {
        // A rebase under way, or a force push still waiting, is not through yet.
        guard base == .done(.upToDate), rebase == nil else { return false }
        switch format {
        case .none, .passed: return true
        default: return false
        }
    }

    var body: some View {
        Section {
            baseRow
            formatRow
        } header: {
            Text("分支和推送前检查")
        } footer: {
            Text("两项都通过才能提交。推送前检查按仓库设置，不设置就跳过。")
        }
        .onChange(of: allPassed, initial: true) { _, now in passed = now }
        .onChange(of: currentHold, initial: true) { _, now in hold = now }
        .task(id: "\(trimmedTarget)\n\(baseRun)") { await checkBase() }
        .task(id: formatRun) { await runFormat() }
        .sheet(isPresented: $settingCheck, onDismiss: { formatRun += 1 }) {
            ProjectCheckSheet(cwd: directory) { settingCheck = false }
        }
    }

    // MARK: - Rows

    @ViewBuilder private var baseRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                switch base {
                case .checking:
                    ProgressView().controlSize(.mini)
                    Text("正在拉取 origin/\(trimmedTarget)…").foregroundStyle(.secondary)
                case .done(.upToDate):
                    mark(passed: true)
                    Text("已包含 origin/\(trimmedTarget) 的最新提交，不需要变基")
                case .done(.behind(let count)):
                    mark(passed: false)
                    Text("\(branch) 落后 origin/\(trimmedTarget) \(count) 个提交，先变基再提交")
                case .failed(let message):
                    mark(passed: false)
                    Text(message).foregroundStyle(Color.bellRed)
                }
                Spacer(minLength: 8)
                if base != .checking, rebase == nil {
                    Button("重新检查") { baseRun += 1 }.controlSize(.small)
                }
            }
            if case .done(.behind) = base { rebaseRow }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var rebaseRow: some View {
        switch rebase {
        case nil:
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("把 \(branch) 的提交接到 origin/\(trimmedTarget) 后面")
                    .font(.rowDetail)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("变基到 origin/\(trimmedTarget)") { startRebase() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
        case .running(let text):
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(text).font(.rowDetail).foregroundStyle(.secondary)
            }
        case .stopped(let stopped):
            RebaseStoppedView(cwd: directory, rebase: stopped, handOff: handOff) { await afterRebase() }
        case .forcePush(let plan):
            VStack(alignment: .leading, spacing: 6) {
                Text("变基改写了已推送的提交。强制推送 origin/\(plan.branch) 后才能提 MR，"
                     + "只替换你自己推过的 \(plan.overwritten.count) 个旧提交；这期间有人推了新提交的话会失败，不会覆盖。")
                    .font(.rowDetail)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button("强制推送") { forcePush(plan) }
                        .buttonStyle(.borderedProminent)
                        .tint(Color.bellRed)
                    Button("先不推") { rebase = nil; branchMoved() }
                        .help("分支留在本地变基后的样子，之后在工作区里推送")
                }
                .controlSize(.small)
            }
        case .failed(let failure):
            VStack(alignment: .leading, spacing: 6) {
                Text(failure.message).font(.rowDetail).foregroundStyle(Color.bellRed)
                if !failure.output.isEmpty { failureOutput(failure.output) }
                Button("重新检查") { rebase = nil; branchMoved() }.controlSize(.small)
            }
        }
    }

    @ViewBuilder private var formatRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                switch format {
                case .loading:
                    ProgressView().controlSize(.mini)
                    Text("正在读取推送前检查设置…").foregroundStyle(.secondary)
                case .none:
                    Image(systemName: "minus.circle").foregroundStyle(.secondary)
                    Text("推送前检查：这个仓库没有设置，跳过").foregroundStyle(.secondary)
                case .running:
                    ProgressView().controlSize(.mini)
                    Text("正在运行推送前检查…").foregroundStyle(.secondary)
                case .passed:
                    mark(passed: true)
                    Text("推送前检查通过")
                case .failed:
                    mark(passed: false)
                    Text("推送前检查没通过").foregroundStyle(Color.bellRed)
                }
                Spacer(minLength: 8)
                formatButtons
            }
            switch format {
            case .running(let command), .passed(let command):
                commandLine(command)
            case .failed(let command, let output):
                if !command.isEmpty { commandLine(command) }
                failureOutput(output)
            default:
                EmptyView()
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var formatButtons: some View {
        switch format {
        case .loading, .running:
            EmptyView()
        case .none:
            Button("设置…") { settingCheck = true }.controlSize(.small)
        case .passed, .failed:
            HStack(spacing: 6) {
                Button("修改…") { settingCheck = true }
                Button("重新运行") { formatRun += 1 }
            }
            .controlSize(.small)
        }
    }

    private func mark(passed: Bool) -> some View {
        Image(systemName: passed ? "checkmark.circle.fill" : "xmark.circle.fill")
            .foregroundStyle(passed ? Color.greenLamp : Color.bellRed)
            .accessibilityLabel(passed ? "通过" : "没通过")
    }

    private func commandLine(_ text: String) -> some View {
        Text(text)
            .font(.toolCode)
            .foregroundStyle(.secondary)
            .lineLimit(2)
            .truncationMode(.middle)
            .textSelection(.enabled)
    }

    private func failureOutput(_ output: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ScrollView {
                Text(output)
                    .font(.toolCode)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 120)
            .padding(6)
            .background(BellLayout.insetFill,
                        in: RoundedRectangle(cornerRadius: BellLayout.controlRadius, style: .continuous))
            CopyOutputButton(output: output)
                .controlSize(.small)
        }
    }

    // MARK: - Running

    private func checkBase() async {
        base = .checking
        let target = trimmedTarget
        guard !target.isEmpty else {
            base = .failed("先填写要合并到的分支。")
            return
        }
        do {
            try await Task.sleep(for: Self.typingPause)
            let state = try await MergeRequestPublisher.baseState(directory: URL(fileURLWithPath: directory), target: target)
            guard !Task.isCancelled else { return }
            base = .done(state)
        } catch where Task.isCancelled {
            // Superseded by a newer target or closed.
        } catch {
            base = .failed(error.localizedDescription)
        }
    }

    private func startRebase() {
        let onto = trimmedTarget
        rebase = .running("正在变基到 origin/\(onto)…")
        Task {
            do {
                if case .stopped(let files) = try await WorkspaceGit.rebase(cwd: directory, onto: onto) {
                    rebase = .stopped(WorkspaceGit.Rebase(branch: branch, conflicts: files))
                    return
                }
                await afterRebase()
            } catch {
                rebase = .failed(error as? WorkspaceGit.Failure ?? WorkspaceGit.Failure(error.localizedDescription))
            }
        }
    }

    /// Still stopped: the files now left. Put back: nothing changed, the form reads again.
    /// Done on a branch origin already has: the force push waits; otherwise the form reads
    /// the new commits.
    private func afterRebase() async {
        guard let status = await WorkspaceGit.status(cwd: directory) else {
            rebase = .failed(WorkspaceGit.Failure("读取分支状态失败。"))
            return
        }
        if let stopped = status.rebase {
            rebase = .stopped(stopped)
            return
        }
        guard case .diverged = status.sync else {
            rebase = nil
            branchMoved()
            return
        }
        rebase = .running("正在读取 origin/\(branch)…")
        do {
            let plan = try await WorkspaceGit.preparePush(cwd: directory)
            if let refusal = plan.refusal { throw WorkspaceGit.Failure(refusal) }
            rebase = .forcePush(plan)
        } catch {
            rebase = .failed(error as? WorkspaceGit.Failure ?? WorkspaceGit.Failure(error.localizedDescription))
        }
    }

    private func forcePush(_ plan: WorkspaceGit.PushPlan) {
        rebase = .running("正在强制推送 origin/\(plan.branch)…")
        Task {
            do {
                try await WorkspaceGit.push(plan)
                rebase = nil
                branchMoved()
            } catch {
                rebase = .failed(error as? WorkspaceGit.Failure ?? WorkspaceGit.Failure(error.localizedDescription))
            }
        }
    }

    private func runFormat() async {
        format = .loading
        guard let status = await WorkspaceGit.status(cwd: directory), !Task.isCancelled else {
            if !Task.isCancelled { format = .failed("", output: "读取工作区状态失败。") }
            return
        }
        guard let command = ProjectChecks.command(for: status.repositoryKey) else {
            format = .none
            return
        }
        format = .running(command)
        do {
            let result = try await WorkspaceGit.runCheck(command, status: status)
            guard !Task.isCancelled else { return }
            format = result.passed ? .passed(command) : .failed(command, output: result.output)
        } catch where Task.isCancelled {
            // Closed while it ran.
        } catch {
            format = .failed(command, output: error.localizedDescription)
        }
    }
}
