import AppKit
import BellCore
import SwiftUI

/// 提交前检查 in the MR form, run as soon as it opens: whether the branch holds the
/// latest of the target (else it is rebased first), and the repository's 推送前检查, the
/// format or lint step its pipeline starts with. Set per repository and optional: with
/// none it is skipped. `passed` turns true only once both are through.
struct MergeRequestChecks: View {
    let directory: String
    let branch: String
    let target: String
    @Binding var passed: Bool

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

    /// Typing in 合并到 settles before origin is asked.
    private static let typingPause: Duration = .milliseconds(600)

    private var trimmedTarget: String { target.trimmingCharacters(in: .whitespaces) }

    private var allPassed: Bool {
        guard base == .done(.upToDate) else { return false }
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
            Text("提交前检查")
        } footer: {
            Text("两项都通过才能提交。格式检查用的是这个仓库的推送前检查，按仓库设置，不设置就跳过。")
        }
        .onChange(of: allPassed, initial: true) { _, now in passed = now }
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
                    Text("已包含 origin/\(trimmedTarget) 的最新提交，不需要 rebase")
                case .done(.behind(let count)):
                    mark(passed: false)
                    Text("\(branch) 落后 origin/\(trimmedTarget) \(count) 个提交，先 rebase 再提交")
                case .failed(let message):
                    mark(passed: false)
                    Text(message).foregroundStyle(Color.bellRed)
                }
                Spacer(minLength: 8)
                if base != .checking {
                    Button("重新检查") { baseRun += 1 }.controlSize(.small)
                }
            }
            if case .done(.behind) = base {
                Text(MergeRequestPublisher.rebaseCommand(target: trimmedTarget))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                Text("在工作区终端里执行，解决冲突后强制推送（推送时会提示），再回来重新检查。")
                    .font(.rowDetail)
                    .foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var formatRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                switch format {
                case .loading:
                    ProgressView().controlSize(.mini)
                    Text("正在读取格式检查设置…").foregroundStyle(.secondary)
                case .none:
                    Image(systemName: "minus.circle").foregroundStyle(.secondary)
                    Text("格式检查：这个仓库没有设置，跳过").foregroundStyle(.secondary)
                case .running:
                    ProgressView().controlSize(.mini)
                    Text("正在运行格式检查…").foregroundStyle(.secondary)
                case .passed:
                    mark(passed: true)
                    Text("格式检查通过")
                case .failed:
                    mark(passed: false)
                    Text("格式检查没通过").foregroundStyle(Color.bellRed)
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
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(.secondary)
            .lineLimit(2)
            .truncationMode(.middle)
            .textSelection(.enabled)
    }

    private func failureOutput(_ output: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ScrollView {
                Text(output)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 120)
            .padding(6)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
            Button("复制输出") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(output, forType: .string)
            }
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
