import BellCore
import BellSupport
import BellUI
import SwiftUI

/// The terminal commands that set up the tool a failure says is missing or logged out,
/// with a copy button. Nothing when the message is about no such tool.
struct ToolSetupHint: View {
    let message: String
    @State private var installed = false

    var body: some View {
        if let tool = CommandLineTool.needed(by: message) {
            let commands = tool.setupCommands(installed: installed)
            VStack(alignment: .leading, spacing: 6) {
                Text("在终端里运行，完成后重试").font(.rowDetail).foregroundStyle(.secondary)
                HStack(alignment: .top, spacing: 8) {
                    Text(commands)
                        .font(.toolCode)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    CopyReportButton(report: commands, compact: true, prefixed: false)
                }
                .padding(10)
                .background(BellLayout.insetFill,
                            in: RoundedRectangle(cornerRadius: BellLayout.controlRadius, style: .continuous))
                if tool == .preCommit {
                    Text("终端里能用、这里找不到，多半是它只装在项目的 .venv 里，worktree 没有这个目录")
                        .font(.rowDetail).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .multilineTextAlignment(.leading)
            .task(id: tool) { installed = await tool.locate() != nil }
        }
    }
}
