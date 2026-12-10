import SwiftUI

// Liquid Glass on macOS 26 and later, and the flat look before it: each helper draws glass
// only when asked and when the system has it.

private enum GlassChromeKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Set on the floating header: its controls are glass instead of a grey fill.
    public var glassChrome: Bool {
        get { self[GlassChromeKey.self] }
        set { self[GlassChromeKey.self] = newValue }
    }
}

extension View {
    /// Interactive glass in the control's own shape, where glass is on.
    @ViewBuilder
    public func controlGlass(_ on: Bool, in shape: some Shape) -> some View {
        if on, #available(macOS 26, *) {
            glassEffect(.regular.interactive(), in: shape)
        } else {
            self
        }
    }

    /// The header floats over the pane: the list scrolls under it and the system softens
    /// the edge, where glass is on; otherwise it stacks above the pane.
    @ViewBuilder
    public func floatingHeader(_ on: Bool, @ViewBuilder _ header: () -> some View) -> some View {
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
    public func glassGroup(_ on: Bool, spacing: CGFloat = 8) -> some View {
        if on, #available(macOS 26, *) {
            GlassEffectContainer(spacing: spacing) { self }
        } else {
            self
        }
    }
}
