import AppKit
import SwiftUI

enum BreadTerminalFruit: String, CaseIterable {
    case watermelon, mandarin, lemon, pear, strawberry, plum, grapes

    init(appearance: DesktopMascotAppearance, screen: TerminalScreen) {
        self = switch appearance {
        case .idle where screen == .sleeping || screen == .sleepyPeek: .plum
        case .idle where screen == .meeting: .grapes
        case .idle: .watermelon
        case .working: .mandarin
        case .waiting: .lemon
        case .completed: .pear
        case .failed: .strawberry
        }
    }

    /// A lighter shade of the fruit, so the screen stays legible against the dark glass.
    var ink: Color {
        let rgb = switch self {
        case .watermelon: 0x9CE7C8
        case .mandarin: 0xFFAB63
        case .lemon: 0xFFDB69
        case .pear: 0xCEE978
        case .strawberry: 0xFF7D76
        case .plum: 0x9FBFFF
        case .grapes: 0xD6A7EA
        }
        return Color(red: Double((rgb >> 16) & 255) / 255,
                     green: Double((rgb >> 8) & 255) / 255,
                     blue: Double(rgb & 255) / 255)
    }
}

struct BreadTerminalArtwork {
    let body: NSImage
    let fruits: [BreadTerminalFruit: NSImage]

    init?(load: (String) -> NSImage?) {
        guard let body = load("body") else { return nil }
        self.body = body
        fruits = Dictionary(uniqueKeysWithValues: BreadTerminalFruit.allCases.compactMap { fruit in
            load(fruit.rawValue).map { (fruit, $0) }
        })
    }
}

struct BreadTerminalView: View {
    static let bodyWidthFraction: CGFloat = 0.86

    let artwork: BreadTerminalArtwork
    let appearance: DesktopMascotAppearance
    let size: CGFloat
    let animates: Bool
    let screen: TerminalScreen
    let openEyes: Bool
    let gaze: CGSize
    let tucked: Bool
    let mirrored: Bool
    let fruitTilt: Double

    var body: some View {
        let screen = appearance == .idle ? screen : .normal
        let fruit = BreadTerminalFruit(appearance: appearance, screen: screen)
        let breadWidth = size * Self.bodyWidthFraction
        let breadHeight = breadWidth * artwork.body.size.height / artwork.body.size.width
        let breadTop = size * 0.96 - breadHeight
        let displayHeight = breadHeight * 0.39
        let topperSize = size * (fruit == .grapes ? 0.26 : 0.22)

        ZStack(alignment: .topLeading) {
            Image(nsImage: artwork.body)
                .resizable()
                .interpolation(.high)
                .frame(width: breadWidth, height: breadHeight)
                .overlay {
                    LinearGradient(colors: [.brown.opacity(0.11), .clear, .clear],
                                   startPoint: .top, endPoint: .bottom)
                        .mask(Image(nsImage: artwork.body).resizable())
                }
                .scaleEffect(x: mirrored ? -1 : 1, y: 1)
                .position(x: size / 2, y: breadTop + breadHeight / 2)

            if let topper = artwork.fruits[fruit] {
                Ellipse()
                    .fill(Color(red: 0.30, green: 0.13, blue: 0.04).opacity(0.30))
                    .frame(width: topperSize * 0.58, height: size * 0.024)
                    .blur(radius: size * 0.009)
                    .position(x: size * (mirrored ? 0.34 : 0.66), y: breadTop + breadHeight * 0.085)
                Image(nsImage: topper)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: topperSize, height: topperSize, alignment: .bottom)
                    .scaleEffect(x: mirrored ? -1 : 1, y: 1)
                    .rotationEffect(.degrees(fruitTilt), anchor: .bottom)
                    .position(x: size * (mirrored ? 0.34 : 0.66),
                              y: breadTop + breadHeight * 0.09 - topperSize / 2)
                    .animation(animates ? MascotMotion.settle : nil, value: fruitTilt)
            }

            BreadTerminalDisplay(
                fruit: fruit, screen: screen, height: displayHeight,
                animates: animates, openEyes: openEyes, gaze: gaze, tucked: tucked, mirrored: mirrored
            )
            .frame(width: breadWidth * 0.55, height: displayHeight)
            .position(x: size / 2, y: breadTop + breadHeight * 0.53)
        }
        .frame(width: size, height: size)
        .keyframeAnimator(initialValue: CGFloat(1), trigger: screen == .petted) { view, squash in
            let scale = animates && screen == .petted ? squash : 1
            view.scaleEffect(x: 1 + (1 - scale) * 0.45, y: scale, anchor: .bottom)
        } keyframes: { _ in
            CubicKeyframe(0.93, duration: 0.11)
            SpringKeyframe(1, duration: 0.32, spring: .bouncy)
        }
    }
}

