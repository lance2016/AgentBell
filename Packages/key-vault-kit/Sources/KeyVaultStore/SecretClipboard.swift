import AppKit

/// Copies a key so clipboard managers skip it, and clears it after a while unless
/// something else was copied since.
@MainActor
public enum SecretClipboard {
    /// The marker clipboard managers honour (nspasteboard.org).
    static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")

    public static func copy(_ text: String, clearAfter seconds: TimeInterval = 60) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(text, forType: .string)
        board.setString("", forType: concealedType)
        let copied = board.changeCount
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            if board.changeCount == copied { board.clearContents() }
        }
    }
}
