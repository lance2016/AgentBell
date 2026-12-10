import BellUI
import Foundation

/// How the panel lays sessions out; chosen in Settings › 通用.
enum PanelStyle: String, CaseIterable, Identifiable {
    /// One column, grouped by project: best with a few sessions.
    case list
    /// Projects on the left, the picked project's sessions on the right: best with many.
    case sidebar

    static let key = "panel.style"
    /// Until the user picks one: the sidebar, which keeps every page one click away.
    static let defaultStyle = PanelStyle.sidebar

    var id: String { rawValue }

    var title: String {
        switch self {
        case .list: return "列表"
        case .sidebar: return "侧栏"
        }
    }

    static var current: PanelStyle {
        UserDefaults.standard.string(forKey: key).flatMap(PanelStyle.init(rawValue:)) ?? defaultStyle
    }
}

extension BellLayout {
    /// The sidebar needs room for its project column; the list reads best narrow.
    static func width(for style: PanelStyle) -> CGFloat {
        style == .sidebar ? 600 : 400
    }
}
