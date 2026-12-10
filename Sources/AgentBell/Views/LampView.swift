import BellCore
import BellUI
import SwiftUI

enum LampKind: Equatable {
    case waiting, working, background, completed, failed, interrupted, faint

    init(_ session: Session) {
        if session.isEnded { self = .faint; return }
        switch session.state {
        case .waiting: self = .waiting
        case .working: self = .working
        case .background: self = .background
        case .completed: self = .completed
        case .failed: self = .failed
        case .interrupted: self = .interrupted
        case .idle: self = .faint
        }
    }

    var color: Color {
        switch self {
        case .waiting: return .amberLamp
        case .working, .background: return .blueLamp
        case .completed: return .greenLamp
        case .failed: return .bellRed
        case .interrupted, .faint: return Color(nsColor: .secondaryLabelColor)
        }
    }
}

/// A session's state as a small, still dot. Shape says whether it asks for you: filled
/// when there is something to answer or read (waiting, failed, done), half filled while a
/// round runs, a ring when there is nothing. Colour says which, and the filled ones also
/// differ in a mark (none, a bar, a tick), so they read apart without it; with
/// "Differentiate without colour" on, each state gets its own symbol instead.
struct LampView: View {
    let kind: LampKind

    @Environment(\.accessibilityDifferentiateWithoutColor) private var withoutColor

    var body: some View {
        Group {
            if withoutColor {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .semibold))
            } else {
                dot.frame(width: Self.size, height: Self.size)
            }
        }
        .frame(width: 12, height: 12)
        .foregroundStyle(kind.color)
        .accessibilityHidden(true)
    }

    private static let size: CGFloat = 9
    private static let stroke: CGFloat = 1.5

    @ViewBuilder private var dot: some View {
        switch kind {
        case .waiting:
            Circle().fill(kind.color)
        case .completed:
            // A tick in the green dot, so done reads apart from waiting by shape too.
            Circle().fill(kind.color)
                .overlay {
                    Image(systemName: "checkmark")
                        .font(.system(size: 5, weight: .heavy))
                        .foregroundStyle(.white)
                }
        case .failed:
            // A white bar in the red dot, so it reads apart from the other filled ones.
            Circle().fill(kind.color)
                .overlay { Capsule().fill(.white).frame(width: 1.5, height: 4.5) }
        case .working:
            // Half full: on its way.
            Circle().strokeBorder(kind.color, lineWidth: Self.stroke)
                .background(alignment: .leading) {
                    Circle().fill(kind.color)
                        .mask(alignment: .leading) { Rectangle().frame(width: Self.size / 2) }
                }
        case .background:
            Circle().strokeBorder(kind.color, style: StrokeStyle(lineWidth: Self.stroke, dash: [2, 1.6]))
        case .interrupted, .faint:
            Circle().strokeBorder(kind.color.opacity(0.7), lineWidth: Self.stroke)
        }
    }

    private var symbol: String {
        switch kind {
        case .waiting: "bell.fill"
        case .working: "waveform"
        case .background: "ellipsis"
        case .completed: "checkmark"
        case .failed: "exclamationmark"
        case .interrupted: "pause"
        case .faint: "minus"
        }
    }
}
