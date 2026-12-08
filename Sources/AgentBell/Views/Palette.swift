import AppKit
import SwiftUI

enum Palette {
    static let amberLamp = rgb(0xF5A524)
    static let amberText = dynamic(light: 0x995700, dark: 0xF0B34A)
    static let blueLamp = dynamic(light: 0x1769C5, dark: 0x68ACFF)
    static let greenLamp = dynamic(light: 0x237844, dark: 0x64D69A)
    static let red = dynamic(light: 0xAD373D, dark: 0xFF9092)
    static let graphite = rgb(0x3A3A3C)
    /// The detail's main button in dark mode: light enough to stand above the plain
    /// buttons, dark enough for its white title, drawn at full or half strength.
    static let graphiteRaised = rgb(0x737378)
    /// Branch names: a hue no lamp uses, so a branch never reads as a state. Both
    /// shades stay above 4.5:1 on the card.
    static let branchText = dynamic(light: 0x5856D6, dark: 0xA09EF5)
    /// The one accent: the user's own system accent, so it matches the prominent buttons
    /// and focus rings (HIG). Only as a fill, such as what is picked or a session's task
    /// tag: as small text it is too faint on the card.
    static let accent = NSColor.controlAccentColor

    /// Cards: white on the content pane, a faint lift in dark mode.
    static let card = dynamic(light: (0xFFFFFF, 1), dark: (0xFFFFFF, 0.06))
    /// The content pane, its header included: solid, a step apart from the sidebar beside
    /// it, so the two read as separate layers.
    static let content = dynamic(light: (0xF3F4F6, 1), dark: (0x202124, 1))
    /// Opaque so a desktop wallpaper cannot change either window's sidebar hue.
    static let sidebar = dynamic(light: (0xE8E9EC, 1), dark: (0x28292D, 1))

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
    static let amberLamp = Color(nsColor: Palette.amberLamp)
    static let amberText = Color(nsColor: Palette.amberText)
    static let blueLamp = Color(nsColor: Palette.blueLamp)
    static let greenLamp = Color(nsColor: Palette.greenLamp)
    static let bellRed = Color(nsColor: Palette.red)
    static let bellAccent = Color(nsColor: Palette.accent)
    static let branchText = Color(nsColor: Palette.branchText)

    /// A main button drawn by hand, as on a bubble: neutral, so the lamps stay the only
    /// colour; white in dark mode, under a dark title.
    static func mainButton(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? .white : Color(nsColor: Palette.graphite)
    }

    /// The tint of the detail's prominent main button. AppKit draws its title white
    /// whatever the tint, so dark mode takes a mid grey rather than white.
    static func mainButtonTint(_ scheme: ColorScheme) -> Color {
        Color(nsColor: scheme == .dark ? Palette.graphiteRaised : Palette.graphite)
    }
}

/// The line icon in front of a sidebar item or a project's name: one size, in the
/// secondary text colour, so the lamps stay the only colour in the chrome.
struct SidebarIcon: View {
    let symbol: String

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 14))
            .foregroundStyle(.secondary)
            .frame(width: 20, height: 20)
            .accessibilityHidden(true)
    }
}

/// A count on a filled capsule: what asks for you, as System Settings marks an update.
struct FilledBadge: View {
    let count: Int
    let color: Color

