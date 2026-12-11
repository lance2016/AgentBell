import AppKit
import SwiftUI

public enum Palette {
    public static let amberLamp = rgb(0xF5A524)
    public static let amberText = dynamic(light: 0x995700, dark: 0xF0B34A)
    public static let blueLamp = dynamic(light: 0x1769C5, dark: 0x68ACFF)
    public static let greenLamp = dynamic(light: 0x237844, dark: 0x64D69A)
    public static let red = dynamic(light: 0xAD373D, dark: 0xFF9092)
    public static let graphite = rgb(0x3A3A3C)
    /// The detail's main button in dark mode: light enough to stand above the plain
    /// buttons, dark enough for its white title, drawn at full or half strength.
    public static let graphiteRaised = rgb(0x737378)
    /// Branch names: a hue no lamp uses, so a branch never reads as a state. Both
    /// shades stay above 4.5:1 on the card.
    public static let branchText = dynamic(light: 0x5856D6, dark: 0xA09EF5)
    /// The one accent: the user's own system accent, so it matches the prominent buttons
    /// and focus rings (HIG). Only as a fill, such as what is picked or a session's task
    /// tag: as small text it is too faint on the card.
    public static let accent = NSColor.controlAccentColor

    /// Cards: white on the content pane, a faint lift in dark mode.
    public static let card = dynamic(light: (0xFFFFFF, 1), dark: (0xFFFFFF, 0.06))
    /// The content pane, its header included: solid, a step apart from the sidebar beside
    /// it, so the two read as separate layers.
    public static let content = dynamic(light: (0xF3F4F6, 1), dark: (0x202124, 1))
    /// Opaque so a desktop wallpaper cannot change either window's sidebar hue.
    public static let sidebar = dynamic(light: (0xE8E9EC, 1), dark: (0x28292D, 1))

    private static func dynamic(light: (Int, CGFloat), dark: (Int, CGFloat)) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let (hex, alpha) = isDark ? dark : light
            return rgb(hex).withAlphaComponent(alpha)
        }
    }

    private static func dynamic(light: Int, dark: Int) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return rgb(isDark ? dark : light)
        }
    }

    private static func rgb(_ hex: Int) -> NSColor {
        NSColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}

extension Color {
    public static let amberLamp = Color(nsColor: Palette.amberLamp)
    public static let amberText = Color(nsColor: Palette.amberText)
    public static let blueLamp = Color(nsColor: Palette.blueLamp)
    public static let greenLamp = Color(nsColor: Palette.greenLamp)
    public static let bellRed = Color(nsColor: Palette.red)
    public static let bellAccent = Color(nsColor: Palette.accent)
    public static let branchText = Color(nsColor: Palette.branchText)

    /// A main button drawn by hand, as on a bubble: neutral, so the lamps stay the only
    /// colour; white in dark mode, under a dark title.
    public static func mainButton(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? .white : Color(nsColor: Palette.graphite)
    }

    /// The tint of the detail's prominent main button. AppKit draws its title white
    /// whatever the tint, so dark mode takes a mid grey rather than white.
    public static func mainButtonTint(_ scheme: ColorScheme) -> Color {
        Color(nsColor: scheme == .dark ? Palette.graphiteRaised : Palette.graphite)
    }
}

/// The line icon in front of a sidebar item or a project's name: one size, in the
/// secondary text colour, so the lamps stay the only colour in the chrome.
public struct SidebarIcon: View {
    let symbol: String

    public init(symbol: String) {
        self.symbol = symbol
    }

    public var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 14))
            .foregroundStyle(.secondary)
            .frame(width: 20, height: 20)
            .accessibilityHidden(true)
    }
}

/// A count on a filled capsule: what asks for you, as System Settings marks an update.
public struct FilledBadge: View {
    let count: Int
    let color: Color

    public init(count: Int, color: Color) {
        self.count = count
        self.color = color
    }

