import BellCore
import BellUI
import SwiftUI

/// A rebase git stopped on clashing changes: the files, and the three ways on. Claude
/// resolves them, or the user does and goes on, or the branch is put back as it was.
/// Read from git, so it shows wherever the branch does and survives a closed sheet.
struct RebaseStoppedView: View {
    let cwd: String
    let rebase: WorkspaceGit.Rebase
    /// Hands the clash to Claude: the session working here, else a new one.
    let handOff: () -> Void
    /// The rebase went on, ended or was put back: read the branch again.
    let changed: () async -> Void

    @ViewState private var running: String?
    @ViewState private var failure: WorkspaceGit.Failure?
    @ViewState private var confirmingAbort = false

    private static let shownFiles = 5

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: "arrow.triangle.branch")
                .labelStyle(TightLabelStyle())
                .font(.rowDetail)
                .foregroundStyle(Color.amberText)
                .fixedSize(horizontal: false, vertical: true)
            if !rebase.conflicts.isEmpty { files }
            FlowLayout(spacing: 8) {
                Button(action: handOff) { label("交给 Claude 解决", symbol: "text.bubble") }
                    .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius, filled: true))
                    .help("交给在这个目录工作的 Claude 会话；没有的话在这里新开一个会话")
                Button { step("正在继续变基…") { _ = try await WorkspaceGit.continueRebase(cwd: cwd) } } label: {
                    label("已解决，继续", symbol: "arrow.right")
                }
                .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
                .help("暂存解决好的文件，接着变基剩下的提交")
                Button { confirmingAbort = true } label: {
                    label("放弃变基", symbol: "arrow.uturn.backward")
                }
                .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
                .help("分支回到变基前的样子，冲突里已经改的内容不保留")
            }
            .disabled(running != nil)
            if let running {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(running).font(.rowMeta).foregroundStyle(.secondary)
                }
            }
            if let failure { failureText(failure) }
        }
        .confirmationDialog("放弃这次变基？", isPresented: $confirmingAbort) {
            Button("放弃变基", role: .destructive) {
                step("正在放弃变基…") { try await WorkspaceGit.abortRebase(cwd: cwd) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("分支回到变基前的样子。冲突文件里已经改的内容不保留。")
        }
    }

    private var title: String {
        let branch = rebase.branch.map { " \($0) " } ?? ""
        return rebase.conflicts.isEmpty
            ? "变基\(branch)停在一半"
            : "变基\(branch)停在冲突上，\(rebase.conflicts.count) 个文件要合"
    }

    private var files: some View {
        let shown = rebase.conflicts.prefix(Self.shownFiles)
        let more = rebase.conflicts.count - shown.count
        return VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(shown), id: \.self) { path in
                Text(path).lineLimit(1).truncationMode(.middle)
            }
            if more > 0 { Text("还有 \(more) 个") }
        }
        .font(.system(size: 12, design: .monospaced))
        .foregroundStyle(.secondary)
        .textSelection(.enabled)
    }

    private func failureText(_ failure: WorkspaceGit.Failure) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(failure.message).foregroundStyle(Color.bellRed)
            if !failure.output.isEmpty {
                Text(failure.output).font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary).lineLimit(8)
            }
        }
        .font(.rowMeta)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func step(_ text: String, _ work: @escaping () async throws -> Void) {
        running = text
        failure = nil
        Task {
            do {
                try await work()
            } catch {
                failure = error as? WorkspaceGit.Failure ?? WorkspaceGit.Failure(error.localizedDescription)
            }
            running = nil
            await changed()
        }
    }

    private func label(_ title: String, symbol: String) -> some View {
        Label(title, systemImage: symbol)
            .font(.rowDetail)
            .padding(.horizontal, 8)
            .frame(height: BellLayout.inlineControlSize)
    }
}
