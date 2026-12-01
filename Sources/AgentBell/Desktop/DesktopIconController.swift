import AppKit
import BellCore
import SwiftUI

enum DesktopMascotSize: Int, CaseIterable {
    case small = 96
    case medium = 160
    case large = 280

    // Interpret values saved by the previous slider as size presets as well.
    init(storedPoints: Int) {
        switch storedPoints {
        case ..<112: self = .small
        case ..<176: self = .medium
        default: self = .large
        }
    }

    var title: String {
        switch self {
        case .small: "小"
        case .medium: "中"
        case .large: "大"
        }
    }
}

/// The two ways into AgentBell. Both default to on, and Settings keeps at least one on.
enum Entry {
    static let menuBarKey = "entry.menuBar"
    static let desktopKey = "entry.desktop"
    static let desktopSizeKey = "entry.desktopSize"
    static let desktopRoleKey = "entry.desktopRole"
    static let defaultDesktopRole = DesktopMascotRole.terminal
    static let defaultDesktopSize = DesktopMascotSize.small.rawValue

    static var desktopSize: Int {
        let stored = UserDefaults.standard.object(forKey: desktopSizeKey) as? Int ?? defaultDesktopSize
        return DesktopMascotSize(storedPoints: stored).rawValue
    }

    static var desktopRole: DesktopMascotRole {
        UserDefaults.standard.string(forKey: desktopRoleKey)
            .flatMap(DesktopMascotRole.init(rawValue:)) ?? defaultDesktopRole
    }

    static var menuBar: Bool { UserDefaults.standard.object(forKey: menuBarKey) as? Bool ?? true }
    static var desktop: Bool { UserDefaults.standard.object(forKey: desktopKey) as? Bool ?? true }
}

/// Never takes the keyboard: a click on the icon leaves the terminal focused.
private final class IconPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The terminal mascot floating on the desktop, with session status on its screen. Dragged
/// anywhere, it stays where it was left; a click goes to the session behind what it shows.
@MainActor
final class DesktopIconController: NSObject {
    var onClick: ((MascotClick) -> Void)?
    var openWindow: (() -> Void)?
    var openSettings: (() -> Void)?
    var openSession: ((String) -> Void)?
    var checkForUpdates: (() -> Void)?
    let bubbles: BubbleController

    private let store: SessionStore
    private static let frameName = "DesktopIcon"
    private static let dockKey = "desktopIcon.dock"
    private let panel: IconPanel
    private let mouse = IconMouseView()
    private let mascot = DesktopMascotState()
    private lazy var hosting = NSHostingView(rootView: DesktopIconView(state: mascot))
    private var dock: Dock?
    private var expanded = false
    private var hoverTarget: Bool?
    private var hoverTask: Task<Void, Never>?

    private struct Dock {
        let edge: DesktopEdge
        let display: UInt32
    }
    private var positionReference = CGRect.zero
    /// The 完成 look's own clock, for a round no 做完 bubble shows.
    private var celebration: Task<Void, Never>?
    private var showedDone = false
    private var terminalReaction: Task<Void, Never>?
    private var gazeReturn: Task<Void, Never>?
    private var terminalPointer = TerminalPointerGesture()
    private var previousRoundStates: [String: RoundState] = [:]
    private var globalPointerMonitor: Any?
    private var localPointerMonitor: Any?

