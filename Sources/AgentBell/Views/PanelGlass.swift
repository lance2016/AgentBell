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

private enum GlassChromeKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Set on the floating header: its controls are glass instead of a grey fill.
    var glassChrome: Bool {
        get { self[GlassChromeKey.self] }
        set { self[GlassChromeKey.self] = newValue }
    }
}

extension View {
    /// Interactive glass in the control's own shape, where glass is on.
    @ViewBuilder
    func controlGlass(_ on: Bool, in shape: some Shape) -> some View {
        if on, #available(macOS 26, *) {
            glassEffect(.regular.interactive(), in: shape)
        } else {
            self
        }
    }

    /// The header floats over the pane: the list scrolls under it and the system softens
    /// the edge, where glass is on; otherwise it stacks above the pane.
    @ViewBuilder
    func floatingHeader(_ on: Bool, @ViewBuilder _ header: () -> some View) -> some View {
        if on, #available(macOS 26, *) {
            safeAreaBar(edge: .top, spacing: 0, content: header)
                .scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            VStack(spacing: 0) {
                header()
                self
            }
        }
    }

    /// The controls of one bar as one group of glass, so neighbours blend as they near.
    @ViewBuilder
    func glassGroup(_ on: Bool, spacing: CGFloat = 8) -> some View {
        if on, #available(macOS 26, *) {
            GlassEffectContainer(spacing: spacing) { self }
        } else {
            self
        }
    }
}

/// The bar's one main action, in the accent: tinted glass in the floating header.
struct ProminentButton: ViewModifier {
    let glass: Bool

    func body(content: Content) -> some View {
        if glass, #available(macOS 26, *) {
            content.buttonStyle(.glassProminent)
        } else {
            content.buttonStyle(.borderedProminent)
        }
    }
}
