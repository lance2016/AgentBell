import SwiftUI

/// Liquid Glass for the workspace window, on macOS 26 and later: the sidebar is a system
/// sidebar floating over the window, and the header's controls are glass over the list,
/// which scrolls under them. Settings › 外观 turns it off; older systems keep the flat look.
/// The menu bar popover keeps its own material either way.
enum PanelGlass {
    static let key = "panel.liquidGlass"

    static var isSupported: Bool {
        if #available(macOS 26, *) { return true }
        return false
    }

    static var isOn: Bool {
        isSupported && (UserDefaults.standard.object(forKey: key) as? Bool ?? true)
    }
}

/// What one `PanelView` draws: the whole panel, or one column of the window's split view.
enum PanelPart {
    case whole
    case sidebar
    case content
}

/// Told by the window's split view to both columns: whether the sidebar is folded to its
/// icons, and whether it may open (a narrow window keeps it folded).
@MainActor @Observable
final class SplitSidebarState {
    var compact = false
    var canToggle = true
}
