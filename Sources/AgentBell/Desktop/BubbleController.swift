import AppKit
import BellCore
import Observation
import SwiftUI

/// The bubbles beside the desktop icon. They say what the system notifications say; a
/// click goes back to the session's terminal, or opens what the notice is about. How
/// long each stays comes from its kind (`Notice.Kind.bubbleLifetime`): a fading one
/// counts only while it is on screen, you are at the computer and the pointer is not
/// resting on it; a
/// reminder stays until put away, or put off with 稍后提醒.
@MainActor
final class BubbleController {
    var onOpen: ((String) -> Void)?
    /// Bubbles pushed out by ones that matter more; the notifier says them another way.
    var onEvict: (([Notice]) -> Void)?
    /// Whatever is on screen changed; the mascot follows a 做完 bubble.
    var onChange: (() -> Void)?
    /// A snoozed bubble goes through the same privacy, meeting and fallback rules again.
    var onSnooze: ((Notice) -> Void)?
    /// Settings › 通知 can turn the bubbles off.
    var enabled = true { didSet { if !enabled { clear() } } }
    var iconVisible = false { didSet { if !iconVisible { clear() } } }
    /// 会议模式: out of sight and quiet until it ends; what is up then shows again.
    var paused = false { didSet { if paused != oldValue { render() } } }

    var role: DesktopMascotRole

    private let icon: NSWindow
    private let panel: NSPanel
    private let hosting: FirstClickHostingView<BubbleStack>
    private var queue = BubbleQueue()
    private var showsAll = false
    private var expiry: [String: Task<Void, Never>] = [:]
    private var hardExpiry: [String: Task<Void, Never>] = [:]
    /// Seconds of attention each fading bubble still has.
    private var remaining: [String: TimeInterval] = [:]
    private var shownTail: HorizontalEdge?
    private let anchor = BubbleAnchor()

    /// No key or pointer event for this long and the user counts as away.
    private static let awayAfter: TimeInterval = 30

    init(icon: NSWindow, role: DesktopMascotRole) {
        self.role = role
        self.icon = icon
        panel = NSPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = Entry.desktopCollectionBehavior(hidesOverFullScreen: Entry.hidesOverFullScreen)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        hosting = FirstClickHostingView(rootView: BubbleStack(
            items: [], shown: [], showsAll: false, tail: .trailing, anchor: anchor, toggle: {}, open: { _ in }, close: { _ in }, snooze: { _ in },
            hover: { _, _ in }
        ))
        panel.contentView = hosting
    }

    @discardableResult
    func apply(_ changes: Notices.Changes) -> BubbleOffer {
        for id in changes.withdraw {
            forget(id)
        }
        guard enabled && iconVisible else { return BubbleOffer() }
        let evicted = queue.apply(changes)
        for notice in evicted { forget(notice.id) }
        // The router handles new arrivals separately; only previously accepted
        // reminders need a second chance when a later bubble pushes them out.
        let arriving = Set(changes.post.map(\.id))
        let previousEvictions = evicted.filter { !arriving.contains($0.id) }
        if !previousEvictions.isEmpty { onEvict?(previousEvictions) }
        for notice in changes.post {
            if let lifetime = notice.kind.bubbleLifetime, queue.items.contains(where: { $0.id == notice.id }) {
                schedule(notice.id, after: lifetime)
                if let maxAge = notice.kind.maxQueuedAge { limitAge(notice.id, to: maxAge) }
            }
        }
        render()

        // Check our windows, not just whether there was recent input somewhere.
        guard !paused, panel.isVisible, icon.occlusionState.contains(.visible),
              let screen = icon.screen else { return BubbleOffer() }
        let accepted = arriving.intersection(queue.items.map(\.id))
        guard panel.occlusionState.contains(.visible), Self.userIsActive,
              screen.frame.contains(NSEvent.mouseLocation)
        else { return BubbleOffer(accepted: accepted) }
        return BubbleOffer(accepted: accepted, presented: accepted.intersection(queue.shown(all: showsAll).map(\.id)))
    }