    init(store: SessionStore) {
        let side = CGFloat(Entry.desktopSize)
        let size = NSSize(width: side, height: side)
        panel = IconPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.isFloatingPanel = true
        panel.acceptsMouseMovedEvents = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        // Left unset, the window server decides per pixel and lets clicks through wherever
        // it sees transparency. On macOS 26 it sees almost none of the SwiftUI drawing, so
        // the mascot took the pointer only in a small patch. The whole square is the icon.
        panel.ignoresMouseEvents = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        bubbles = BubbleController(icon: panel, role: Entry.desktopRole)
        self.store = store
        super.init()

        mascot.size = side
        mouse.frame = NSRect(origin: .zero, size: size)
        mouse.wantsLayer = true
        mouse.layer?.masksToBounds = true
        mouse.addSubview(hosting)
        mouse.onClick = { [weak self] in
            guard let self else { return }
            self.onClick?(PanelLayout.mascotClick(self.store.liveSessions, celebrating: self.mascot.appearance == .completed))
        }
        mouse.onMoved = { [weak self] in self?.bubbles.reposition() }
        bubbles.onChange = { [weak self] in self?.bubblesChanged() }
        mouse.onDragStarted = { [weak self] in self?.undockForDrag() }
        mouse.onDropped = { [weak self] shaken in
            guard let self else { return }
            self.finishDrag()
            guard self.mascot.role == .terminal else { return }
            self.mascot.terminalLandings += 1
            if shaken { self.playDizzy() }
        }
        mouse.onPressChanged = { [weak self] pressed in
            guard let self, self.mascot.role == .terminal else { return }
            self.mascot.terminalPressed = pressed
            if pressed { self.resetStroke() }
        }
        mouse.makeMenu = { [weak self] in self?.makeMenu() }
        mouse.onPointer = { [weak self] in self?.pointerMoved() }
        mouse.onPointerSample = { [weak self] time in self?.observeTerminalPointer(at: time) }
        mouse.onDragTilt = { [weak self] tilt in
            self?.mascot.dragTilt = tilt
            self?.updateGaze()
        }
        mouse.setAccessibilityElement(true)
        mouse.setAccessibilityRole(.button)
        panel.contentView = mouse
        placeAtStart(size: size)
        NotificationCenter.default.addObserver(
            self, selector: #selector(screensChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(occlusionChanged), name: NSWindow.didChangeOcclusionStateNotification, object: panel
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(reduceMotionChanged),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil
        )
        observe(store)
        observeMeeting()
    }

