import AppKit
import BellCore
import Observation

/// What the setup window shows, read live from Claude Code, macOS and the hooks.
@MainActor
@Observable
final class SetupModel {
    enum Mode: Equatable {
        /// The first launch on this Mac: a welcome, and 开始使用 waits for the required steps.
        case welcome
        /// After an update, only what it broke. `knowsBefore` as in `SetupLaunch`.
        case update(knowsBefore: Bool)
        /// Opened from Settings › 权限.
        case manual
    }

    private(set) var mode: Mode = .manual
    private(set) var steps: [SetupStep] = []
    private(set) var accessibility = false
    private(set) var automation = AutomationPermission.targetNotRunning
    /// Sent to System Settings and not on yet: the lamp is amber, as anything waiting on the user.
    private(set) var waiting: Set<SetupStep> = []
    /// Every listed step went on while the window was open; the lamps light up once.
    private(set) var celebrations = 0
    /// What `allDone` was at the last refresh. The store's own state (hooks, notifications)
    /// changes between refreshes, so the step that finished last is seen only through this.
    @ObservationIgnored private var wasAllDone = false
    private(set) var terminal = TerminalApp.current
    let store: SessionStore

    init(store: SessionStore) {
        self.store = store
    }

    func reset(mode: Mode, steps: [SetupStep]) {
        self.mode = mode
        self.steps = steps
        waiting = []
        read()
        // Opened with everything on already: nothing to celebrate.
        wasAllDone = allDone
    }

    // MARK: - Reading

    func refresh() {
        read()
        waiting.subtract(done)
        if allDone && !wasAllDone { celebrations += 1 }
        wasAllDone = allDone
    }

    private func read() {
        terminal = TerminalApp.current
        accessibility = TerminalHighlight.isAllowed
        automation = AutomationPermission.of(terminal)
    }

    var done: Set<SetupStep> { Self.done(store: store, accessibility: accessibility, automation: automation) }

    var allDone: Bool { !steps.isEmpty && steps.allSatisfy(done.contains) }

    var canFinish: Bool { SetupPlan.canFinish(steps, done: done) }

    /// Shared with the launch check, which reads before any window exists.
    static func done(store: SessionStore, accessibility: Bool, automation: AutomationPermission) -> Set<SetupStep> {
        var done: Set<SetupStep> = []
        if case .ready = store.claude { done.insert(.claude) }
        if store.hooks.isReady { done.insert(.hooks) }
        if notificationsOn(store.notifier.permission, canPresent: store.notifier.systemCanPresent) {
            done.insert(.notifications)
        }
        if automation == .allowed { done.insert(.terminalControl) }
        if accessibility { done.insert(.accessibility) }
        return done
    }

    /// Allowed is not enough: with banners and Notification Center both off in macOS, no
    /// notice ever shows, as Settings › 通知 says too.
    static func notificationsOn(_ permission: Notifier.Permission, canPresent: Bool) -> Bool {
        permission == .allowed && canPresent
    }

    /// The steps whose state can be read now.
    static func known(store: SessionStore, automation: AutomationPermission) -> Set<SetupStep> {
        var known: Set<SetupStep> = [.hooks, .accessibility]
        if store.claude != .locating { known.insert(.claude) }
        if store.notifier.permission != .unknown { known.insert(.notifications) }
        if automation != .targetNotRunning { known.insert(.terminalControl) }
        return known
    }

    /// Terminal control only when the terminal picked in Settings is installed.
    static func available(terminal: TerminalApp) -> Set<SetupStep> {
        let all = Set(SetupStep.allCases)
        return terminal.isInstalled ? all : all.subtracting([.terminalControl])
    }

    // MARK: - Acting

    func connectHooks() {
        store.hooks.connect()
        refresh()
    }

    func chooseClaude() {
        ClaudePicker.choose(store: store)
        refresh()
    }

    func allowNotifications() async {
        await store.notifier.requestPermission()
        refresh()
    }

    func openNotificationSettings() {
        waiting.insert(.notifications)
        if let url = Notifier.settingsURL { NSWorkspace.shared.open(url) }
    }

    /// Starts the terminal, which must run before macOS can be asked about it.
    func openTerminal() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: terminal.bundleID) else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, _ in
            Task { @MainActor [weak self] in self?.refresh() }
        }
    }

    func allowTerminalControl() async {
        _ = await AutomationPermission.request(terminal)
        refresh()
    }

    func openAutomationSettings() {
        waiting.insert(.terminalControl)
        NSWorkspace.shared.open(AutomationPermission.settingsURL)
    }

    /// Asking adds LUMO to the list; the pane is where the switch is.
    func openAccessibilitySettings() {
        waiting.insert(.accessibility)
        TerminalHighlight.askPermission()
        NSWorkspace.shared.open(Self.accessibilitySettingsURL)
    }

    static let accessibilitySettingsURL =
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!

    /// The terminal comes forward and its focused split gets the ring: the payoff of the
    /// last two steps, shown on the user's own terminal.
    var canTryJump: Bool {
        accessibility && automation == .allowed && runningTerminal != nil
    }

    func tryJump() {
        guard let app = runningTerminal else { return }
        NSApp.yieldActivation(to: app)
        app.activate()
        TerminalHighlight.flash(pid: app.processIdentifier)
    }

    private var runningTerminal: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: terminal.bundleID).first { !$0.isTerminated }
    }
}