    public var body: some View {
        Text("\(count)")
            .font(.system(size: 11, weight: .semibold).monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .frame(minWidth: 20, minHeight: 18)
            .background(color, in: Capsule())
    }
}

extension Font {
    public static let panelHeader = Font.system(size: 16, weight: .semibold)
    public static let toolCode = Font.system(size: 12, design: .monospaced)
    public static let rowTitle = Font.system(size: 13, weight: .medium)
    /// A session's name: the loudest text in its row.
    public static let sessionTitle = Font.system(size: 13, weight: .semibold)
    public static let rowDetail = Font.system(size: 12)
    public static let groupName = Font.system(size: 13, weight: .semibold)
    public static let rowTime = Font.system(size: 11).monospacedDigit()
    public static let rowMeta = Font.system(size: 11)
}

public enum BellLayout {
    public static let height: CGFloat = 520
    public static func headerHeight(inWindow: Bool) -> CGFloat { inWindow ? 54 : 60 }
    public static let inset: CGFloat = 16
    /// Every page's column: lists, tool grids, toolbars and the header's trailing edge.
    public static let workspaceWidth: CGFloat = 1200
    /// Running text inside the page column: a session's rounds, a task's notes.
    public static let readingWidth: CGFloat = 960
    public static let toolboxWidth: CGFloat = workspaceWidth
    /// A report's or weekly report's body inside the page column.
    public static let reportWidth: CGFloat = 820
    public static let sectionGap: CGFloat = 12
    public static let splitToolWidth: CGFloat = 800
    /// The narrowest a card on the tool pages gets: their grids add a column whenever
    /// another one this wide fits, instead of each page keeping its own breakpoints.
    public static let toolCardMinWidth: CGFloat = 360
    /// Where a column of `maxWidth` ends, from the pane's trailing edge: pages start at
    /// `inset` and keep a wide pane's extra room on the trailing side, so the header puts
    /// its actions over the column's trailing edge with this.
    public static func trailingInset(paneWidth: CGFloat, maxWidth: CGFloat) -> CGFloat {
        max(inset, paneWidth - maxWidth + inset)
    }
    public static func sidebarWidth(for width: CGFloat) -> CGFloat {
        min(232, max(176, width * 0.29))
    }
    /// The sidebar folded to its icons: a 36 pt row inside 10 pt edges.
    public static let collapsedSidebarWidth: CGFloat = 56
    /// Narrower, an open sidebar would leave the list less room than the folded one does.
    public static let expandedSidebarMinWindowWidth: CGFloat = 640
    /// The narrowest session window: the folded sidebar beside a pane as wide as the list.
    public static let minWindowWidth: CGFloat = 400 + collapsedSidebarWidth
    public static let groupRadius: CGFloat = 12
    /// Between the cards of a page: sessions, closed sessions, a detail's sections and rounds.
    public static let cardGap: CGFloat = 10
    /// From this content width the header keeps the search field open beside the title.
    public static let headerSearchWidth: CGFloat = 560
    public static let headerSearchFieldWidth: CGFloat = 200
    public static let rowRadius: CGFloat = 6
    /// Every small control in the header, footer and sidebar: one height, one radius.
    public static let controlHeight: CGFloat = 28
    public static let controlRadius: CGFloat = 6
    /// Buttons that appear inside a row on hover.
    public static let inlineControlSize: CGFloat = 24
    /// A row's highlight stands in from the edges of its list, as in a menu.
    public static let rowInset: CGFloat = 4
    public static let rowLeading: CGFloat = 10
    public static let rowGap: CGFloat = 10
    /// Where a row's text starts: past the inset, the padding, the lamp and the gap.
    public static let rowTextLeading: CGFloat = rowInset + rowLeading + 12 + rowGap
    /// Time accompanies textual status only when the title has room to breathe; the
    /// popover's list, about 390 wide, has it.
    public static let wideRowWidth: CGFloat = 360
    public static let controlFill = Color.primary.opacity(0.065)
    public static let cardFill = Color(nsColor: Palette.card)
    public static let contentFill = Color(nsColor: Palette.content)
    public static let sidebarFill = Color(nsColor: Palette.sidebar)
    public static let hairline = Color(nsColor: .separatorColor)
    /// The picked project and the keyboard's row: a light wash of the accent.
    public static let selectionFill = Color.bellAccent.opacity(0.14)
    public static let hoverOpacity = 0.075
    /// A box set into a card, such as Claude's answer: a step off the card, not a control.
    public static let insetFill = Color.primary.opacity(0.045)
    /// Around a text box that has the focus.
    public static let focusRing = Color.accentColor.opacity(0.6)
    /// One weight for every focus ring: fields and a name being edited. A list row's ring
    /// is thinner (`ListRowFocus`): its selection fill already marks it.
    public static let focusRingWidth: CGFloat = 2
}

/// A line icon in front of a label: one size and weight everywhere.
public struct PanelSymbol: View {
    let name: String

    public init(name: String) {
        self.name = name
    }

    public var body: some View {
        Image(systemName: name)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .frame(width: 20)
            .accessibilityHidden(true)
    }
}

/// The card that holds a project's sessions, history, and each detail section: a light
/// surface lifted by a soft shadow, outlined only when the user asked for more contrast.
public struct SessionGroupSurface: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast

    public init() {}

    public func body(content: Content) -> some View {
        let outline = RoundedRectangle(cornerRadius: BellLayout.groupRadius, style: .continuous)
        content
            .background(BellLayout.cardFill, in: outline)
            .clipShape(outline)
            .shadow(color: .black.opacity(0.07), radius: 2.5, y: 1)
            .overlay {
                if contrast == .increased {
                    outline.strokeBorder(BellLayout.hairline).allowsHitTesting(false)
                }
            }
    }
}

/// A hairline between a card's heading and its rows, or between detail rows.
public struct CardDivider: View {
    var leading: CGFloat

    public init(leading: CGFloat = 0) {
        self.leading = leading
    }

