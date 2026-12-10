import AppKit
import BellCore
import BellUI
import SwiftUI

/// One notification bubble with a status mark and a tail on the leading notice.
struct BubbleCard: View {
    static let width: CGFloat = 304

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
    @AccessibilityFocusState private var assistiveFocus: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// What a click does: back to the session's terminal, or open what it is about.
    private var openTitle: String {
        BackgroundWork.parse(notice.session)?.work.openTitle ?? "回到终端"
    }

    /// A report a colleague sent or an MR to review: news to read, not a question
    /// waiting on an answer.
    private var isIncoming: Bool {
        notice.kind == .message || [.incoming, .assigned].contains(BackgroundWork.parse(notice.session)?.work)
    }

    /// A reminder has its own 知道了; the others show ×.
    private var hasButtons: Bool { notice.kind.snoozes || notice.kind == .lightReminder }
    private var closes: Bool { !hasButtons }

    /// The ×'s side: big enough to hit without landing on the card, which opens it.
    private static let closeSize: CGFloat = 24

    /// What VoiceOver reads: what the card says, each line once.
    private var spokenText: String {
        let taskTitle = notice.subtitle.flatMap { $0.isEmpty ? nil : $0 }
        return [taskTitle, notice.title, shownBody ?? notice.clock].compactMap { $0 }.joined(separator: "，")
    }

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
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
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
                Color(nsColor: .textBackgroundColor).opacity(0.92)
                Color.primary.opacity(hovered ? 0.04 : 0)
            }
            .clipShape(shape)
        )
        .overlay(shape.stroke(BellLayout.hairline, lineWidth: 0.5))
        .overlay(alignment: .topTrailing) {
            // Always there, quiet until the pointer is on the card, so it is found before
            // a click lands on the card instead.
            if closes {
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(Color.primary.opacity(hovered ? 0.06 : 0)))
                        .frame(width: Self.closeSize, height: Self.closeSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opacity(hovered ? 1 : 0.6)
                .padding(.top, 6)
                .padding(.trailing, 6 + (tail == .trailing ? BubbleShape.tailWidth : 0))
            }
        }
        .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
        .contentShape(shape)
        .onTapGesture(perform: open)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
        .onHover { inside in
            hovered = inside
            hover(inside || assistiveFocus)
        }
        .onChange(of: assistiveFocus) { _, focused in hover(hovered || focused) }
        .help(openTitle)
        // One element read once; its buttons are its actions, not words in its label.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenText)
        .accessibilityAddTraits(.isButton)
        .accessibilityFocused($assistiveFocus)
        .accessibilityAction(named: openTitle, open)
        .accessibilityAction(named: hasButtons ? "知道了" : "收起气泡", close)
        .accessibilityActions {
            if notice.kind.snoozes { Button("10 分钟后再提醒", action: snooze) }
        }
    }

    private var words: some View {
        HStack(alignment: .top, spacing: 8) {
            BubbleStatusMark(kind: notice.kind, clock: notice.clock, incoming: isIncoming)
            VStack(alignment: .leading, spacing: 4) {
                let taskTitle = notice.subtitle.flatMap { $0.isEmpty ? nil : $0 }
                Text(taskTitle ?? notice.title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    // Only the title shares its line with the ×; the lines below run the
                    // full width.
                    .padding(.trailing, closes ? 20 : 0)
                    // A title alone sits level with the screen.
                    .frame(minHeight: lines == 1 ? BubbleStatusMark.height : nil)
                if taskTitle != nil {
                    // Where and how long: meta, a step quieter than what was said.
                    Text(notice.title)
                        .font(.system(size: 11))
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
        if isIncoming { return .secondary }
        return switch notice.kind {
        case .waiting: .amberText
        case .failed: .bellRed
        case .done: .primary.opacity(0.86)
        case .reminder, .lightReminder, .message: .secondary
        }
    }

    /// It never fades, so it says how to put it away: for now, or for a while. The likely
    /// one is the default and comes last, as in a Mac alert.
    private var reminderActions: some View {
        HStack(spacing: 8) {
            // One every so often comes round again by itself: nothing to put off.
            if notice.kind.snoozes {
                Button("10 分钟后再提醒", action: snooze)
                    .buttonStyle(BubbleButtonStyle(prominent: false))
            }
            Button("知道了", action: close)
                .buttonStyle(BubbleButtonStyle(prominent: true))
        }
    }
}

/// The desktop mascot already shows the task state, so the bubble uses a compact mark.
private struct BubbleStatusMark: View {
    static let height: CGFloat = 24

    let kind: Notice.Kind
    let clock: String?
    var incoming = false

    var body: some View {
        Group {
            if let clock {
                Text(clock)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
            } else {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .bold))
            }
        }
        .foregroundStyle(ink)
        .padding(.horizontal, clock == nil ? 0 : 6)
        .frame(minWidth: Self.height, minHeight: Self.height)
        .background(ink.opacity(0.13), in: RoundedRectangle(cornerRadius: 6))
        .accessibilityHidden(true)
    }

    private var symbol: String {
        if incoming { return "tray.and.arrow.down" }
        return switch kind {
        case .waiting: "questionmark"
        case .failed: "exclamationmark"
        case .done: "checkmark"
        case .reminder, .lightReminder: "bell"
        case .message: "tray.and.arrow.down"
        }
    }

    private var ink: Color {
        if incoming { return .accentColor }
        return switch kind {
        case .waiting: .amberText
        case .failed: .bellRed
        case .done: Color(nsColor: .systemGreen)
        case .reminder, .lightReminder: .secondary
        case .message: .accentColor
        }
    }
}

/// A rounded card with a short tail on one side, level with the robot.
struct BubbleShape: Shape {
    static let radius: CGFloat = 14
    static let tailWidth: CGFloat = 7
    static let tailHeight: CGFloat = 13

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
        let shoulder = tip + (base - tip) * 0.17
        point.addQuadCurve(to: CGPoint(x: shoulder, y: y - 1.4), control: CGPoint(x: bend, y: y - half * 0.65))
        point.addQuadCurve(to: CGPoint(x: shoulder, y: y + 1.4), control: CGPoint(x: tip, y: y))
        point.addQuadCurve(to: CGPoint(x: base, y: y + half), control: CGPoint(x: bend, y: y + half * 0.65))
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
