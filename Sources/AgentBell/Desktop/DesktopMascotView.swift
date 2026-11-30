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
    /// 会议模式 is on.
    var inMeeting = false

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
    case terminal, nightOwl, fourFiveSix, longAotian

    var id: Self { self }

    var title: String {
        switch self {
        case .terminal: "水果面包终端"
        case .nightOwl: "夜猫子"
        case .fourFiveSix: "四五六"
        case .longAotian: "龙傲天"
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
}

enum DesktopMascotArtwork {
    case terminal(BreadTerminalArtwork)
    case nightOwl(NightOwlArtwork)
    case fourFiveSix(FourFiveSixArtwork)
    case longAotian(LongAotianArtwork)

    var meetingPose: NSImage? {
        switch self {
        case .terminal: nil
        case .nightOwl(let artwork): artwork.meetingPose
        case .fourFiveSix(let artwork): artwork.meetingPose
        case .longAotian(let artwork): artwork.meetingPose
        }
    }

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
        if let terminal = BreadTerminalArtwork(load: { image($0, directory: "DesktopMascot/BreadTerminal") }) {
            artwork[.terminal] = .terminal(terminal)
        }
        if let nightOwl = NightOwlArtwork(load: { image($0, directory: "DesktopMascot/NightOwl") }) {
            artwork[.nightOwl] = .nightOwl(nightOwl)
        }
        if let fourFiveSix = FourFiveSixArtwork(load: { image($0, directory: "DesktopMascot/FourFiveSix") }) {
            artwork[.fourFiveSix] = .fourFiveSix(fourFiveSix)
        }
        if let longAotian = LongAotianArtwork(load: { image($0, directory: "DesktopMascot/LongAotian") }) {
            artwork[.longAotian] = .longAotian(longAotian)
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
            && !state.inMeeting
    }

    private var awake: Bool {
        terminal && moves && state.appearance == .idle && state.watchingPointer
    }

    private var terminalScreen: TerminalScreen {
        guard canRest else { return .normal }
        if state.terminalPressed { return .pressed }
        if state.terminalTucked { return .normal }
        return state.terminalReaction ?? (state.inMeeting ? .meeting : terminalRest)
    }

    private var showsMeetingAction: Bool {
        state.inMeeting && state.appearance == .idle
            && (terminal ? terminalScreen == .meeting : artwork.meetingPose != nil)
    }

    private var showsMeetingBadge: Bool { state.inMeeting && !showsMeetingAction }
    private var badgeOnRight: Bool { state.terminalTucked ? !state.mirrored : state.mirrored }
    private var animatesPose: Bool {
        moves && (state.role != .longAotian || (!state.terminalTucked && state.dragTilt == nil))
    }

    var body: some View {
        Group {
            if terminal {
                drawing
                    .modifier(TerminalLanding(trigger: state.terminalLandings + wakeHops, enabled: moves))
                    .modifier(TerminalDizzySway(trigger: state.terminalDizzies, enabled: moves))
            } else {
                drawing
            }
        }
        .modifier(MeetingNod(enabled: animatesPose && showsMeetingAction && state.dragTilt == nil, size: size))
        .overlay(alignment: badgeOnRight ? .topTrailing : .topLeading) {
            if showsMeetingBadge {
                MeetingBadge(size: size)
                    .padding(size * 0.04)
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : MascotMotion.settle, value: showsMeetingBadge)
    }

    private var drawing: some View {
        DesktopMascotDrawing(
            artwork: artwork,
            appearance: state.appearance,
            size: size,
            animates: animatesPose,
            openEyes: !blinking,
            gaze: awake ? state.gaze : .zero,
            mirrored: state.mirrored,
            terminalScreen: terminalScreen,
            terminalTucked: state.terminalTucked,
            fruitTilt: terminal && moves ? -(state.dragTilt ?? 0) * 0.75 + sleepingDroop : 0,
            inMeeting: state.inMeeting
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

    /// The fruit leans towards the outside shoulder while the terminal sleeps.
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
    var openEyes = true
    var gaze = CGSize.zero
    var mirrored = false
    var terminalScreen = TerminalScreen.normal
    var terminalTucked = false
    var fruitTilt: Double = 0
    var inMeeting = false

    var body: some View {
        Group {
            if inMeeting && appearance == .idle, let meetingPose = artwork.meetingPose {
                sprite(meetingPose)
            } else {
                stateDrawing
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private var stateDrawing: some View {
        switch artwork {
        case .terminal(let art):
            BreadTerminalView(
                artwork: art, appearance: appearance, size: size, animates: animates,
                screen: terminalScreen, openEyes: openEyes, gaze: gaze, tucked: terminalTucked,
                mirrored: mirrored, fruitTilt: fruitTilt
            )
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
        case .longAotian(let art):
            character(art.poses[appearance]) { pose in
                LongAotianMotionView(pose: pose, appearance: appearance, size: size)
            }
        }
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

    private func sprite(_ image: NSImage) -> some View {
        Image(nsImage: image)
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .scaleEffect(x: mirrored ? -1 : 1, y: 1)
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

extension DesktopMascotAppearance {
    /// Status glyphs for the notification bubbles.
    var glyph: [String] {
        switch self {
        case .waiting: ["011100000", "100010000", "000010000", "001100000", "001000000", "000000000", "001000111"]
        case .completed: ["00000001", "00000011", "00000110", "10001100", "11011000", "01110000", "00100000"]
        case .failed: ["11", "11", "11", "11", "00", "11"]
        case .idle, .working: []
        }
    }
}

extension Color {
    /// A failure on the screen.
    static let screenRed = Color(red: 0.94, green: 0.46, blue: 0.42)
}