    /// 会议模式 shows on the mascot, and keeps the bubbles out of sight.
    private func observeMeeting() {
        let on = withObservationTracking {
            MeetingMode.shared.isOn
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeMeeting() }
        }
        mascot.inMeeting = on
        bubbles.paused = on
        updatePresentation()
    }

    func setVisible(_ visible: Bool) {
        guard visible != panel.isVisible else { return }
        mascot.isVisible = visible
        if visible {
            panel.orderFrontRegardless()
            updatePointerMonitoring()
            updatePresentation()
        } else {
            stopPointerMonitoring()
            cancelHover()
            cancelTerminalReaction()
            resetStroke()
            expanded = false
            mouse.resetDrag()
            mascot.dragTilt = nil
            mascot.gaze = .zero
            mascot.watchingPointer = false
            stopCelebration()
            panel.orderOut(nil)
            layoutDock()
        }
        bubbles.iconVisible = visible
    }

    func applyNotices(_ changes: Notices.Changes) {
        bubbles.apply(changes)
    }

    func applyRole(_ role: DesktopMascotRole) {
        if mascot.role != role {
            mascot.terminalPressed = false
            cancelTerminalReaction()
            resetStroke()
        }
        mascot.role = role
        bubbles.role = role
        layoutDock()
        updatePointerMonitoring()
    }

    /// The mascot looks 完成 while a 做完 bubble is on screen. With none to show, as
    /// with the bubbles off or the terminal already in front, as long as one would last.
    private func startCelebration() {
        celebration?.cancel()
        celebration = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(Notice.Kind.done.bubbleLifetime ?? 12))
            } catch {
                return // A new round replaced this one, or the icon was hidden.
            }
            self?.celebration = nil
            self?.updateCelebrating()
        }
        updateCelebrating()
    }

    private func stopCelebration() {
        celebration?.cancel()
        celebration = nil
        mascot.celebrating = false
    }

    /// A 做完 bubble put away, opened or faded ends the look with it, clock or not.
    private func bubblesChanged() {
        let showsDone = bubbles.showsDone
        if showedDone && !showsDone {
            celebration?.cancel()
            celebration = nil
        }
        showedDone = showsDone
        updateCelebrating()
    }

    private func updateCelebrating() {
        let on = mascot.isVisible && (celebration != nil || bubbles.showsDone)
        guard on != mascot.celebrating else { return }
        mascot.celebrating = on
        updatePresentation()
    }

    /// The pointer is watched everywhere only while something follows it: the terminal's
    /// eyes, which Reduce Motion keeps still, or a docked icon sliding out under it.
    private func updatePointerMonitoring() {
        let eyesFollow: Bool
        if case .terminal = DesktopMascotArtwork.bundled(for: mascot.role) {
            eyesFollow = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        } else {
            eyesFollow = false
        }
        let wanted = mascot.isVisible && (dock != nil || eyesFollow)
        if wanted, globalPointerMonitor == nil { startPointerMonitoring() }
        if !wanted, globalPointerMonitor != nil { stopPointerMonitoring() }
    }

    private func startPointerMonitoring() {
        globalPointerMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
            MainActor.assumeIsolated { self?.pointerMoved() }
        }
        localPointerMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
            MainActor.assumeIsolated { self?.pointerMoved() }
            return event
        }
    }

    private func stopPointerMonitoring() {
        if let globalPointerMonitor { NSEvent.removeMonitor(globalPointerMonitor) }
        if let localPointerMonitor { NSEvent.removeMonitor(localPointerMonitor) }
        globalPointerMonitor = nil
        localPointerMonitor = nil
    }

    private func updateGaze() {
        guard mascot.isVisible else { return }
        let pointer = NSEvent.mouseLocation
        if !panel.frame.contains(pointer) { resetStroke() }
        let canWatch = terminalCanReact && !mascot.inMeeting
        // The panel crops the sprite at the edge, but the eye still lives in the full sprite.
        let frame = hosting.frame.offsetBy(dx: panel.frame.minX, dy: panel.frame.minY)
        let edge = mascot.terminalTucked ? dock?.edge : nil
        let offset = canWatch ? DesktopPlacement.mascotGaze(pointer: pointer, icon: frame, tuckedAt: edge) : .zero
        let watching = canWatch && (offset != .zero || panel.frame.contains(pointer))
        let gaze = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? .zero : offset
        if watching != mascot.watchingPointer { mascot.watchingPointer = watching }
        if watching || !canWatch || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            gazeReturn?.cancel()
            gazeReturn = nil
            if gaze != mascot.gaze { mascot.gaze = gaze }
        } else if mascot.gaze != .zero && gazeReturn == nil {
            gazeReturn = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(edge == nil ? 180 : 460)) } catch { return }
                self?.mascot.gaze = .zero
                self?.gazeReturn = nil
            }
        }
    }

    func applySize(_ points: Int) {
        let side = CGFloat(points)
        guard side != mascot.size else { return }
        let size = NSSize(width: side, height: side)
        mascot.size = side
        if dock != nil {
            screensChanged()
        } else {
            let frame = panel.frame
            let updated = (panel.screen ?? screenContaining(frame) ?? NSScreen.main).map {
                DesktopPlacement.resizedIcon(positionReference, to: size, visible: $0.visibleFrame)
            } ?? NSRect(origin: frame.origin, size: size)
            layoutIcon(updated)
        }
        pointerMoved()
    }

    private var iconSize: CGSize { CGSize(width: mascot.size, height: mascot.size) }

    private var peeking: Bool {
        dock != nil && expanded && mascot.role == .terminal && mascot.appearance == .idle
            && !mascot.inMeeting && mascot.terminalReaction != .dizzy
    }

    private func layoutIcon(_ frame: CGRect) {
        if frame != panel.frame { panel.setFrame(frame, display: panel.isVisible) }
        let crop = dock?.edge == .left ? frame.width - mascot.size : 0
        hosting.frame = CGRect(origin: CGPoint(x: crop, y: 0), size: iconSize)
        mascot.terminalPeeking = peeking
        mascot.terminalTucked = dock != nil && (!expanded || peeking)
        bubbles.reposition()
        // Docking and undocking land here.
        updatePointerMonitoring()
    }

    private func layoutDock() {
        guard let dock, let screen = NSScreen.screens.first(where: { displayID($0) == dock.display }) else { return }
        let frame = DesktopPlacement.dockedIcon(
            dock.edge, size: mascot.size, y: positionReference.minY, visible: screen.visibleFrame,
            expanded: expanded, needsAttention: mascot.needsAttention, peeking: peeking
        )
        layoutIcon(frame)
    }

    private func displayID(_ screen: NSScreen) -> UInt32? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    private func neighbors(of screen: NSScreen) -> [CGRect] {
        NSScreen.screens.filter { $0.frame != screen.frame }.map(\.frame)
    }

    private func screenContaining(_ frame: CGRect) -> NSScreen? {
        NSScreen.screens.first { $0.frame.contains(CGPoint(x: frame.midX, y: frame.midY)) }
            ?? NSScreen.screens.first { $0.frame.intersects(frame) }
    }

    /// Keep the saved full frame compatible with older versions.
    private func placeAtStart(size: NSSize) {
        if panel.setFrameUsingName(Self.frameName), let screen = screenContaining(panel.frame) {
            positionReference = DesktopPlacement.resizedIcon(panel.frame, to: size, visible: screen.visibleFrame)
            if let saved = UserDefaults.standard.dictionary(forKey: Self.dockKey),
               let name = saved["edge"] as? String, let edge = DesktopEdge(rawValue: name),
               let display = (saved["display"] as? NSNumber)?.uint32Value, display == displayID(screen),
               DesktopPlacement.canDock(edge, icon: positionReference, screen: screen.frame,
                                        visible: screen.visibleFrame, neighbors: neighbors(of: screen)) {
                dock = Dock(edge: edge, display: display)
                mascot.mirrored = edge == .right
                layoutDock()
                return
            }
        } else {
            let origin = NSScreen.main.map { DesktopPlacement.defaultOrigin(size: size, visible: $0.visibleFrame) }
                ?? panel.frame.origin
            positionReference = NSRect(origin: origin, size: size)
        }
        layoutIcon(positionReference)
    }

    private func undockForDrag() {
        cancelHover()
        guard dock != nil else { return }
        let origin = CGPoint(x: panel.frame.minX + hosting.frame.minX, y: panel.frame.minY)
        dock = nil
        expanded = false
        layoutIcon(CGRect(origin: origin, size: iconSize))
    }

    private func finishDrag() {
        let pointer = NSEvent.mouseLocation
        let frame = panel.frame
        let screen = NSScreen.screens.first { $0.frame.contains(pointer) }
            ?? screenContaining(frame) ?? NSScreen.main
        positionReference = frame
        dock = nil
        if let screen {
            let visible = screen.visibleFrame
            positionReference = DesktopPlacement.resizedIcon(frame, to: iconSize, visible: visible)
            if let display = displayID(screen),
               let edge = DesktopPlacement.dockingEdge(
                   for: frame, screen: screen.frame, visible: visible, neighbors: neighbors(of: screen)
               ) {
                positionReference = DesktopPlacement.dockedIcon(
                    edge, size: mascot.size, y: frame.minY, visible: visible, expanded: true, needsAttention: false
                )
                dock = Dock(edge: edge, display: display)
            }
        }
        mascot.mirrored = dock?.edge == .right
        layoutIcon(positionReference)
        panel.saveFrame(usingName: Self.frameName)
        if let dock {
            UserDefaults.standard.set(["edge": dock.edge.rawValue, "display": dock.display], forKey: Self.dockKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.dockKey)
        }
        layoutDock()
    }

    @objc private func reduceMotionChanged() {
        updatePointerMonitoring()
        updateGaze()
    }

    @objc private func occlusionChanged() {
        mascot.onScreen = panel.occlusionState.contains(.visible)
        if !mascot.onScreen {
            cancelTerminalReaction()
            resetStroke()
        }
    }

    @objc private func screensChanged() {
        guard !mouse.isPressed else { return }
        guard let dock else {
            keepOnScreen()
            return
        }
        let screen = NSScreen.screens.first { displayID($0) == dock.display }
        if let screen {
            let visible = screen.visibleFrame
            let full = DesktopPlacement.dockedIcon(
                dock.edge, size: mascot.size, y: positionReference.minY, visible: visible,
                expanded: true, needsAttention: false
            )
            if DesktopPlacement.canDock(dock.edge, icon: full, screen: screen.frame,
                                        visible: visible, neighbors: neighbors(of: screen)) {
                layoutDock()
                pointerMoved()
                return
            }
        }
        if let screen = screen ?? screenContaining(positionReference) ?? NSScreen.main {
            cancelHover()
            self.dock = nil
            expanded = false
            mascot.mirrored = false
            positionReference = DesktopPlacement.resizedIcon(positionReference, to: iconSize, visible: screen.visibleFrame)
            UserDefaults.standard.removeObject(forKey: Self.dockKey)
            layoutIcon(positionReference)
            panel.saveFrame(usingName: Self.frameName)
        }
        pointerMoved()
    }

    /// A display that went away or shrank can leave a free icon off screen; it moves onto
    /// the nearest one. An icon still wholly on a screen stays where it was left.
    private func keepOnScreen() {
        let frame = panel.frame
        guard !NSScreen.screens.contains(where: { $0.visibleFrame.contains(frame) }) else { return }
        let center = CGPoint(x: frame.midX, y: frame.midY)
        let nearest = screenContaining(frame) ?? NSScreen.screens.min { a, b in
            hypot(a.frame.midX - center.x, a.frame.midY - center.y) < hypot(b.frame.midX - center.x, b.frame.midY - center.y)
        }
        guard let screen = nearest else { return }
        positionReference = DesktopPlacement.resizedIcon(frame, to: iconSize, visible: screen.visibleFrame)
        layoutIcon(positionReference)
        pointerMoved()
    }

    private func pointerMoved() {
        updateGaze()
        guard mascot.isVisible, dock != nil, !mouse.isPressed else {
            cancelHover()
            return
        }
        let inside = pointerAtDock()
        if inside == expanded {
            cancelHover()
        } else if inside != hoverTarget {
            cancelHover()
            hoverTarget = inside
            let entryDelay = mascot.role == .terminal && mascot.appearance == .idle && !mascot.inMeeting ? 250 : 170
            hoverTask = Task { [weak self] in
                do {
                    try await Task.sleep(for: .milliseconds(inside ? entryDelay : 330))
                } catch { return }
                guard let self else { return }
                self.hoverTask = nil
                self.hoverTarget = nil
                guard self.mascot.isVisible, self.dock != nil, !self.mouse.isPressed,
                      self.pointerAtDock() == inside else { return }
                self.expanded = inside
                self.layoutDock()
                self.updateGaze()
            }
        }
    }

    private func pointerAtDock() -> Bool {
        let pointer = NSEvent.mouseLocation
        return panel.frame.contains(pointer)
            || (expanded && (mascot.terminalReaction != nil || bubbles.containsPointer(pointer)))
    }

    private func cancelHover() {
        hoverTask?.cancel()
        hoverTask = nil
        hoverTarget = nil
    }

    private var terminalCanReact: Bool {
        mascot.role == .terminal && mascot.isVisible && mascot.onScreen && mascot.appearance == .idle
            && mascot.dragTilt == nil && !mouse.isPressed
    }

    private func resetStroke() {
        terminalPointer.leave()
        mascot.strokeTilt = 0
    }

    private func observeTerminalPointer(at time: TimeInterval?) {
        guard let time, terminalCanReact, dock == nil || expanded, !mascot.inMeeting else {
            resetStroke()
            return
        }
        let pointer = NSEvent.mouseLocation
        let frame = hosting.frame.offsetBy(dx: panel.frame.minX, dy: panel.frame.minY)
        let position = CGPoint(x: (pointer.x - frame.minX) / frame.width,
                               y: (frame.maxY - pointer.y) / frame.height)
        let petted = terminalPointer.update(at: time, position: position)
        mascot.strokeTilt = mascot.terminalReaction == nil ? Double(terminalPointer.strokeDirection) * 8 : 0
        if petted, mascot.terminalReaction == nil {
            playTerminalReaction(.petted, duration: TerminalScreen.pettedDuration)
        }
    }

    /// Shaken while dragged: spiral eyes and a sway, then back to normal.
    private func playDizzy() {
        guard terminalCanReact, !mascot.inMeeting else { return }
        if mascot.terminalTucked {
            cancelHover()
            expanded = true
        }
        mascot.terminalDizzies += 1
        playTerminalReaction(.dizzy, duration: TerminalScreen.dizzyDuration)
        layoutDock()
    }

    private func playTerminalReaction(_ screen: TerminalScreen, duration: Duration) {
        cancelTerminalReaction()
        mascot.terminalReaction = screen
        terminalReaction = Task { [weak self] in
            do {
                try await Task.sleep(for: duration)
                self?.mascot.terminalReaction = nil
                self?.terminalReaction = nil
                self?.layoutDock()
                self?.pointerMoved()
            } catch { }
        }
    }

    private func cancelTerminalReaction() {
        terminalReaction?.cancel()
        terminalReaction = nil
        mascot.terminalReaction = nil
    }

    /// Keep the screen, tooltip and accessibility label on the same status.
    private func observe(_ store: SessionStore) {
        let sessions = withObservationTracking {
            store.liveSessions
        } onChange: { [weak self, weak store] in
            Task { @MainActor in
                guard let self, let store else { return }
                self.observe(store)
            }
        }
        updateStatus(PanelLayout.overallStatus(sessions))
        // A restored completed session has no previously observed state. Only a live
        // transition counts; its 做完 bubble, if any, then decides how long it shows.
        if mascot.isVisible, !mascot.needsAttention, sessions.contains(where: { session in
            session.state == .completed && previousRoundStates[session.id].map { $0 != .completed } == true
        }) {
            startCelebration()
        }
        previousRoundStates = Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0.state) })
    }

    /// A question or a failure shows over 完成; once it is dealt with, a 做完 bubble
    /// still up brings the look back.
    private func updateStatus(_ status: OverallStatus) {
        mascot.status = status
        if mascot.needsAttention {
            celebration?.cancel()
            celebration = nil
        }
        updateCelebrating()
        updatePresentation()
    }

    private func updatePresentation() {
        if mascot.appearance != .idle || mascot.inMeeting {
            cancelTerminalReaction()
            resetStroke()
        }
        layoutDock()
        pointerMoved()
        let status = mascot.appearance == .completed ? "刚完成一轮任务" : Copy.statusItemLabel(mascot.status)
        let label = mascot.inMeeting ? "会议模式中，提醒先攒着。\(status)" : status
        mouse.toolTip = label
        mouse.setAccessibilityLabel(label)
    }

    /// The menu bar icon's menu, with the mascot's own settings between.
    private func makeMenu() -> NSMenu {
        var mascotItems: [NSMenuItem] = []
        let roles = DesktopMascotArtwork.availableRoles
        if roles.count > 1 {
            mascotItems.append(EntryMenu.choices("角色", roles, selected: Entry.desktopRole, title: \.title,
                                                 key: Entry.desktopRoleKey))
        }
        // Also in Settings; here it is a right-click away from the mascot it changes.
        mascotItems.append(EntryMenu.choices("大小", DesktopMascotSize.allCases,
                                             selected: DesktopMascotSize(storedPoints: Entry.desktopSize),
                                             title: \.title, key: Entry.desktopSizeKey))
        let bubbles = ActionItem("显示消息气泡") {
            UserDefaults.standard.set(!Notifier.isOn(Notifier.Key.bubble), forKey: Notifier.Key.bubble)
        }
        bubbles.state = Notifier.isOn(Notifier.Key.bubble) ? .on : .off
        mascotItems.append(bubbles)

        // The menu bar icon is then the only way back in; without it, nothing would be.
        let hide = Entry.menuBar
            ? ActionItem("隐藏桌面图标") { UserDefaults.standard.set(false, forKey: Entry.desktopKey) }
            : nil
        let actions = EntryMenu.Actions(
            open: { [weak self] in self?.openWindow?() },
            openSession: { [weak self] id in self?.openSession?(id) },
            openSettings: { [weak self] in self?.openSettings?() },
            checkForUpdates: { [weak self] in self?.checkForUpdates?() }
        )
        return EntryMenu.make(store: store, actions: actions, mascot: mascotItems, hide: hide)
    }
}

