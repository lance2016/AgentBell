import AppKit
import BellCore
import SwiftUI

/// One bubble. A small screen like the robot's says in the same pixel type what it is:
/// ? for a question, ! for a failure, a tick when done, the time of a reminder. The words
/// sit beside it; the top bubble has a tail pointing at the robot. A reminder every so
/// often has no buttons: it fades once seen.
struct BubbleCard: View {
    static let width: CGFloat = 336

    let notice: Notice
    /// The side the robot is on.
    let tail: HorizontalEdge
    /// From the top of the card to the middle of its tail; nil for no tail.
    let tailCenter: CGFloat?
    let open: () -> Void
    let close: () -> Void
    let snooze: () -> Void
    let hover: (Bool) -> Void

    @ViewState private var hovered = false

    /// What a click does: back to the session's terminal, or open what it is about.
    private var openTitle: String {
        BackgroundWork.parse(notice.session)?.work.openTitle ?? "回到终端"
    }

    /// A reminder has its own 知道了; the others show × under the pointer.
    private var hasButtons: Bool { notice.kind.snoozes || notice.kind == .lightReminder }
    private var closes: Bool { !hasButtons }

    private var shape: BubbleShape { BubbleShape(tail: tail, tailCenter: tailCenter) }

    var body: some View {
        Group {
            if hasButtons {
                // A short reminder keeps its buttons on its one line.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        words
                        reminderActions
                    }
                    VStack(alignment: .trailing, spacing: 12) {
                        words
                        reminderActions
                    }
                }
            } else {
                words
            }
        }
        .padding(14)
        .padding(tail == .trailing ? .trailing : .leading, BubbleShape.tailWidth)
        .frame(width: Self.width, alignment: .leading)
        // SwiftUI's materials blur only what is inside this transparent panel, which is
        // nothing: they come out a thin grey that the desktop shows through. This one
        // blurs what is behind the panel, like a notification banner. A wash on top keeps
        // the text readable over a dark terminal or a coloured wallpaper; pointing at the
        // bubble deepens it a step, as on a row.
        .background(
            ZStack {
                BubbleMaterial()
                Color(nsColor: .textBackgroundColor).opacity(0.88)
                Color.primary.opacity(hovered ? 0.04 : 0)
            }
            .clipShape(shape)
        )
        .overlay(shape.stroke(BellLayout.hairline, lineWidth: 0.5))
        .overlay(alignment: .topTrailing) {
            if hovered && closes {
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(Color.primary.opacity(0.06)))
                }
                .buttonStyle(.plain)
                .padding(.top, 8)
                .padding(.trailing, 8 + (tail == .trailing ? BubbleShape.tailWidth : 0))
                .accessibilityLabel("关闭提醒")
            }
        }
        .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
        .contentShape(shape)
        .onTapGesture(perform: open)
        .animation(.easeOut(duration: 0.12), value: hovered)
        .onHover { inside in
            hovered = inside
            hover(inside)
        }
        .help(openTitle)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: openTitle, open)
        // The close button shows only under the pointer, and only news fades: VoiceOver
        // needs its own way to put the bubble away.
        .accessibilityAction(named: "关闭提醒", close)
        .accessibilityActions {
            if notice.kind.snoozes { Button("10 分钟后再提醒", action: snooze) }
        }
    }

    private var words: some View {
        HStack(alignment: .top, spacing: 12) {
            BubbleScreen(kind: notice.kind, clock: notice.clock)
            VStack(alignment: .leading, spacing: 2) {
                let taskTitle = notice.subtitle.flatMap { $0.isEmpty ? nil : $0 }
                Text(taskTitle ?? notice.title)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    // Only the title shares its line with the × that shows under the
                    // pointer; the lines below run the full width.
                    .padding(.trailing, closes ? 16 : 0)
                    // A title alone sits level with the screen.
                    .frame(minHeight: lines == 1 ? BubbleScreen.height : nil)
                if taskTitle != nil {
                    // Where and how long: meta, a step quieter than what was said.
                    Text(notice.title)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if let body = shownBody {
                    Text(body)
                        .font(.system(size: 13))
                        .foregroundStyle(bodyColor)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
    }

    /// A reminder's time is on its screen already.
    private var shownBody: String? {
        notice.clock == nil ? notice.body : nil
    }

    /// How many lines of words there are; one is centred against the screen.
    private var lines: Int {
        1 + (notice.subtitle?.isEmpty == false ? 1 : 0) + (shownBody == nil ? 0 : 1)
    }

    /// The state colour where the words matter: what it asks, what went wrong. What a
    /// finished round says is the news, so it reads above the meta line.
    private var bodyColor: Color {
        switch notice.kind {
        case .waiting: .amberText
        case .failed: .bellRed
        case .done: .primary
        case .reminder, .lightReminder: .secondary
        }
    }

    /// It never fades, so it says how to put it away: for now, or for a while. The likely
    /// one is the default and comes last, as in a Mac alert.
    private var reminderActions: some View {
        HStack(spacing: 8) {
            // One every so often comes round again by itself: nothing to put off.
            if notice.kind.snoozes {
                Button("10 分钟后", action: snooze)
                    .buttonStyle(BubbleButtonStyle(prominent: false))
                    .help("10 分钟后再提醒")
            }
            Button("知道了", action: close)
                .buttonStyle(BubbleButtonStyle(prominent: true))
        }
    }
}

/// The robot's screen, small: dark glass with one glyph in its pixel type.
struct BubbleScreen: View {
    static let height: CGFloat = 32

    let kind: Notice.Kind
    /// A reminder's time, drawn in pixel digits.
    let clock: String?

    /// The screen's glass, the same in light and dark.
    private static let glass = Color(red: 0.12, green: 0.13, blue: 0.12)

    var body: some View {
        Canvas { context, size in
            context.fill(PixelGlyph.path(glyph, in: size), with: .color(ink))
        }
        .padding(6)
        .frame(width: clock == nil ? Self.height : 56, height: Self.height)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Self.glass))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(.white.opacity(0.1), lineWidth: 0.5))
        .accessibilityHidden(true)
    }

    private var glyph: [String] {
        switch kind {
        case .waiting: DesktopMascotAppearance.waiting.glyph
        case .failed: DesktopMascotAppearance.failed.glyph
        case .done: DesktopMascotAppearance.completed.glyph
        case .reminder, .lightReminder: clock.flatMap(PixelGlyph.clock) ?? PixelGlyph.bell
        }
    }

    private var ink: Color {
        switch kind {
        case .waiting: .amberLamp
        case .failed: .screenRed
        case .done, .reminder, .lightReminder: .phosphor
        }
    }
}