private struct BreadTerminalDisplay: View {
    let fruit: BreadTerminalFruit
    let screen: TerminalScreen
    let height: CGFloat
    let animates: Bool
    let openEyes: Bool
    let gaze: CGSize
    let tucked: Bool
    let mirrored: Bool

    var body: some View {
        switch screen {
        case .drowsy, .sleepyPeek, .pressed, .waking, .dizzy, .petted:
            TerminalInteractionScreen(screen: screen, ink: fruit.ink)
        case .normal, .sleeping, .meeting:
            content.foregroundStyle(fruit.ink)
                .keyframeAnimator(initialValue: CGFloat.zero, trigger: fruit) { view, lift in
                    view.offset(y: animates && fruit == .lemon ? -height * lift : 0)
                } keyframes: { _ in
                    CubicKeyframe(0.14, duration: 0.16)
                    CubicKeyframe(0, duration: 0.22)
                }
        }
    }

    @ViewBuilder private var content: some View {
        switch fruit {
        case .watermelon:
            eyes
                .offset(gaze)
                .animation(animates ? .easeOut(duration: 0.12) : nil, value: gaze)
        case .mandarin:
            if animates {
                TimelineView(.periodic(from: .now, by: 0.55)) { frame in
                    let phase = frame.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.1)
                    prompt(cursorOpacity: phase < 0.55 ? 1 : 0.28)
                }
            } else {
                prompt(cursorOpacity: 1)
            }
        case .lemon:
            Text("?").font(.system(size: height * 0.80, weight: .heavy, design: .rounded))
        case .pear:
            Image(systemName: "checkmark").font(.system(size: height * 0.66, weight: .heavy))
        case .strawberry:
            HStack(spacing: height * 0.14) {
                Circle().frame(width: height * 0.15, height: height * 0.15)
                Text("!").font(.system(size: height * 0.80, weight: .heavy, design: .rounded))
                Circle().frame(width: height * 0.15, height: height * 0.15)
            }
        case .plum, .grapes:
            TerminalInteractionScreen(screen: screen, ink: fruit.ink)
        }
    }

    private var eyes: some View {
        Canvas { context, bounds in
            let centers = tucked ? [mirrored ? 0.29 : 0.71] : [0.29, 0.71]
            let eyeHeight = bounds.height * (openEyes ? (tucked ? 0.40 : 0.50) : 0.11)
            let width = bounds.height * 0.23
            for center in centers {
                let rect = CGRect(x: bounds.width * center - width / 2, y: bounds.height * 0.45 - eyeHeight / 2,
                                  width: width, height: eyeHeight)
                context.fill(Capsule().path(in: rect), with: .color(fruit.ink))
            }
        }
    }

    private func prompt(cursorOpacity: Double) -> some View {
        HStack(alignment: .bottom, spacing: height * 0.10) {
            Image(systemName: "chevron.right")
                .font(.system(size: height * 0.53, weight: .heavy))
            Capsule()
                .frame(width: height * 0.32, height: height * 0.09)
                .opacity(cursorOpacity)
        }
    }
}
