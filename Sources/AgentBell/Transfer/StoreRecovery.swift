import AppKit
import BellUI
import SwiftUI

/// A tool's saved file that no longer reads: kept beside it under a new name, so starting
/// over loses nothing the user could still recover by hand.
enum StoreBackup {
    /// Renames `file` to "<name> (unreadable <time>).<ext>" in the same folder.
    static func moveAside(_ file: URL, at date: Date = Date()) -> Bool {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let name = file.deletingPathExtension().lastPathComponent
        let backup = file.deletingLastPathComponent()
            .appendingPathComponent("\(name) (unreadable \(formatter.string(from: date)))")
            .appendingPathExtension(file.pathExtension)
        return (try? FileManager.default.moveItem(at: file, to: backup)) != nil
    }
}

/// The error of a tool page's store, with the way out when its file is unreadable:
/// see the file, or back it up and start empty.
struct StoreProblemRow: View {
    let message: String
    let file: URL
    let unreadable: Bool
    let reset: () -> Void

    @ViewState private var confirmingReset = false

    var body: some View {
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