    /// Counts down only the seconds it is on screen and the user is at the computer:
    /// one folded away behind another waits its turn.
    private func schedule(_ id: String, after seconds: TimeInterval) {
        expiry[id]?.cancel()
        remaining[id] = seconds
        expiry[id] = Task { [weak self] in
            while (self?.remaining[id] ?? 0) > 0 {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                if Self.userIsActive, self?.isShown(id) == true { self?.remaining[id]? -= 1 }
            }
            self?.remove(id)
        }
    }

    private func limitAge(_ id: String, to age: TimeInterval) {
        guard hardExpiry[id] == nil else { return }
        hardExpiry[id] = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(age)) } catch { return }
            self?.remove(id)
        }
    }

    /// Reading a bubble stops its clock; leaving it gives a few more seconds.
    private func hover(_ notice: Notice, inside: Bool) {
        guard notice.kind.bubbleLifetime != nil, queue.items.contains(where: { $0.id == notice.id }) else { return }
        if inside {
            expiry.removeValue(forKey: notice.id)?.cancel()
        } else {
            schedule(notice.id, after: max(remaining[notice.id] ?? 0, BubbleQueue.lingerAfterHover))
        }
    }

    /// Hand it back to the common router so hiding the desktop doesn't drop a snooze.
    private func snooze(_ notice: Notice) {
        remove(notice.id)
        onSnooze?(notice)
    }

    /// Not hidden for a meeting, and not folded away behind the lead.
    private func isShown(_ id: String) -> Bool {
        !paused && queue.shown(all: showsAll).contains { $0.id == id }
    }

    /// Bubbles someone can see, folded or not; a meeting keeps them out of sight.
    var hasShownBubbles: Bool { !paused && !queue.items.isEmpty }

    /// Puts every bubble away at once, as their × buttons would one by one.
    func dismissAll() { clear() }

    /// Goes onto full-screen Spaces with the icon, or stays off them with it.
    var collectionBehavior: NSWindow.CollectionBehavior {
        get { panel.collectionBehavior }
        set { panel.collectionBehavior = newValue }
    }

    /// A 做完 bubble someone can see.
    var showsDone: Bool {
        !paused && queue.shown(all: showsAll).contains { $0.kind == .done }
    }

    static var userIsActive: Bool {
        // ~0 is kCGAnyInputEventType: any key, pointer or scroll event.
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!) < awayAfter
    }

    func containsPointer(_ pointer: CGPoint) -> Bool {
        !paused && panel.isVisible && panel.frame.contains(pointer)
    }

    /// Follows the icon while it is dragged or changes shape; the tail turns round when
    /// the icon crosses the middle of the screen.
    func reposition() {
        guard panel.isVisible else { return }
        if tail != shownTail { render() } else { place() }
    }

    /// The side of the bubbles the icon is on.
    private var tail: HorizontalEdge {
        guard let screen = icon.screen ?? NSScreen.main else { return .trailing }
        return DesktopPlacement.bubblesGoLeft(icon: icon.frame, visible: screen.visibleFrame) ? .trailing : .leading
    }

    private func remove(_ id: String) {
        forget(id)
        queue.remove(id)
        render()
    }

    /// Its clock, once it is gone.
    private func forget(_ id: String) {
        expiry.removeValue(forKey: id)?.cancel()
        hardExpiry.removeValue(forKey: id)?.cancel()
        remaining.removeValue(forKey: id)
    }

    private func clear() {
        expiry.values.forEach { $0.cancel() }
        expiry = [:]
        hardExpiry.values.forEach { $0.cancel() }
        hardExpiry = [:]
        remaining = [:]
        queue = BubbleQueue()
        render()
    }

    private func render() {
        defer { onChange?() }
        if queue.items.count < 2 { showsAll = false }
        guard !queue.items.isEmpty, !paused else {
            hide()
            return
        }
        hosting.rootView = BubbleStack(
            items: queue.items,
            shown: queue.shown(all: showsAll),
            showsAll: showsAll,
            tail: tail,
            anchor: anchor,
            toggle: { [weak self] in
                guard let self else { return }
                self.showsAll.toggle()
                self.render()
            },
            open: { [weak self] notice in
                self?.remove(notice.id)
                self?.onOpen?(notice.session)
            },
            close: { [weak self] notice in self?.remove(notice.id) },
            snooze: { [weak self] notice in self?.snooze(notice) },
            hover: { [weak self] notice, inside in self?.hover(notice, inside: inside) }
        )
        shownTail = tail
        place()
        show()
    }

    /// Fades in, so a bubble arrives instead of popping up.
    private func show() {
        if !panel.isVisible { panel.alphaValue = 0 }
        panel.ignoresMouseEvents = false
        panel.orderFrontRegardless()
        if panel.alphaValue < 1 { fade(to: 1, duration: 0.15) }
    }

    /// Fades out; a bubble that arrives meanwhile cancels the hiding.
    private func hide() {
        guard panel.isVisible else { return }
        panel.ignoresMouseEvents = true
        fade(to: 0, duration: 0.2) { [weak self] in
            guard let self, self.paused || self.queue.items.isEmpty else { return }
            self.panel.orderOut(nil)
        }
    }

    private func fade(to alpha: CGFloat, duration: TimeInterval, then done: (@MainActor @Sendable () -> Void)? = nil) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            panel.alphaValue = alpha
            done?()
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = alpha
        } completionHandler: {
            MainActor.assumeIsolated { done?() }
        }
    }

    private func place() {
        guard let screen = icon.screen ?? NSScreen.main else { return }
        let size = hosting.fittingSize
        let artworkInset = role == .terminal ? icon.frame.height * (1 - BreadTerminalView.bodyWidthFraction) / 2 : 0
        let layout = DesktopPlacement.bubbleLayout(
            size: size, icon: icon.frame, visible: screen.visibleFrame,
            artworkInset: artworkInset, shadowMargin: BubbleStack.margin
        )
        anchor.tailLevel = layout.tailLevel
        panel.setFrame(layout.frame, display: true)
    }
}

