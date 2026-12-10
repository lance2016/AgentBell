import AppKit
import BellCore
import BellUI

/// The context menu of both ways in, the menu bar icon and the desktop icon, so a right
/// click on either offers the same things in the same order. It shows no key equivalents
/// (HIG): AgentBell is rarely the active app, and ⌘Q there would quit the terminal.
@MainActor
enum EntryMenu {
    struct Actions {
        let open: () -> Void
        let openSession: (String) -> Void
        let openQuickLinks: () -> Void
        let openSettings: () -> Void
        let checkForUpdates: () -> Void
        /// Set only while bubbles are on screen.
        var dismissBubbles: (() -> Void)?
    }

    /// `mascot` holds what only the desktop icon has; `hide` takes the icon away. A context
    /// menu leaves out what cannot be done now instead of showing it dimmed.
    static func make(store: SessionStore, actions: Actions, mascot: [NSMenuItem] = [], hide: NSMenuItem? = nil) -> NSMenu {
        let menu = NSMenu()
        menu.addItem(ActionItem("打开工作台", run: actions.open))
        // Opens the links at once, asking nothing more: no ellipsis.
        menu.addItem(ActionItem("快捷链接", run: actions.openQuickLinks))
        if PanelLayout.nextAttention(store.liveSessions) != nil {
            menu.addItem(ActionItem("回到等你的会话") { [weak store] in
                guard let store, let session = PanelLayout.nextAttention(store.liveSessions) else { return }
                actions.openSession(session.id)
            })
        }
        // The bubbles never take the keyboard, so Esc can't put them away: this can, and
        // so can the shortcut for the top one.
        if let dismiss = actions.dismissBubbles {
            menu.addItem(ActionItem("收起所有气泡", run: dismiss))
        }
        menu.addItem(choices("排列方式", PanelStyle.allCases, selected: PanelStyle.current, title: \.title, key: PanelStyle.key))
        menu.addItem(.separator())
        menu.addItem(meetingItem())
        menu.addItem(.separator())

        if !mascot.isEmpty {
            mascot.forEach(menu.addItem)
            menu.addItem(.separator())
        }

        menu.addItem(ActionItem("设置…", run: actions.openSettings))
        menu.addItem(ActionItem("检查更新…", run: actions.checkForUpdates))
        menu.addItem(.separator())

        if let hide { menu.addItem(hide) }
        menu.addItem(withTitle: "退出 \(AppBrand.displayName)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        return menu
    }

    /// 会议模式: how long to start it for, or, while on, the way out and when it ends anyway.
    private static func meetingItem() -> NSMenuItem {
        let meeting = MeetingMode.shared
        if meeting.isOn {
            let title = meeting.endText.map { "结束会议模式（\($0) 自动结束）" } ?? "结束会议模式"
            return ActionItem(title) { meeting.end() }
        }
        let submenu = NSMenu()
        for length in MeetingLength.allCases {
            submenu.addItem(ActionItem(length.title) { meeting.start(length) })
        }
        let item = NSMenuItem(title: "会议模式", action: nil, keyEquivalent: "")
        item.submenu = submenu
        item.toolTip = MeetingMode.explanation
        return item
    }

    /// A submenu of mutually exclusive choices, the current one checked; picking one
    /// stores its raw value under `key`.
    static func choices<Choice: RawRepresentable & Equatable>(
        _ title: String, _ options: [Choice], selected: Choice, title name: (Choice) -> String, key: String
    ) -> NSMenuItem {
        let submenu = NSMenu()
        for option in options {
            let item = ActionItem(name(option)) { UserDefaults.standard.set(option.rawValue, forKey: key) }
            item.state = option == selected ? .on : .off
            submenu.addItem(item)
        }
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = submenu
        return item
    }
}

/// A menu item that runs a closure, so one menu can serve both controllers.
final class ActionItem: NSMenuItem {
    private let run: () -> Void

    init(_ title: String, run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func fire() { run() }
}
