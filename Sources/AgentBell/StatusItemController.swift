import AppKit
import BellCore
import Observation

/// The menu bar icon (UI_DESIGN.md §3). It never animates; the badge shape gives the state.
@MainActor
final class StatusItemController: NSObject {
    var openSettings: (() -> Void)?
    var checkForUpdates: (() -> Void)?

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
        button.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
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

    /// Re-renders whenever the sessions change.
    private func observe() {
        let status = withObservationTracking {
            PanelLayout.overallStatus(store.liveSessions)
        } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
        render(status)
    }

    private func render(_ status: OverallStatus) {
        guard let button = item.button else { return }
        button.image = MenuBarIcon.image(for: status)
        if case .waiting(let count) = status {
            button.title = "\(count)"
        } else {
            button.title = ""
        }
        button.setAccessibilityLabel(Copy.statusItemLabel(status, appName: AppBrand.displayName))
        button.setAccessibilityHelp("打开或收起工作台")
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
            checkForUpdates: { [weak self] in self?.checkForUpdates?() }
        )
        let menu = EntryMenu.make(store: store, actions: actions)
        guard let button = item.button else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
    }
}

/// The BreadTerminal preview at native menu bar size. The two cutouts in the silhouette
/// are its feet; the cutout screen and solid eyes remain readable at one point per pixel.
enum MenuBarIcon {
    // The rightmost badge point is x=18.7; leave a transparent margin, never crop it.
    static let size = NSSize(width: 20, height: 18)

    static func image(for status: OverallStatus) -> NSImage {
        let image = NSImage(size: size, flipped: false) { _ in
            NSColor.black.setFill()
            NSColor.black.setStroke()
            drawBread()
            drawBadge(status)
            return true
        }
        image.isTemplate = true
        return image
    }

    private static func drawBread() {
        let bread = NSBezierPath()
        bread.move(to: NSPoint(x: 2.7, y: 3.0))
        bread.curve(to: NSPoint(x: 0.9, y: 8.0), controlPoint1: NSPoint(x: 1.5, y: 3), controlPoint2: NSPoint(x: 0.8, y: 4.8))
        bread.curve(to: NSPoint(x: 7.5, y: 15.4), controlPoint1: NSPoint(x: 1.0, y: 12.4), controlPoint2: NSPoint(x: 3.6, y: 15.45))
        bread.curve(to: NSPoint(x: 14.1, y: 8.0), controlPoint1: NSPoint(x: 11.4, y: 15.45), controlPoint2: NSPoint(x: 14.0, y: 12.4))
        bread.curve(to: NSPoint(x: 12.35, y: 3), controlPoint1: NSPoint(x: 14.2, y: 4.8), controlPoint2: NSPoint(x: 13.55, y: 3))
        bread.line(to: NSPoint(x: 11.05, y: 2.1))
        bread.line(to: NSPoint(x: 9.30, y: 3.0))
        bread.line(to: NSPoint(x: 5.72, y: 3.0))
        bread.line(to: NSPoint(x: 4.0, y: 2.1))
        bread.close()
        let screen = NSBezierPath(roundedRect: NSRect(x: 3.05, y: 5.6, width: 8.9, height: 5.55), xRadius: 1.8, yRadius: 1.8)
        bread.append(screen)
        bread.windingRule = .evenOdd
        bread.fill()
        for x in [CGFloat(5.4), 8.2] {
            NSBezierPath(roundedRect: NSRect(x: x,y: 6.97, width: 1.35, height: 2.75), xRadius: 0.67, yRadius: 0.67).fill()
        }
    }

    /// Same state shapes as the selected preview. The waiting count and accessibility
    /// announcement are handled separately in StatusItemController.
    private static func drawBadge(_ status: OverallStatus) {
        let cx: CGFloat = 16.7
        let cy: CGFloat = 3.77
        switch status {
        case .idle:
            let ring = NSBezierPath(ovalIn: NSRect(x: cx - 1.2, y: cy - 1.2, width: 2.4, height: 2.4))
            ring.lineWidth = 0.9
            ring.stroke()
        case .working:
            NSBezierPath(ovalIn: NSRect(x: cx - 1.6, y: cy - 1.6, width: 3.2, height: 3.2)).fill()
        case .waiting, .failed:
            let isWaiting: Bool
            if case .waiting = status { isWaiting = true } else { isWaiting = false }
            let path = NSBezierPath()
            path.move(to: NSPoint(x: cx, y: cy + 2.05))
            path.line(to: NSPoint(x: cx + 2.0, y: cy - (isWaiting ? 0 : 1.55)))
            if isWaiting { path.line(to: NSPoint(x: cx, y: cy - 2.05)) }
            path.line(to: NSPoint(x: cx - 2.0, y: cy - (isWaiting ? 0 : 1.55)))
            path.close()
            path.fill()
        }
    }
}
