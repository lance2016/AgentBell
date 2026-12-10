import AppKit
import SwiftUI

/// The error of a tool page's store, with the way out when its file is unreadable:
/// see the file, or back it up and start empty.
public struct StoreProblemRow: View {
    let message: String
    let file: URL
    let unreadable: Bool
    let reset: () -> Void

    @ViewState private var confirmingReset = false

    public init(message: String, file: URL, unreadable: Bool, reset: @escaping () -> Void) {
        self.message = message
        self.file = file
        self.unreadable = unreadable
        self.reset = reset
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            InlineError(message)
            if unreadable {
                HStack(spacing: 8) {
                    Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                    Button("备份后重置…") { confirmingReset = true }
                }
                .controlSize(.small)
            }
        }
        .confirmationDialog("备份后重新开始？", isPresented: $confirmingReset) {
            Button("备份并重置", role: .destructive, action: reset)
        } message: {
            Text("读不了的文件会改名留在原处，之后从空列表开始，可以再导入。")
        }
    }
}
