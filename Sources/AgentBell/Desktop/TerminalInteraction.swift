import SwiftUI

/// The gestures and modes available in the desktop mascot guide.
enum MascotInteraction: String, CaseIterable, Identifiable {
    case peek, drag, pet, sleep, meeting

    var id: Self { self }

    func title(for role: DesktopMascotRole) -> String {
        switch self {
        case .peek: role == .terminal ? "贴边偷瞄" : "贴边探头"
        case .drag: "拖一拖"
        case .pet: "摸摸头"
        case .sleep: "打盹"
        case .meeting: "开会"
        }
    }

    var symbol: String {
        switch self {
        case .peek: "rectangle.righthalf.filled"
        case .drag: "hand.draw"
        case .pet: "heart"
        case .sleep: "moon.zzz"
        case .meeting: "person.2"
        }
    }

    static func available(for role: DesktopMascotRole) -> [Self] {
        role == .terminal ? allCases : [.peek, .drag, .meeting]
    }

    func explanation(for role: DesktopMascotRole) -> String {
        switch self {
        case .peek:
            role == .terminal
                ? "拖到屏幕边缘后，只露出一只眼。鼠标靠近时，端端会先用眼睛跟着你，再轻轻探出一点。移开后就缩回去。"
                : "拖到屏幕边缘收起。鼠标停在边缘时探出来，移开后再躲回去。"
        case .drag:
            role == .terminal
                ? "拖着它走会微微歪着身子。左右猛晃几下再松手，它会晕一会儿。"
                : "拖着角色移动时，身子会跟着微微倾斜，松手后回正。"
        case .pet: "待机时轻划头顶，西瓜会顺着手势歪一下。反向摸回来，面包轻轻回弹，端端眯眼笑。"
        case .sleep: "待机 45 秒没人理它，就顶着雾蓝西梅闭眼打盹。鼠标经过时它微微睁眼，停留片刻，它才亮屏醒来。"
        case .meeting:
            switch role {
            case .terminal: "右键选「会议模式」，端端戴上葡萄，亮起紫色耳机，偶尔点点头。提醒会等散会后再显示。"
            case .nightOwl: "右键选「会议模式」，小夜盘腿听会，膝上摊着本子，偶尔点点头。提醒会等散会后再显示。"
            }
        }
    }
}

enum TerminalScreen {
    /// `waking` is the old-TV power-on line; `dizzy` follows a drag shaken back and forth;
    /// `meeting` is a headset, for 会议模式.
    case normal, pressed, drowsy, sleepyPeek, sleeping, waking, dizzy, meeting, petted

    var fruitLean: Double {
        switch self {
        case .sleeping, .sleepyPeek: 6
        case .petted: 10
        default: 0
        }
    }

    static let dizzyDuration = Duration.milliseconds(1200)
    static let pettedDuration = Duration.milliseconds(1100)
}

struct TerminalInteractionScreen: View {
    let screen: TerminalScreen
    let ink: Color

    var body: some View {
        Canvas { context, size in
            switch screen {
            case .sleeping:
                var lids = Path()
                for center in [0.30, 0.70] {
                    let x = size.width * center
                    let dx = size.height * 0.20
                    lids.move(to: CGPoint(x: x - dx, y: size.height * 0.42))
                    lids.addQuadCurve(to: CGPoint(x: x + dx, y: size.height * 0.42),
                                      control: CGPoint(x: x, y: size.height * 0.75))
                }
                lids.move(to: CGPoint(x: size.width / 2 - size.height * 0.06, y: size.height * 0.73))
                lids.addLine(to: CGPoint(x: size.width / 2 + size.height * 0.06, y: size.height * 0.73))
                context.stroke(lids, with: .color(ink),
                               style: StrokeStyle(lineWidth: size.height * 0.095, lineCap: .round))
            case .meeting:
                Self.drawHeadset(in: context, size: size, ink: ink)
            case .petted:
                let height = size.height
                var smile = Path()
                for center in [0.30, 0.70] {
                    let x = size.width * center
                    smile.move(to: CGPoint(x: x - height * 0.19, y: height * 0.46))
                    smile.addQuadCurve(to: CGPoint(x: x + height * 0.19, y: height * 0.46),
                                       control: CGPoint(x: x, y: height * 0.01))
                }
                let center = size.width / 2
                smile.move(to: CGPoint(x: center - height * 0.12, y: height * 0.64))
                smile.addQuadCurve(to: CGPoint(x: center + height * 0.12, y: height * 0.64),
                                   control: CGPoint(x: center, y: height * 0.92))
                context.stroke(smile, with: .color(ink), style: StrokeStyle(lineWidth: height * 0.08, lineCap: .round))
            case .dizzy:
                // Eyes, so drawn in strokes like the others; square pixel spirals read as letters.
                context.stroke(Self.spirals(in: size), with: .color(ink),
                               style: StrokeStyle(lineWidth: size.height * 0.085, lineCap: .round, lineJoin: .round))
            case .pressed, .drowsy, .sleepyPeek:
                // Eyes squeezed shut under the press.
                let height = max(1, size.height * (screen == .sleepyPeek ? 0.17 : 0.11))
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
    private static func drawHeadset(in context: GraphicsContext, size: CGSize, ink: Color) {
        let height = size.height
        let center = size.width / 2
        let left = center - height * 0.30
        let right = center + height * 0.30
        var band = Path()
        band.move(to: CGPoint(x: left, y: height * 0.54))
        band.addQuadCurve(to: CGPoint(x: right, y: height * 0.54),
                          control: CGPoint(x: center, y: height * -0.19))
        band.move(to: CGPoint(x: right, y: height * 0.62))
        band.addQuadCurve(to: CGPoint(x: center + height * 0.04, y: height * 0.89),
                          control: CGPoint(x: right, y: height * 0.89))
        context.stroke(band, with: .color(ink),
                       style: StrokeStyle(lineWidth: height * 0.07, lineCap: .round))
        for x in [left, right] {
            let rect = CGRect(x: x - height * 0.08, y: height * 0.47, width: height * 0.16, height: height * 0.30)
            context.fill(Capsule().path(in: rect), with: .color(ink))
        }
    }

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

/// 会议模式: every several seconds a small double nod, like someone listening. Every
/// mascot does it; it is the one motion that says "in a meeting" without a word.
struct MeetingNod: ViewModifier {
    let enabled: Bool
    let size: CGFloat

    @ViewState private var nods = 0

    func body(content: Content) -> some View {
        content
            .keyframeAnimator(initialValue: 0.0, trigger: nods) { view, dip in
                view.offset(y: enabled ? dip * size : 0)
            } keyframes: { _ in
                CubicKeyframe(0.025, duration: 0.18)
                CubicKeyframe(0, duration: 0.22)
                CubicKeyframe(0.018, duration: 0.16)
                CubicKeyframe(0, duration: 0.26)
            }
            .task(id: enabled) {
                guard enabled else { return }
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled else { return }
                nods += 1
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(Double.random(in: 6...10)))
                    guard !Task.isCancelled else { return }
                    nods += 1
                }
            }
    }
}

/// Used while a task pose is on screen and the meeting still holds notifications.
struct MeetingBadge: View {
    let size: CGFloat

    var body: some View {
        Image(systemName: "bell.slash")
            .font(.system(size: max(9, size * 0.075), weight: .semibold))
            .foregroundStyle(Color(red: 0.79, green: 0.80, blue: 1))
            .shadow(color: .black.opacity(0.85), radius: 0.8, y: 0.5)
            .accessibilityHidden(true)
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
