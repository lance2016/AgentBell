import AppKit

/// AgentBell lives in the menu bar. While one of its windows is open it is a regular app,
/// in the Dock and the app switcher, so a window behind others can be found again and the
/// app menu (设置… ⌘,) is in the menu bar.
@MainActor
enum DockPresence {
    private static var open: Set<ObjectIdentifier> = []
    private static var watched: Set<ObjectIdentifier> = []

    /// Call before activating: only a regular app gets the menu bar when it comes forward.
    /// The window counts until it closes.
    static func show(_ window: NSWindow) {
        let id = ObjectIdentifier(window)
        if watched.insert(id).inserted {
            NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: window, queue: .main
            ) { _ in
                MainActor.assumeIsolated { set(id, open: false) }
            }
        }
        set(id, open: true)
    }

    /// For a window that reports its own showing and hiding, such as the workspace.
    static func set(_ id: ObjectIdentifier, open isOpen: Bool) {
        if isOpen { open.insert(id) } else { open.remove(id) }
        NSApp.setActivationPolicy(open.isEmpty ? .accessory : .regular)
    }
}