@MainActor @Observable
private final class BubbleAnchor {
    var tailLevel: CGFloat = 0
}

private struct BubbleStack: View {
    /// Room for the cards' shadow inside the transparent panel.
    static let margin: CGFloat = 7

    let items: [Notice]
    /// Every one when opened out, else the lead alone.
    let shown: [Notice]
    let showsAll: Bool
    /// The side the robot is on; the top card's tail points there.
    let tail: HorizontalEdge
    let anchor: BubbleAnchor
    let toggle: () -> Void
    let open: (Notice) -> Void
    let close: (Notice) -> Void
    let snooze: (Notice) -> Void
    let hover: (Notice, Bool) -> Void

    var body: some View {
        VStack(spacing: 8) {
            ForEach(shown, id: \.id) { notice in
                BubbleCard(notice: notice, tail: tail,
                           tailCenter: notice.id == shown.first?.id ? anchor.tailLevel - Self.margin : nil,
                           open: { open(notice) }, close: { close(notice) },
                           snooze: { snooze(notice) }, hover: { hover(notice, $0) })
            }
            if items.count > 1 {
                Button(action: toggle) {
                    Label(
                        showsAll ? "收起其他提醒" : "另有 \(items.count - 1) 条提醒",
                        systemImage: showsAll ? "chevron.up" : "chevron.down"
                    )
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .frame(height: 24)
                    // The bubbles' own backdrop: a system button turns flat grey in this
                    // panel, which never becomes key, and reads as a hole in the desktop.
                    .background(
                        ZStack {
                            BubbleMaterial()
                            Color(nsColor: .textBackgroundColor).opacity(0.88)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    )
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(BellLayout.hairline, lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .padding(tail == .trailing ? .trailing : .leading, BubbleShape.tailWidth)
                .frame(width: BubbleCard.width, alignment: .trailing)
            }
        }
        .padding(Self.margin)
    }
}
