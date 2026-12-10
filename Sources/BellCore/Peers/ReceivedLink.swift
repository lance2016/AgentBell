import Foundation

/// Links in what colleagues send (reports, chat, an MR address in a header) open only
/// on the web: a `file://`, `smb://` or app scheme would reach this Mac from someone
/// else's text.
public enum ReceivedLink {
    public static func opens(_ url: URL) -> Bool {
        ["http", "https"].contains(url.scheme?.lowercased())
    }
}
