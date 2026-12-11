import BellCore
import BellUI
import SwiftUI

/// Under a workspace in a task: where its branch stands against origin, with 提交…,
/// 推送… (强制推送… once the branches have split) and 拉取 when only origin moved on, a
/// rebase stopped on clashes with the ways on, and a hint when the repository has a
/// pre-commit config but no hook installed. Read from git every few seconds, so what is
/// done in a terminal shows here too.
struct WorkspaceGitBar: View {
    let cwd: String
    let live: Session?
    let actions: TaskActions
    /// Hands a rebase stopped here to Claude.
    let handOff: () -> Void

    private enum GitSheet: String, Identifiable {
        case commit, push
        var id: String { rawValue }
    }

    @ViewState private var status: WorkspaceGit.Status?
    /// Read at least once: nil after that means git could not be read.
    @ViewState private var checked = false
    @ViewState private var sheet: GitSheet?
    @ViewState private var installing = false
    @ViewState private var installError: String?
    @ViewState private var pulling = false
    @ViewState private var pullError: WorkspaceGit.Failure?

    var body: some View {
        Group {
            if let status, let rebase = status.rebase {
                RebaseStoppedView(cwd: cwd, rebase: rebase, handOff: handOff) { await refresh() }
            } else if let status, status.branch != nil {
                VStack(alignment: .leading, spacing: 8) {
                    syncLine(status)
                    if let pullError { pullFailure(pullError) }
                    if status.preCommitHookMissing { hookHint(status) }
                }
            } else if checked {
                // As the focus card says it, so the two never disagree.
                Label(status == nil ? "无法读取分支状态，请在终端确认提交和推送情况" : "当前不在任何分支上",
                      systemImage: "questionmark.circle")
                    .labelStyle(TightLabelStyle())
                    .font(.rowDetail)
                    .foregroundStyle(.secondary)
            }
        }
        .task(id: cwd) {
            while !Task.isCancelled {
                await refresh()
                try? await Task.sleep(for: .seconds(10))
            }
        }
        .sheet(item: $sheet, onDismiss: { Task { await refresh() } }) { sheet in
            if let status {
                switch sheet {
                case .commit:
                    CommitSheet(status: status, live: live, actions: actions) { self.sheet = nil }
                case .push:
                    PushSheet(cwd: cwd, live: live, actions: actions, handOff: handOff) { self.sheet = nil }
                }
            }
        }
    }

    private func refresh() async {
        let fresh = await WorkspaceGit.status(cwd: cwd)
        // A read that fails while a sheet is open keeps the last one, or the sheet,
        // drawn from it, would go blank.
        if fresh != nil || sheet == nil { status = fresh }
        checked = true
    }

    // MARK: - Sync

    private func syncLine(_ status: WorkspaceGit.Status) -> some View {
        let (text, symbol, color) = describe(status)
        return HStack(alignment: .center, spacing: 8) {
            Label(text, systemImage: symbol)
                .labelStyle(TightLabelStyle())
                .font(.rowDetail)
                .foregroundStyle(color)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if status.changes > 0 {
                button("提交…", symbol: "checkmark.circle") { sheet = .commit }
                    .help("把 \(status.changes) 个改动提交到本地的 \(status.branch ?? "")")
            }
            switch status.sync {
            case .notOnRemote, .ahead:
                button("推送…", symbol: "arrow.up") { sheet = .push }
                    .help("推送到 origin/\(status.branch ?? "")，推送前会先确认")
            case .behind:
                if pulling {
                    ProgressView().controlSize(.small)
                } else {
                    button("拉取", symbol: "arrow.down") { pull() }
                        .help("把 origin/\(status.branch ?? "") 的新提交拉到本地（只快进，不产生合并提交）")
                }
            case .diverged where !status.isProtected:
                button("强制推送…", symbol: "exclamationmark.triangle") { sheet = .push }
                    .foregroundStyle(Color.bellRed)
                    .help("用本地的提交覆盖 origin/\(status.branch ?? "")，推送前会列出被覆盖的提交")
            default:
                EmptyView()
            }
        }
    }

    private func describe(_ status: WorkspaceGit.Status) -> (String, String, Color) {
        let branch = status.branch ?? ""
        let changes = status.changes > 0 ? " · \(status.changes) 个文件未提交" : ""
        switch status.sync {
        case .detached:
            return ("不在任何分支上" + changes, "questionmark.circle", .secondary)
        case .noOrigin:
            return ("仓库没有 origin" + changes, "icloud.slash", .secondary)
        case .notOnRemote:
            return ("还没推送到 origin" + changes, "arrow.up.circle", .amberText)
        case .synced:
            return ("和 origin/\(branch) 一致" + changes, "checkmark.circle", .secondary)
        case .ahead(let count):
            return ("有 \(count) 个提交没推送" + changes, "arrow.up.circle", .amberText)
        case .behind(let count):
            return ("origin/\(branch) 有 \(count) 个新提交" + changes, "arrow.down.circle", .secondary)
        case .diverged(let ahead, let behind):
            let tail = status.isProtected ? "，长期分支请在终端处理" : ""
            return ("和 origin 已分叉：本地多 \(ahead) 个，origin 多 \(behind) 个\(tail)" + changes,
                    "arrow.triangle.branch", .amberText)
        }
    }

    private func pull() {
        pulling = true
        pullError = nil
        Task {
            do {
                try await WorkspaceGit.fastForward(cwd: cwd)
            } catch {
                pullError = error as? WorkspaceGit.Failure ?? WorkspaceGit.Failure(error.localizedDescription)
            }
            pulling = false
            await refresh()
        }
    }

    private func pullFailure(_ failure: WorkspaceGit.Failure) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(failure.message).foregroundStyle(Color.bellRed)
            if !failure.output.isEmpty {
                Text(failure.output).font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary).lineLimit(6)
            }
        }
        .font(.rowMeta)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - pre-commit

    private func hookHint(_ status: WorkspaceGit.Status) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 8) {
                Label("仓库配了 pre-commit，本机没装提交钩子，提交时不会检查格式", systemImage: "exclamationmark.circle")
                    .labelStyle(TightLabelStyle())
                    .font(.rowDetail)
                    .foregroundStyle(Color.amberText)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if installing {
                    ProgressView().controlSize(.small)
                } else {
                    button("安装钩子", symbol: "arrow.down.circle") { install(status.root) }
                        .help("在仓库里运行 pre-commit install，之后每次提交都会先跑检查")
                }
            }
            if let installError {
                Text(installError)
                    .font(.rowMeta)
                    .foregroundStyle(Color.bellRed)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
    }

    private func install(_ root: String) {
        installing = true
        installError = nil
        Task {
            do {
                try await WorkspaceGit.installPreCommitHook(root: root)
            } catch let failure as WorkspaceGit.Failure {
                installError = ([failure.message, failure.output].filter { !$0.isEmpty }).joined(separator: "\n")
            } catch {
                installError = error.localizedDescription
            }
            installing = false
            await refresh()
        }
    }

    private func button(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.rowDetail)
                .padding(.horizontal, 8)
                .frame(height: BellLayout.inlineControlSize)
        }
        .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
        .fixedSize()
    }
}
