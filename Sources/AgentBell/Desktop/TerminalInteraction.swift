import SwiftUI

/// The terminal mascot's interactions, as the settings guide lists them. Each one has a
/// cause the user already does (drag, leave, come back) and at most one face on the
/// screen. Pressing is not listed: every click squashes it.
enum TerminalInteraction: String, CaseIterable, Identifiable {
    case peek, drag, sleep

    var id: Self { self }

    var title: String {
        switch self {
        case .peek: "贴边探头"
        case .drag: "拖一拖"
        case .sleep: "打盹"
        }
    }

    var symbol: String {
        switch self {
        case .peek: "rectangle.righthalf.filled"
        case .drag: "hand.draw"
        case .sleep: "moon.zzz"
        }
    }

    var explanation: String {
        switch self {
        case .peek: "拖到屏幕左右边缘松手，小终端会收起，只露出一只眼。鼠标停在边缘时探出来，移开后再躲回去。"
        case .drag: "拖动时天线反向摆，松手后轻轻回弹。拖着它左右猛晃几下再松手，它会晕一会儿。"
        case .sleep: "待机 45 秒没人理它，就打起盹来，屏幕上冒出 Zz。鼠标一靠近，屏幕像老电视一样亮起来，它蹦一下醒过来。"
        }
    }
}

enum TerminalScreen {
    /// `waking` is the old-TV power-on line; `dizzy` follows a drag shaken back and forth.
    case normal, pressed, sleeping, waking, dizzy

    /// How far the antenna hangs while asleep, in degrees, leaning away from the screen.
    static let sleepingDroop = 6.0
    /// How long the spiral eyes stay after a shaken drag.
    static let dizzyDuration = Duration.milliseconds(1200)
}

struct TerminalInteractionScreen: View {
    let screen: TerminalScreen

    /// A big Z and a small one: a symbol, so in the pixel type of ? ✓ and !. The small z
    /// needs four pixels a side; at three it reads as an I.
    private static let snore = [
        "0000001111",
        "0000000010",
        "1111100100",
        "0001001111",
        "0010000000",
        "0100000000",
        "1111100000",
    ]

    var body: some View {
        Canvas { context, size in
            let ink = Color.phosphor
            switch screen {
            case .sleeping:
                context.fill(PixelGlyph.path(Self.snore, in: size), with: .color(ink.opacity(0.6)))
            case .dizzy:
                // Eyes, so drawn in strokes like the others; square pixel spirals read as letters.
                context.stroke(Self.spirals(in: size), with: .color(ink),
                               style: StrokeStyle(lineWidth: size.height * 0.085, lineCap: .round, lineJoin: .round))
            case .pressed:
                // Eyes squeezed shut under the press.
                let height = max(1, size.height * 0.11)
                var path = Path()
                for x in [0.30, 0.70] {
                    path.addRoundedRect(
                        in: CGRect(x: size.width * (x - 0.10), y: size.height * 0.5, width: size.width * 0.20, height: height),
                        cornerSize: CGSize(width: height / 2, height: height / 2)
                    )
                }
                context.fill(path, with: .color(ink))
            case .normal, .waking:
                let height = max(1, size.height * 0.055)
                let fraction: CGFloat = screen == .waking ? 0.86 : 0.16
                let line = Path(
                    roundedRect: CGRect(x: size.width * (1 - fraction) / 2, y: size.height * 0.5,
                                        width: size.width * fraction, height: height),
                    cornerSize: CGSize(width: height / 2, height: height / 2)
                )
                context.fill(line, with: .color(ink))
            }
        }
    }
}

extension TerminalInteractionScreen {
    /// Two round spirals winding out from the eyes' centres, the right one the other way.
    static func spirals(in size: CGSize) -> Path {
        let radius = min(size.width * 0.15, size.height * 0.40)
        let turns = 2.25
        let steps = 90
        var path = Path()
        for (center, direction) in [(0.30, 1.0), (0.70, -1.0)] {
            for step in 0...steps {
                let progress = Double(step) / Double(steps)
                let angle = progress * turns * 2 * .pi
                let point = CGPoint(x: size.width * center + radius * progress * cos(angle) * direction,
                                    y: size.height * 0.5 + radius * progress * sin(angle))
                if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
        }
        return path
    }
}

/// Dizzy: the body sways on its feet and comes to rest, about as long as the spiral eyes.
struct TerminalDizzySway: ViewModifier {
    let trigger: Int
    let enabled: Bool

    func body(content: Content) -> some View {
        content.keyframeAnimator(initialValue: 0.0, trigger: trigger) { view, angle in
            view.rotationEffect(.degrees(enabled ? angle : 0), anchor: .bottom)
        } keyframes: { _ in
            CubicKeyframe(3.5, duration: 0.16)
            CubicKeyframe(-3, duration: 0.26)
            CubicKeyframe(2.2, duration: 0.26)
            CubicKeyframe(-1.2, duration: 0.24)
            CubicKeyframe(0, duration: 0.28)
        }
    }
}

struct TerminalLanding: ViewModifier {
    let trigger: Int
    let enabled: Bool

    func body(content: Content) -> some View {
        content.keyframeAnimator(initialValue: 1.0, trigger: trigger) { view, height in
            view.scaleEffect(x: enabled ? 1 + (1 - height) * 0.35 : 1,
                             y: enabled ? height : 1, anchor: .bottom)
        } keyframes: { _ in
            LinearKeyframe(0.91, duration: 0.075)
            SpringKeyframe(1.0, duration: 0.26, spring: .bouncy)
        }
    }
}