/// Takes every mouse event over the icon: a press that moves drags the panel, one that
/// does not is a click.
private final class IconMouseView: NSView {
    var onClick: (() -> Void)?
    var onMoved: (() -> Void)?
    var onDragStarted: (() -> Void)?
    /// Whether the drag ended in a shake: the pointer turned back and forth quickly.
    var onDropped: ((Bool) -> Void)?
    var makeMenu: (() -> NSMenu?)?
    var onPointer: (() -> Void)?
    var onPointerSample: ((TimeInterval?) -> Void)?
    var onDragTilt: ((Double?) -> Void)?
    var onPressChanged: ((Bool) -> Void)?
    private var pointerTracking: NSTrackingArea?

    private var pressedAt: NSPoint?
    private var originAtPress: NSPoint?
    private var dragging = false
    /// When the drag last reversed sideways, and which way it was going.
    private var turns: [TimeInterval] = []
    private var heading: CGFloat = 0
    var isPressed: Bool { pressedAt != nil }
    /// Four reversals inside a second is two full shakes: no one moves an icon like that.
    private static let shakeTurns = 4
    private static let shakeWindow: TimeInterval = 1

    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func accessibilityPerformPress() -> Bool {
        guard let onClick else { return false }
        onClick()
        return true
    }

    /// VoiceOver's VO-Shift-M, which cannot right-click.
    override func accessibilityPerformShowMenu() -> Bool {
        guard let menu = makeMenu?() else { return false }
        menu.popUp(positioning: nil, at: NSPoint(x: bounds.midX, y: bounds.midY), in: self)
        return true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pointerTracking { removeTrackingArea(pointerTracking) }
        let tracking = NSTrackingArea(rect: .zero,
                                      options: [.activeAlways, .mouseEnteredAndExited, .mouseMoved, .inVisibleRect],
                                      owner: self, userInfo: nil)
        addTrackingArea(tracking)
        pointerTracking = tracking
    }