    public var body: some View {
        Rectangle()
            .fill(BellLayout.hairline.opacity(0.6))
            .frame(height: 1)
            .padding(.leading, leading)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// The quiet count next to a project name, drawn as in the sidebar.
public struct CountBadge: View {
    let count: Int

    public init(count: Int) {
        self.count = count
    }

    public var body: some View {
        Text("\(count)")
            .font(.rowTime)
            .foregroundStyle(.secondary)
            .frame(minWidth: 22, alignment: .trailing)
    }
}

/// The branch as meta text in its own colour: no fill, so it never reads as a button.
public struct BranchTag: View {
    let branch: String

    public init(branch: String) {
        self.branch = branch
    }

    public var body: some View {
        Label {
            Text(branch).lineLimit(1).truncationMode(.middle)
        } icon: {
            Image(systemName: "arrow.triangle.branch").font(.system(size: 10))
        }
            .labelStyle(TightLabelStyle())
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(Color.branchText)
            .help(branch)
            .accessibilityLabel("分支 \(branch)")
    }
}

/// A keyboard shortcut beside a button's title, drawn as a small keycap.
public struct KeyCap: View {
    let keys: String

    public init(keys: String) {
        self.keys = keys
    }

    public var body: some View {
        Text(keys)
            .font(.system(size: 11).monospacedDigit())
            .foregroundStyle(.tertiary)
            .padding(.horizontal, 4)
            .frame(minWidth: 20, minHeight: 16)
            .overlay {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(BellLayout.hairline)
            }
            .accessibilityHidden(true)
    }
}

/// Icon and title with a small gap, for tags and meta lines.
public struct TightLabelStyle: LabelStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon
            configuration.title
        }
    }
}

/// A keyboard stop for a list, placed behind its scroll view. Keeping it a sibling
/// of the rows lets buttons, menus and inline editors keep their native focus effects.
public struct ListKeyboardTarget: View {
    let enabled: Bool

    public init(enabled: Bool) {
        self.enabled = enabled
    }

    public var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .focusable(enabled)
            .focusEffectDisabled()
            .allowsHitTesting(false)
            .accessibilityHidden(!enabled)
    }
}

public struct ListRowFocus: ViewModifier {
    let focused: Bool
    let radius: CGFloat

    public init(focused: Bool, radius: CGFloat) {
        self.focused = focused
        self.radius = radius
    }

    public func body(content: Content) -> some View {
        content.overlay {
            if focused {
                // Hairline: the row's selection fill already marks it, the ring only says
                // the keyboard is here.
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(BellLayout.focusRing, lineWidth: 1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// Shared pointer treatment for small controls, with native button and focus semantics.
public struct BellButtonStyle: ButtonStyle {
    var radius: CGFloat
    /// Off when a surrounding row draws the hover itself, so the fill covers the whole row.
    var hovers: Bool
    /// Keeps a quiet fill at rest, for the one action a row leads with.
    var filled: Bool

    public init(radius: CGFloat = BellLayout.rowRadius, hovers: Bool = true, filled: Bool = false) {
        self.radius = radius
        self.hovers = hovers
        self.filled = filled
    }

    public func makeBody(configuration: Configuration) -> some View {
        Surface(label: configuration.label, pressed: configuration.isPressed, radius: radius, hovers: hovers, filled: filled)
    }

    private struct Surface<Label: View>: View {
        let label: Label
        let pressed: Bool
        let radius: CGFloat
        let hovers: Bool
        let filled: Bool

        @ViewState private var hovered = false
        @Environment(\.glassChrome) private var glass

        private var fillOpacity: Double {
            if pressed { return 0.13 }
            if hovers && hovered { return filled ? 0.1 : BellLayout.hoverOpacity }
            return filled ? 0.065 : 0
        }

        var body: some View {
            if glass {
                // In the floating header: a glass capsule, which lights up under the
                // pointer and on a press by itself.
                label
                    .padding(.horizontal, 4)
                    .contentShape(Capsule())
                    .controlGlass(true, in: Capsule())
            } else {
                let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
                label
                    .background(Color.primary.opacity(fillOpacity), in: shape)
                    .contentShape(shape)
                    .onHover { hovered = $0 }
            }
        }
    }
}

public struct PanelHeaderSurface: ViewModifier {
    let inWindow: Bool
    var divided: Bool

    public init(inWindow: Bool, divided: Bool = true) {
        self.inWindow = inWindow
        self.divided = divided
    }

    public func body(content: Content) -> some View {
        content
            .padding(.top, 4)
            .frame(height: BellLayout.headerHeight(inWindow: inWindow))
            // The header sits right under the transparent title bar and reads as part of
            // it, so its empty room moves the window too.
            .background { if inWindow { WindowDragArea() } }
            .overlay(alignment: .bottom) { if divided { CardDivider() } }
    }
}

/// Room behind a header's controls that drags the window, as its title bar does.
private struct WindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
    }

    public func makeNSView(context: Context) -> DragView { DragView() }
    public func updateNSView(_ view: DragView, context: Context) {}
}
