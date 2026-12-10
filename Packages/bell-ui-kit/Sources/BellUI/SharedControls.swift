import SwiftUI

// Controls that appear on many pages, drawn once so they look the same everywhere.

/// Every search field: a capsule, grey on a page and glass in the floating header, with
/// the focus ring around it.
public struct SearchFieldSurface: ViewModifier {
    let focused: Bool
    var glass: Bool

    public init(focused: Bool, glass: Bool = false) {
        self.focused = focused
        self.glass = glass
    }

    public func body(content: Content) -> some View {
        content
            .padding(.horizontal, 10)
            .frame(height: BellLayout.controlHeight)
            .background(glass ? .clear : BellLayout.controlFill, in: Capsule())
            .controlGlass(glass, in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(focused ? BellLayout.focusRing : .clear, lineWidth: BellLayout.focusRingWidth)
                    .allowsHitTesting(false)
            }
    }
}

/// The magnifying glass at the start of a search field.
public struct SearchFieldIcon: View {
    public init() {}

    public var body: some View {
        Image(systemName: "magnifyingglass")
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
    }
}

/// The ⓧ at the end of a search field with text in it.
public struct SearchClearButton: View {
    let action: () -> Void

    public init(action: @escaping () -> Void) {
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("清除搜索")
    }
}

/// The ··· menu of a row, card or header: one glyph, size and hover wherever it is.
public struct MoreMenu<Items: View>: View {
    let size: CGFloat
    let help: String
    let label: String
    let items: Items

    public init(size: CGFloat = BellLayout.inlineControlSize, help: String = "更多", label: String,
         @ViewBuilder items: () -> Items) {
        self.size = size
        self.help = help
        self.label = label
        self.items = items()
    }

    public var body: some View {
        Menu { items } label: {
            Image(systemName: "ellipsis")
                .frame(width: size, height: size)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
        .foregroundStyle(.secondary)
        .fixedSize()
        .help(help)
        .accessibilityLabel(label)
    }
}

/// The page's one main action in the header, filled with the accent the user picked:
/// tinted glass in the floating header, a filled control elsewhere. Its parts are
/// buttons or menus in `PrimarySegmentStyle`, so a split button stays one shape.
public struct PrimaryActionSurface: ViewModifier {
    let glass: Bool

    public init(glass: Bool) {
        self.glass = glass
    }

    public func body(content: Content) -> some View {
        let shape = glass
            ? AnyShape(Capsule())
            : AnyShape(RoundedRectangle(cornerRadius: BellLayout.controlRadius, style: .continuous))
        let filled = content
            .foregroundStyle(.white)
            .clipShape(shape)
            .fixedSize()
        if glass, #available(macOS 26, *) {
            filled.glassEffect(.regular.tint(.accentColor).interactive(), in: shape)
        } else {
            filled.background(Color.accentColor, in: shape)
        }
    }
}

/// One part of a `PrimaryActionSurface`: darker under the pointer and on a press.
public struct PrimarySegmentStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        Segment(label: configuration.label, pressed: configuration.isPressed)
    }

    private struct Segment<Label: View>: View {
        let label: Label
        let pressed: Bool

        @ViewState private var hovered = false

        var body: some View {
            label
                .frame(height: BellLayout.controlHeight)
                .background(Color.black.opacity(pressed ? 0.18 : hovered ? 0.08 : 0))
                .contentShape(Rectangle())
                .onHover { hovered = $0 }
        }
    }
}