    override func mouseEntered(with event: NSEvent) {
        onPointer?()
        onPointerSample?(event.timestamp)
    }

    override func mouseMoved(with event: NSEvent) { onPointerSample?(event.timestamp) }

    override func mouseExited(with event: NSEvent) {
        onPointer?()
        onPointerSample?(nil)
    }

    override func mouseDown(with event: NSEvent) {
        // Control-click is the Mac's other way to ask for the context menu.
        if event.modifierFlags.contains(.control) {
            rightMouseDown(with: event)
            return
        }
        pressedAt = NSEvent.mouseLocation
        originAtPress = window?.frame.origin
        dragging = false
        onPressChanged?(true)
        onPointer?()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let pressedAt, let window else { return }
        let now = NSEvent.mouseLocation
        let dx = now.x - pressedAt.x
        let dy = now.y - pressedAt.y
        // A hand that shakes a little while clicking is still clicking.
        if !dragging {
            guard hypot(dx, dy) >= 4 else { return }
            dragging = true
            onPressChanged?(false)
            onDragStarted?()
            originAtPress = window.frame.origin
        }
        guard let originAtPress else { return }
        let origin = NSPoint(x: originAtPress.x + dx, y: originAtPress.y + dy)
        let horizontalStep = origin.x - window.frame.minX
        onDragTilt?(Double(min(5, max(-5, horizontalStep * 0.9))))
        // Steps under 2 points are hand jitter, not a change of direction.
        if abs(horizontalStep) >= 2 {
            let direction: CGFloat = horizontalStep > 0 ? 1 : -1
            if heading != 0, direction != heading {
                turns = turns.filter { event.timestamp - $0 < Self.shakeWindow } + [event.timestamp]
            }
            heading = direction
        }
        window.setFrameOrigin(origin)
        onMoved?()
    }

