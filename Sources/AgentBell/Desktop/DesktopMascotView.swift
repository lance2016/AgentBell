import AppKit
import BellCore
import Observation
import SwiftUI

@MainActor
@Observable
final class DesktopMascotState {
    var status = OverallStatus.idle
    var role = Entry.desktopRole
    var isVisible = false
    /// Some of it can be seen: not covered by a full-screen app, the screen not locked or
    /// asleep. Animation stops otherwise; nobody would see it.
    var onScreen = true
    var mirrored = false
    var size = CGFloat(Entry.defaultDesktopSize)
    var gaze = CGSize.zero
    var watchingPointer = false
    var dragTilt: Double?
    var celebrating = false
    var terminalPressed = false
    var terminalLandings = 0
    var terminalDizzies = 0
    var terminalTucked = false
    var terminalReaction: TerminalScreen?

    var needsAttention: Bool {
        switch status {
        case .waiting, .failed: true
        case .idle, .working: false
        }
    }

    var appearance: DesktopMascotAppearance {
        switch status {
        case .idle: celebrating ? .completed : .idle
        case .working: celebrating ? .completed : .working
        case .waiting: .waiting
        case .failed: .failed
        }
    }
}

enum DesktopMascotRole: String, CaseIterable, Identifiable {
    case terminal, nightOwl, fourFiveSix

    var id: Self { self }

    var title: String {
        switch self {
        case .terminal: "粘土小终端"
        case .nightOwl: "夜猫子"
        case .fourFiveSix: "四五六"
        }
    }
}

enum DesktopMascotAppearance: String, CaseIterable, Identifiable {
    case idle, working, waiting, completed, failed

    var id: Self { self }

    var title: String {
        switch self {
        case .idle: "待机"
        case .working: "工作中"
        case .waiting: "等你确认"
        case .completed: "已完成"
        case .failed: "出错"
        }
    }

    var explanation: String {
        switch self {
        case .idle: "当前没有会话正在处理任务"
        case .working: "Claude 正在处理任务"
        case .waiting: "有操作等你确认"
        case .completed: "刚完成一轮任务"
        case .failed: "有会话需要检查"
        }
    }

    /// Solid, the middle of the gradient it replaced: a lamp, not a glowing gem.
    var lampColor: Color {
        switch self {
        case .idle: Self.color(0xE1CEB4)
        case .working: Self.color(0x5CA9E5)
        case .waiting: Self.color(0xF3B353)
        case .completed: Self.color(0x70BE89)
        case .failed: Self.color(0xE7796E)
        }
    }

    private static func color(_ hex: Int) -> Color {
        Color(red: Double((hex >> 16) & 0xFF) / 255,
              green: Double((hex >> 8) & 0xFF) / 255,
              blue: Double(hex & 0xFF) / 255)
    }
}

enum DesktopMascotArtwork {
    case terminal(body: NSImage, leftEye: NSImage, rightEye: NSImage)
    case nightOwl(NightOwlArtwork)
    case fourFiveSix(FourFiveSixArtwork)

    @MainActor static func bundled(for role: DesktopMascotRole) -> Self? {
        bundledArtwork[role] ?? bundledArtwork[.terminal]
    }

    @MainActor static var availableRoles: [DesktopMascotRole] {
        DesktopMascotRole.allCases.filter { bundledArtwork[$0] != nil }
    }

    @MainActor private static let bundledArtwork: [DesktopMascotRole: Self] = {
        func image(_ name: String, directory: String = "DesktopMascot") -> NSImage? {
            Bundle.main.url(forResource: name, withExtension: "png", subdirectory: directory)
                .flatMap { NSImage(contentsOf: $0) }
        }

        var artwork: [DesktopMascotRole: Self] = [:]
        if let body = image("Body"), let leftEye = image("EyeLeft"), let rightEye = image("EyeRight") {
            artwork[.terminal] = .terminal(body: body, leftEye: leftEye, rightEye: rightEye)
        }
        if let nightOwl = NightOwlArtwork(load: { image($0, directory: "DesktopMascot/NightOwl") }) {
            artwork[.nightOwl] = .nightOwl(nightOwl)
        }
        if let fourFiveSix = FourFiveSixArtwork(load: { image($0, directory: "DesktopMascot/FourFiveSix") }) {
            artwork[.fourFiveSix] = .fourFiveSix(fourFiveSix)
        }
        return artwork
    }()
}

struct DesktopMascotView: View {
    let state: DesktopMascotState
    let artwork: DesktopMascotArtwork
    let size: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var blinking = false
    @ViewState private var terminalRest = TerminalScreen.normal
    /// Waking with a start: a hop, played like a landing.
    @ViewState private var wakeHops = 0

    private var terminal: Bool {
        if case .terminal = artwork { return true }
        return false
    }