extension PixelGlyph {
    /// "11:45" in 3×5 digits, one dark column between characters; nil for anything else.
    static func clock(_ text: String) -> [String]? {
        let characters = text.map { digits[$0] }
        guard !characters.isEmpty, characters.allSatisfy({ $0 != nil }) else { return nil }
        return (0..<5).map { row in characters.map { $0![row] }.joined(separator: "0") }
    }

    /// For a reminder without a time.
    static let bell = ["0001000", "0011100", "0111110", "0111110", "0111110", "1111111", "0001000"]

    private static let digits: [Character: [String]] = [
        "0": ["111", "101", "101", "101", "111"],
        "1": ["010", "110", "010", "010", "111"],
        "2": ["111", "001", "111", "100", "111"],
        "3": ["111", "001", "111", "001", "111"],
        "4": ["101", "101", "111", "001", "001"],
        "5": ["111", "100", "111", "001", "111"],
        "6": ["111", "100", "111", "101", "111"],
        "7": ["111", "001", "001", "001", "001"],
        "8": ["111", "101", "111", "101", "111"],
        "9": ["111", "101", "111", "001", "111"],
        ":": ["0", "1", "0", "1", "0"],
    ]
}

/// A rounded card with a short tail on one side, level with the robot.
struct BubbleShape: Shape {
    static let radius: CGFloat = 14
    static let tailWidth: CGFloat = 8
    static let tailHeight: CGFloat = 16

    let tail: HorizontalEdge
    let tailCenter: CGFloat?

    func path(in rect: CGRect) -> Path {
        var card = rect
        card.size.width -= Self.tailWidth
        if tail == .leading { card.origin.x += Self.tailWidth }
        let body = Path(roundedRect: card, cornerRadius: Self.radius, style: .continuous)
        guard let tailCenter else { return body }
        let half = Self.tailHeight / 2
        // Kept clear of the corners on a short card.
        let y = min(max(rect.minY + tailCenter, card.minY + Self.radius + half), card.maxY - Self.radius - half)
        // The base reaches a point into the card, so the two join without a seam.
        let base = tail == .trailing ? card.maxX - 1 : card.minX + 1
        let tip = tail == .trailing ? rect.maxX : rect.minX
        let bend = base + (tip - base) * 0.5
        var point = Path()
        point.move(to: CGPoint(x: base, y: y - half))
        point.addQuadCurve(to: CGPoint(x: tip, y: y), control: CGPoint(x: bend, y: y - half * 0.4))
        point.addQuadCurve(to: CGPoint(x: base, y: y + half), control: CGPoint(x: bend, y: y + half * 0.4))
        point.closeSubpath()
        return body.union(point)
    }
}

/// The bubble's own buttons: the panel never becomes key, and AppKit draws a default
/// button in a window that is not key as a plain one. The filled one is neutral, like
/// the detail's main button, so the screen stays the only colour.
struct BubbleButtonStyle: ButtonStyle {
    let prominent: Bool

    @Environment(\.colorScheme) private var scheme

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(prominent ? Color(nsColor: .textBackgroundColor) : Color.primary)
            .padding(.horizontal, 12)
            .frame(height: 24)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(prominent ? Color.mainButton(scheme) : Color.primary.opacity(0.07))
            )
            .opacity(configuration.isPressed ? 0.75 : 1)
            .contentShape(Rectangle())
    }
}

/// The notification-banner backdrop. Always active: the panel never becomes key, and an
/// inactive material turns flat grey.
struct BubbleMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}
