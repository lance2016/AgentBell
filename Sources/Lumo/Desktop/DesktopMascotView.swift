import AppKit
import BellCore
import BellUI
import Observation
import SwiftUI

@MainActor
@Observable
final class DesktopMascotState {
    var status = OverallStatus.idle
    var isVisible = false
    /// Some of it can be seen: not covered by a full-screen app, the screen not locked or
    /// asleep. Animation stops otherwise; nobody would see it.
    var onScreen = true
    var dockEdge: DesktopEdge?
    var size = CGFloat(Entry.defaultDesktopSize)
    var gaze = CGSize.zero
    var watchingPointer = false
    var dragTilt: Double?
    var celebrating = false
    var terminalPressed = false
    var terminalLandings = 0
    var terminalDizzies = 0
    /// Bumped by 戳一戳: a quick wiggle, whichever character.
    var pokes = 0
    var tuckedEdge: DesktopEdge?
    var terminalTucked: Bool { tuckedEdge != nil }
    var terminalPeeking = false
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

/// The desktop pet.
enum DesktopMascot {
    static let name = "LUMI"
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
    /// The pet's drawings in the app bundle; nil when the bundle lacks them.
    @MainActor static let bundled = BreadTerminalArtwork { name in
        Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "DesktopMascot/BreadTerminal")
            .flatMap { NSImage(contentsOf: $0) }
    }
}

struct DesktopMascotView: View {
    let state: DesktopMascotState
    let artwork: BreadTerminalArtwork
    let size: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var blinking = false
    @ViewState private var terminalRest = TerminalScreen.normal
    /// Waking with a start: a hop, played like a landing.
    @ViewState private var wakeHops = 0

    private var moves: Bool { state.isVisible && state.onScreen && !reduceMotion }
    private var canRest: Bool { state.isVisible && state.onScreen && state.appearance == .idle }
    private var shouldRest: Bool {
        canRest && !state.watchingPointer && !state.terminalPressed && state.dragTilt == nil && state.terminalReaction == nil
            && !state.inMeeting && !state.terminalTucked
    }

    private var awake: Bool {
        moves && state.appearance == .idle && state.watchingPointer
    }

    private var terminalScreen: TerminalScreen {
        guard canRest else { return .normal }
        if state.terminalPressed { return .pressed }
        if state.terminalTucked { return .normal }
        if state.inMeeting { return .meeting }
        if terminalRest != .normal { return terminalRest }
        return state.terminalReaction ?? .normal
    }

    private var showsMeetingAction: Bool {
        state.inMeeting && state.appearance == .idle && terminalScreen == .meeting
    }

    private var showsMeetingBadge: Bool { state.inMeeting && !showsMeetingAction }
    private var badgeOnRight: Bool { state.terminalTucked ? state.tuckedEdge == .left : state.dockEdge == .right }

    var body: some View {
        drawing
            .modifier(TerminalLanding(trigger: state.terminalLandings + wakeHops, enabled: moves))
            .modifier(TerminalDizzySway(trigger: state.terminalDizzies, enabled: moves))
        .modifier(PokeWiggle(trigger: state.pokes, enabled: moves))
        .modifier(MeetingNod(enabled: moves && showsMeetingAction && state.dragTilt == nil, size: size))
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
        let celebrate = moves && state.appearance == .completed
        return DesktopMascotDrawing(
            artwork: artwork,
            appearance: state.appearance,
            size: size,
            animates: moves,
            openEyes: !blinking,
            gaze: moves ? state.gaze : .zero,
            terminalScreen: terminalScreen,
            tuckedEdge: state.tuckedEdge,
            fruitTilt: moves ? -(state.dragTilt ?? 0) * 0.75 + terminalScreen.fruitLean : 0
        )
        .scaleEffect(x: moves && state.terminalPressed ? 1.035 : 1,
                     y: moves && state.terminalPressed ? 0.91 : 1, anchor: .bottom)
        .animation(moves ? (state.terminalPressed ? .easeOut(duration: 0.09) : MascotMotion.settle) : nil,
                   value: state.terminalPressed)
        .rotationEffect(.degrees(moves && state.terminalPeeking ? (state.dockEdge == .right ? -4 : 4) : 0), anchor: .bottom)
        .animation(moves ? .easeOut(duration: 0.20) : nil, value: state.terminalPeeking)
        .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
        .rotationEffect(.degrees(reduceMotion ? 0 : state.dragTilt ?? 0))
        // The sprite nearly fills the window. Leave room at the edges while it tilts.
        .scaleEffect(reduceMotion || state.dragTilt == nil ? 1 : 0.94)
        .animation(reduceMotion ? nil : dragAnimation, value: state.dragTilt)
        .keyframeAnimator(initialValue: CGFloat.zero, trigger: state.appearance) { view, lift in
            view.offset(y: celebrate ? -size * lift : 0)
        } keyframes: { _ in
            CubicKeyframe(0.055, duration: 0.14)
            CubicKeyframe(0, duration: 0.22)
        }
        .task(id: RestActivity(available: canRest, resting: shouldRest)) {
            guard canRest else {
                terminalRest = .normal
                return
            }
            do {
                if shouldRest {
                    if terminalRest == .sleepyPeek || terminalRest == .sleeping {
                        terminalRest = .sleeping
                        return
                    }
                    terminalRest = .normal
                    try await Task.sleep(for: .seconds(45))
                    try Task.checkCancellation()
                    if moves {
                        terminalRest = .drowsy
                        try await Task.sleep(for: .milliseconds(320))
                        terminalRest = .normal
                        try await Task.sleep(for: .milliseconds(280))
                    }
                    terminalRest = .sleeping
                } else if terminalRest == .sleeping || terminalRest == .sleepyPeek {
                    if moves && state.watchingPointer && !state.terminalPressed && !state.inMeeting && !state.terminalTucked {
                        terminalRest = .sleepyPeek
                        try await Task.sleep(for: .milliseconds(300))
                    }
                    let animateWake = moves && !state.terminalTucked
                    if animateWake { wakeHops += 1 }
                    terminalRest = animateWake ? .waking : .normal
                    try await Task.sleep(for: .milliseconds(180))
                    try Task.checkCancellation()
                    terminalRest = .normal
                } else {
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

    private var dragAnimation: Animation {
        state.dragTilt == nil ? .spring(duration: 0.32, bounce: 0.35) : .easeOut(duration: 0.12)
    }
}

/// The springs the mascot's motions share, so every one of them comes to rest the same way.
enum MascotMotion {
    /// Back to rest after a hop, a lean or a flinch.
    static let settle = Animation.spring(duration: 0.34, bounce: 0.25)
}

/// Shared with the status guide. Only the live, visible desktop mascot animates.
struct DesktopMascotDrawing: View {
    let artwork: BreadTerminalArtwork
    let appearance: DesktopMascotAppearance
    let size: CGFloat
    var animates = false
    var openEyes = true
    var gaze = CGSize.zero
    var terminalScreen = TerminalScreen.normal
    var tuckedEdge: DesktopEdge?
    var fruitTilt: Double = 0

    var body: some View {
        BreadTerminalView(
            artwork: artwork, appearance: appearance, size: size, animates: animates,
            screen: terminalScreen, openEyes: openEyes, gaze: gaze,
            tuckedEdge: tuckedEdge, fruitTilt: fruitTilt
        )
        .frame(width: size, height: size)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

extension Color {
    /// The green of the terminal's screen.
    static let phosphor = Color(red: 0.72, green: 0.89, blue: 0.51)
}

extension Color {
    /// A failure on the screen.
    static let screenRed = Color(red: 0.94, green: 0.46, blue: 0.42)
}