    private var moves: Bool { state.isVisible && state.onScreen && !reduceMotion }
    private var canRest: Bool { terminal && state.isVisible && state.onScreen && state.appearance == .idle }
    private var shouldRest: Bool {
        canRest && !state.watchingPointer && !state.terminalPressed && state.dragTilt == nil && state.terminalReaction == nil
    }

    private var awake: Bool {
        terminal && moves && state.appearance == .idle && state.watchingPointer
    }

    private var terminalScreen: TerminalScreen {
        guard canRest else { return .normal }
        if state.terminalPressed { return .pressed }
        if state.terminalTucked { return .normal }
        return state.terminalReaction ?? terminalRest
    }

    var body: some View {
        if terminal {
            drawing
                .modifier(TerminalLanding(trigger: state.terminalLandings + wakeHops, enabled: moves))
                .modifier(TerminalDizzySway(trigger: state.terminalDizzies, enabled: moves))
        } else {
            drawing
        }
    }

    private var drawing: some View {
        DesktopMascotDrawing(
            artwork: artwork,
            appearance: state.appearance,
            size: size,
            animates: moves,
            openEyes: awake && !blinking,
            gaze: awake ? state.gaze : .zero,
            mirrored: state.mirrored,
            terminalScreen: terminalScreen,
            terminalTucked: state.terminalTucked,
            antennaAngle: terminal && moves ? -(state.dragTilt ?? 0) * 0.75 + sleepingDroop : 0
        )
        .scaleEffect(x: terminal && moves && state.terminalPressed ? 1.035 : 1,
                     y: terminal && moves && state.terminalPressed ? 0.91 : 1, anchor: .bottom)
        .animation(moves ? (state.terminalPressed ? .easeOut(duration: 0.09) : MascotMotion.settle) : nil,
                   value: state.terminalPressed)
        .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
        .rotationEffect(.degrees(reduceMotion ? 0 : state.dragTilt ?? 0))
        // The sprite nearly fills the window. Leave room at the edges while it tilts.
        .scaleEffect(reduceMotion || state.dragTilt == nil ? 1 : 0.94)
        .animation(reduceMotion ? nil : dragAnimation, value: state.dragTilt)
        .offset(y: !reduceMotion && state.appearance == .completed ? 0.8 : 0)
        .animation(reduceMotion ? nil : MascotMotion.settle, value: state.appearance == .completed)
        .task(id: RestActivity(available: canRest, resting: shouldRest)) {
            guard canRest else {
                terminalRest = .normal
                return
            }
            do {
                if shouldRest {
                    if terminalRest == .waking { terminalRest = .normal }
                    try await Task.sleep(for: .seconds(45))
                    try Task.checkCancellation()
                    terminalRest = .sleeping
                } else if terminalRest != .normal {
                    if moves { wakeHops += 1 }
                    terminalRest = moves ? .waking : .normal
                    try await Task.sleep(for: .milliseconds(180))
                    try Task.checkCancellation()
                    terminalRest = .normal
                }
            } catch { }
        }
        .task(id: awake) {
            blinking = false
            guard awake else { return }
            do {
                while !Task.isCancelled {
                    try await Task.sleep(for: .milliseconds(Int.random(in: 4500...8500)))
                    blinking = true
                    try await Task.sleep(for: .milliseconds(100))
                    blinking = false
                }
            } catch {
                blinking = false
            }
        }
    }

    private struct RestActivity: Equatable {
        let available: Bool
        let resting: Bool
    }

    /// Outward from the screen, so the antenna leans the way the sprite faces.
    private var sleepingDroop: Double {
        guard terminalScreen == .sleeping else { return 0 }
        return state.mirrored ? -TerminalScreen.sleepingDroop : TerminalScreen.sleepingDroop
    }

    private var dragAnimation: Animation {
        state.dragTilt == nil ? .spring(duration: 0.32, bounce: 0.35) : .easeOut(duration: 0.12)
    }
}

/// The springs the mascots share, so every one of them comes to rest the same way.
enum MascotMotion {
    /// Back to rest after a hop, a lean or a flinch.
    static let settle = Animation.spring(duration: 0.34, bounce: 0.25)
}

/// Shared with the status guide. Only the live, visible desktop mascot animates.
struct DesktopMascotDrawing: View {
    let artwork: DesktopMascotArtwork
    let appearance: DesktopMascotAppearance
    let size: CGFloat
    var animates = false
    var openEyes = false
    var gaze = CGSize.zero
    var mirrored = false
    var terminalScreen = TerminalScreen.normal
    var terminalTucked = false
    var antennaAngle: Double = 0

