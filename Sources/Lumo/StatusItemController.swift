import AppKit
import BellCore
import BellUI
import Observation

/// The menu bar icon (UI_DESIGN.md §3). It never animates; the badge shape gives the state.
@MainActor
final class StatusItemController: NSObject {
    var openSettings: (() -> Void)?
    var checkForUpdates: (() -> Void)?
    /// The desktop icon's bubbles, so the menu bar menu can put them away too.
    weak var bubbles: BubbleController?

    private let store: SessionStore
    private let panel: PanelController
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

    init(store: SessionStore, panel: PanelController) {
        self.store = store
        self.panel = panel
        super.init()
        guard let button = item.button else { return }
        button.target = self
        button.action = #selector(clicked)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.imagePosition = .imageLeft
        button.font = .monospacedDigitSystemFont(ofSize: NSFont.menuBarFont(ofSize: 0).pointSize, weight: .regular)
        // VoiceOver's VO-Shift-M, which cannot right-click.
        button.setAccessibilityCustomActions([
            NSAccessibilityCustomAction(name: "显示菜单", target: self, selector: #selector(showMenuForAccessibility)),
        ])
        // Looks pressed while the panel hangs from it, like a native menu bar item.
        // Set on the next turn: the button resets its highlight when click tracking ends.
        panel.onVisibilityChange = { [weak button] shown in
            Task { @MainActor in button?.highlight(shown) }
        }
        panel.defaultAnchor = { [weak self] in self?.buttonFrame() }
        observe()
    }

    /// Settings › 外观 can take the icon off the menu bar.
    func setVisible(_ visible: Bool) {
        guard shown != visible else { return }
        shown = visible
        if !visible { panel.hide() }
        item.isVisible = visible
    }

    /// What was last asked for, set before the item is. `NSStatusItem.isVisible` writes
    /// to UserDefaults before it takes the new value, and Settings reapplies on every
    /// change there: checked against the item itself, the two called each other until
    /// the stack ran out and the app crashed.
    private lazy var shown = item.isVisible

    /// Re-renders whenever the sessions change or 会议模式 starts or ends.
    private func observe() {
        let (status, meeting) = withObservationTracking {
            (PanelLayout.overallStatus(store.liveSessions), MeetingMode.shared.isOn)
        } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
        render(status, meeting: meeting)
    }

    /// 会议模式 holds every notice back: forgetting it is on would hold them for good, so
    /// the icon says so for as long as it lasts.
    private func render(_ status: OverallStatus, meeting: Bool) {
        guard let button = item.button else { return }
        button.image = MenuBarIcon.image(for: status, meeting: meeting)
        button.title = MenuBarIcon.title(for: status)
        let label = Copy.statusItemLabel(status, appName: AppBrand.displayName)
        let ends = MeetingMode.shared.endText.map { "，\($0) 自动结束" } ?? ""
        button.setAccessibilityLabel(meeting ? "会议模式中\(ends)。\(label)" : label)
        button.toolTip = meeting ? "会议模式中\(ends)，通知先攒着" : nil
        button.setAccessibilityHelp("打开或收起工作台")
    }

    @objc private func showMenuForAccessibility() -> Bool {
        showMenu()
        return true
    }

    @objc private func clicked() {
        // Control-click is the Mac's other way to ask for the context menu.
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            showMenu()
        } else {
            panel.toggle { [weak self] in self?.buttonFrame() }
        }
    }

    private func buttonFrame() -> NSRect? {
        guard let button = item.button, let window = button.window else { return nil }
        return window.convertToScreen(button.convert(button.bounds, to: nil))
    }

    private func showMenu() {
        panel.hide()
        let actions = EntryMenu.Actions(
            open: { [weak self] in self?.panel.show { self?.buttonFrame() } },
            openSession: { [weak self] id in self?.panel.open(sessionID: id) },
            openQuickLinks: { [weak self] in self?.panel.openQuickLinks() },
            openSettings: { [weak self] in self?.openSettings?() },
            checkForUpdates: { [weak self] in self?.checkForUpdates?() },
            dismissBubbles: bubbles?.hasShownBubbles == true ? { [weak self] in self?.bubbles?.dismissAll() } : nil
        )
        let menu = EntryMenu.make(store: store, actions: actions)
        guard let button = item.button else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
    }
}

/// A terminal prompt at native menu bar size. The cursor conveys the state without
/// relying on a colored or detached badge; waiting keeps the native numeric title.
enum MenuBarIcon {
    static let size = NSSize(width: 18, height: 18)

    static func title(for status: OverallStatus) -> String {
        if case .waiting(let count) = status { return String(count) }
        return ""
    }

    /// In 会议模式 the cursor gives way to a pause sign: notices are on hold.
    static func image(for status: OverallStatus, meeting: Bool = false) -> NSImage {
        let image = NSImage(size: size, flipped: false) { _ in
            NSColor.black.setFill()
            NSColor.black.setStroke()
            line([NSPoint(x: 3.3, y: 12.8), NSPoint(x: 7.65, y: 8.9), NSPoint(x: 3.3, y: 5.05)], width: 1.6)
            if meeting {
                line([NSPoint(x: 10.9, y: 12.4), NSPoint(x: 10.9, y: 5.4)], width: 1.6)
                line([NSPoint(x: 14.3, y: 12.4), NSPoint(x: 14.3, y: 5.4)], width: 1.6)
                return true
            }
            switch status {
            case .working:
                NSBezierPath(roundedRect: NSRect(x: 10.2, y: 4.7, width: 4.1, height: 7),
                             xRadius: 0.85, yRadius: 0.85).fill()
            case .failed:
                line([NSPoint(x: 12.2, y: 12.6), NSPoint(x: 12.2, y: 8.05)], width: 1.55)
                NSBezierPath(ovalIn: NSRect(x: 11.3, y: 4.4, width: 1.8, height: 1.8)).fill()
            case .idle, .waiting:
                line([NSPoint(x: 10.2, y: 5.1), NSPoint(x: 15.3, y: 5.1)], width: 1.6)
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    private static func line(_ points: [NSPoint], width: CGFloat) {
        let path = NSBezierPath()
        path.move(to: points[0])
        for point in points.dropFirst() { path.line(to: point) }
        path.lineWidth = width
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.stroke()
    }
}