    override func mouseUp(with event: NSEvent) {
        let didDrag = dragging
        let wasPressed = pressedAt != nil
        let shaken = turns.filter { event.timestamp - $0 < Self.shakeWindow }.count >= Self.shakeTurns
        resetDrag()
        if didDrag {
            // Upright first: a reaction to the drop waits for the tilt to end.
            onDragTilt?(nil)
            onDropped?(shaken)
        } else if wasPressed {
            onClick?()
        }
        onPointer?()
    }

    func resetDrag() {
        pressedAt = nil
        originAtPress = nil
        dragging = false
        turns = []
        heading = 0
        onPressChanged?(false)
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let menu = makeMenu?() else { return }
        // While its window is open AgentBell is a regular app, and a regular app that is
        // not in front opens its menus on its own Space: over another app's full-screen
        // window the menu tracks out of sight. As an accessory, for the moment, it shows
        // where the mascot is. Opening the window from the menu makes it regular again.
        let borrowed = NSApp.activationPolicy() == .regular && !NSApp.isActive
        if borrowed { NSApp.setActivationPolicy(.accessory) }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
        if borrowed && NSApp.activationPolicy() == .accessory { NSApp.setActivationPolicy(.regular) }
    }
}

private struct DesktopIconView: View {
    let state: DesktopMascotState
    @Environment(\.colorScheme) private var colorScheme