    var body: some View {
        Text("\(count)")
            .font(.system(size: 11, weight: .semibold).monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .frame(minWidth: 20, minHeight: 18)
            .background(color, in: Capsule())
    }
}

extension Font {
    static let panelHeader = Font.system(size: 16, weight: .semibold)
    static let toolCode = Font.system(size: 12, design: .monospaced)
    static let rowTitle = Font.system(size: 13, weight: .medium)
    /// A session's name: the loudest text in its row.
    static let sessionTitle = Font.system(size: 13, weight: .semibold)
    static let rowDetail = Font.system(size: 12)
    static let groupName = Font.system(size: 13, weight: .semibold)
    static let rowTime = Font.system(size: 11).monospacedDigit()
    static let rowMeta = Font.system(size: 11)
}

enum BellLayout {
    static let height: CGFloat = 520
    static func headerHeight(inWindow: Bool) -> CGFloat { inWindow ? 54 : 60 }
    static let inset: CGFloat = 16
    static let workspaceWidth: CGFloat = 1264
    static let readingWidth: CGFloat = 960
    /// One width fewer to jump between: the reading column's.
    static let toolboxWidth: CGFloat = readingWidth
    static let reportWidth: CGFloat = 820
    static let sectionGap: CGFloat = 12
    static let splitToolWidth: CGFloat = 800
    /// Where a centred column of `maxWidth` starts in a pane this wide: the header uses
    /// it on both sides so its title and actions line up with the page below.
    static func columnInset(paneWidth: CGFloat, maxWidth: CGFloat) -> CGFloat {
        max(inset, (paneWidth - maxWidth) / 2 + inset)
    }
    static func sidebarWidth(for width: CGFloat) -> CGFloat {
        min(232, max(176, width * 0.29))
    }
    /// The sidebar folded to its icons: a 36 pt row inside 10 pt edges.
    static let collapsedSidebarWidth: CGFloat = 56
    /// Narrower, an open sidebar would leave the list less room than the folded one does.
    static let expandedSidebarMinWindowWidth: CGFloat = 640
    /// The narrowest session window: the folded sidebar beside a pane as wide as the list.
    static let minWindowWidth: CGFloat = 400 + collapsedSidebarWidth
    static let groupRadius: CGFloat = 12
    /// Between the cards of a page: sessions, closed sessions, a detail's sections and rounds.
    static let cardGap: CGFloat = 10
    /// From this content width the header keeps the search field open beside the title.
    static let headerSearchWidth: CGFloat = 560
    static let headerSearchFieldWidth: CGFloat = 200
    static let rowRadius: CGFloat = 6
    /// Every small control in the header, footer and sidebar: one height, one radius.
    static let controlHeight: CGFloat = 28
    static let controlRadius: CGFloat = 6
    /// Buttons that appear inside a row on hover.
    static let inlineControlSize: CGFloat = 24
    /// A row's highlight stands in from the edges of its list, as in a menu.
    static let rowInset: CGFloat = 4
    static let rowLeading: CGFloat = 10
    static let rowGap: CGFloat = 10
    /// Where a row's text starts: past the inset, the padding, the lamp and the gap.
    static let rowTextLeading: CGFloat = rowInset + rowLeading + 12 + rowGap
    /// Time accompanies textual status only when the title has room to breathe; the
    /// popover's list, about 390 wide, has it.
    static let wideRowWidth: CGFloat = 360
    static let controlFill = Color.primary.opacity(0.065)
    static let cardFill = Color(nsColor: Palette.card)
    static let contentFill = Color(nsColor: Palette.content)
    static let sidebarFill = Color(nsColor: Palette.sidebar)
    static let hairline = Color(nsColor: .separatorColor)
    /// The picked project and the keyboard's row: a light wash of the accent.
    static let selectionFill = Color.bellAccent.opacity(0.14)
    static let hoverOpacity = 0.075
    /// A box set into a card, such as Claude's answer: a step off the card, not a control.
    static let insetFill = Color.primary.opacity(0.045)
    /// Around a text box that has the focus.
    static let focusRing = Color.accentColor.opacity(0.6)
    /// One weight for every focus ring: fields, the list's row, a name being edited.
    static let focusRingWidth: CGFloat = 2

    /// The sidebar needs room for its project column; the list reads best narrow.
    static func width(for style: PanelStyle) -> CGFloat {
        style == .sidebar ? 600 : 400
    }
}

/// A line icon in front of a label: one size and weight everywhere.
struct PanelSymbol: View {
    let name: String

    var body: some View {
        Image(systemName: name)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .frame(width: 20)
            .accessibilityHidden(true)
    }
}

/// The card that holds a project's sessions, history, and each detail section: a light
/// surface lifted by a soft shadow, outlined only when the user asked for more contrast.
struct SessionGroupSurface: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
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
struct CardDivider: View {
    var leading: CGFloat = 0

    var body: some View {
        Rectangle()
            .fill(BellLayout.hairline.opacity(0.6))
            .frame(height: 1)
            .padding(.leading, leading)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// The quiet count next to a project name, drawn as in the sidebar.
struct CountBadge: View {
    let count: Int

    var body: some View {
        Text("\(count)")
            .font(.rowTime)
            .foregroundStyle(.secondary)
            .frame(minWidth: 22, alignment: .trailing)
    }
}

/// The branch as meta text in its own colour: no fill, so it never reads as a button.
struct BranchTag: View {
    let branch: String

    var body: some View {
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
struct KeyCap: View {
    let keys: String

    var body: some View {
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
struct TightLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon
            configuration.title
        }
    }
}

/// A keyboard stop for a list, placed behind its scroll view. Keeping it a sibling
/// of the rows lets buttons, menus and inline editors keep their native focus effects.
struct ListKeyboardTarget: View {
    let enabled: Bool

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .focusable(enabled)
            .focusEffectDisabled()
            .allowsHitTesting(false)
            .accessibilityHidden(!enabled)
    }
}

struct ListRowFocus: ViewModifier {
    let focused: Bool
    let radius: CGFloat

    func body(content: Content) -> some View {
        content.overlay {
            if focused {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(BellLayout.focusRing, lineWidth: BellLayout.focusRingWidth)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// Shared pointer treatment for small controls, with native button and focus semantics.
struct BellButtonStyle: ButtonStyle {
    var radius = BellLayout.rowRadius
    /// Off when a surrounding row draws the hover itself, so the fill covers the whole row.
    var hovers = true
    /// Keeps a quiet fill at rest, for the one action a row leads with.
    var filled = false

    func makeBody(configuration: Configuration) -> some View {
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

struct PanelHeaderSurface: ViewModifier {
    let inWindow: Bool
    var divided = true

    func body(content: Content) -> some View {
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

    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ view: DragView, context: Context) {}
}