    var body: some View {
        Group {
            switch artwork {
            case let .terminal(body, leftEye, rightEye):
                terminal(body: body, leftEye: leftEye, rightEye: rightEye)
            case .nightOwl(let art):
                character(art.poses[appearance]) { pose in
                    NightOwlMotionView(artwork: art, pose: pose, appearance: appearance, size: size)
                }
            case .fourFiveSix(let art):
                if let pose = art.poses[appearance] {
                    FourFiveSixMotionView(
                        pose: pose, artwork: art, appearance: appearance, size: size,
                        animates: animates
                    )
                    .id(animates)
                    .id(appearance)
                }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func character<Motion: View>(_ pose: NSImage?, @ViewBuilder motion: (NSImage) -> Motion) -> some View {
        if let pose {
            if animates {
                motion(pose)
                    .id(appearance)
                    .scaleEffect(x: mirrored ? -1 : 1, y: 1)
            } else {
                sprite(pose)
            }
        }
    }

    private func terminal(body: NSImage, leftEye: NSImage, rightEye: NSImage) -> some View {
        let tipHeight = size * 0.26
        let stem = UnitPoint(x: mirrored ? 0.46 : 0.54, y: 0.26)
        return ZStack(alignment: .topLeading) {
            sprite(body).mask(alignment: .bottom) {
                Rectangle().frame(width: size, height: size - tipHeight)
            }
            ZStack(alignment: .topLeading) {
                sprite(body).mask(alignment: .top) {
                    Rectangle().frame(width: size, height: tipHeight)
                }
                Ellipse()
                    .fill(appearance.lampColor)
                    .overlay { Ellipse().strokeBorder(.black.opacity(0.12), lineWidth: size * 0.009) }
                    .frame(width: size * 0.191, height: size * 0.185)
                    .position(x: size * (mirrored ? 0.316 : 0.684), y: size * 0.108)
            }
            .rotationEffect(.degrees(antennaAngle), anchor: stem)
            .animation(.spring(duration: 0.34, bounce: 0.38), value: antennaAngle)
            if appearance == .idle && terminalScreen != .normal {
                TerminalInteractionScreen(screen: terminalScreen)
                    .frame(width: size * 0.48, height: size * 0.245)
                    .position(x: size * (mirrored ? 0.403 : 0.597), y: size * 0.608)
            } else if appearance == .idle && (openEyes || terminalTucked) {
                ZStack {
                    if !terminalTucked { sprite(leftEye) }
                    sprite(rightEye)
                }
                .offset(gaze)
                .animation(.easeOut(duration: 0.15), value: gaze)
            } else {
                screen
                    .position(x: size * (mirrored ? 0.403 : 0.597), y: size * 0.608)
            }
        }
    }

    private func sprite(_ image: NSImage) -> some View {
        Image(nsImage: image)
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .scaleEffect(x: mirrored ? -1 : 1, y: 1)
    }

    private var screen: some View {
        Group {
            if appearance == .working {
                DesktopBinaryRain(animated: animates)
            } else {
                DesktopScreenSymbol(appearance: appearance)
            }
        }
        .frame(width: size * 0.48, height: size * 0.245)
    }
}

extension Color {
    /// The green of the terminal's screen.
    static let phosphor = Color(red: 0.72, green: 0.89, blue: 0.51)
}

/// The screen's pixel type: rows of "1" and "0", centred and scaled to fit.
enum PixelGlyph {
    static func path(_ rows: [String], in size: CGSize) -> Path {
        var pixels = Path()
        guard let width = rows.first?.count else { return pixels }
        let unit = min(size.width * 0.78 / CGFloat(width), size.height * 0.82 / CGFloat(rows.count))
        let x = (size.width - CGFloat(width) * unit) / 2
        let y = (size.height - CGFloat(rows.count) * unit) / 2
        for (row, line) in rows.enumerated() {
            for (column, pixel) in line.enumerated() where pixel == "1" {
                pixels.addRect(CGRect(x: x + CGFloat(column) * unit, y: y + CGFloat(row) * unit,
                                      width: unit, height: unit))
            }
        }
        return pixels
    }
}

private struct DesktopScreenSymbol: View {
    let appearance: DesktopMascotAppearance

    var body: some View {
        Canvas { context, size in
            let phosphor = Color.phosphor
            if appearance == .idle {
                var eyes = Path()
                for center in [0.30, 0.70] {
                    let x = center * size.width
                    let y = size.height * 0.48
                    let radius = size.width * 0.10
                    eyes.move(to: CGPoint(x: x - radius, y: y))
                    eyes.addQuadCurve(to: CGPoint(x: x + radius, y: y),
                                      control: CGPoint(x: x, y: y + radius * 1.6))
                }
                context.stroke(eyes, with: .color(phosphor),
                               style: StrokeStyle(lineWidth: size.height * 0.14, lineCap: .round))
                return
            }

            let rows: [String] = switch appearance {
            case .waiting: ["011100000", "100010000", "000010000", "001100000", "001000000", "000000000", "001000111"]
            case .completed: ["00000001", "00000011", "00000110", "10001100", "11011000", "01110000", "00100000"]
            case .failed: ["11", "11", "11", "11", "00", "11"]
            case .idle, .working: []
            }
            let ink = appearance == .failed ? Color(red: 0.94, green: 0.46, blue: 0.42) : phosphor
            context.fill(PixelGlyph.path(rows, in: size), with: .color(ink))
        }
    }
}