    private var size: CGFloat { state.size }

    var body: some View {
        if let artwork = DesktopMascotArtwork.bundled(for: state.role) {
            DesktopMascotView(state: state, artwork: artwork, size: size)
        } else {
            fallbackIcon
        }
    }

    /// The standard app icon covers bare Swift builds and incomplete bundles.
    private var fallbackIcon: some View {
        ZStack(alignment: .topTrailing) {
            BellAppIcon(size: size * 0.82)
                .shadow(color: .black.opacity(0.28), radius: 4, y: 2)
                .frame(width: size, height: size)
            badge(state.status)
        }
        .frame(width: size, height: size)
    }

    @ViewBuilder private func badge(_ status: OverallStatus) -> some View {
        switch status {
        case .idle:
            EmptyView()
        case .working:
            Image(systemName: "waveform")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Color.blueLamp)
                .padding(4)
                .background(Circle().fill(.white))
                .padding(4)
        case .waiting(let count):
            Text("\(count)")
                .font(.system(size: 11, weight: .bold).monospacedDigit())
                .foregroundStyle(.black)
                .padding(.horizontal, 4)
                .frame(minWidth: 19, minHeight: 19)
                .background(Capsule().fill(Color.amberLamp))
                .overlay(Capsule().stroke(.white, lineWidth: 1.5))
                .padding(2)
        case .failed:
            Image(systemName: "exclamationmark")
                .font(.system(size: 10, weight: .heavy))
                // The red lightens in dark mode; white on it would be hard to read.
                .foregroundStyle(colorScheme == .dark ? .black : .white)
                .frame(width: 19, height: 19)
                .background(Circle().fill(Color.bellRed))
                .overlay(Circle().stroke(.white, lineWidth: 1.5))
                .padding(2)
        }
    }
}
