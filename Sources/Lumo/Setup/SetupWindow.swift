import AppKit
import BellCore
import BellSupport
import BellUI
import SwiftUI

/// The setup window: a welcome on the first launch on this Mac, a short list after an
/// update that switched something off, and Settings › 权限 › 打开设置引导… any time.
@MainActor
final class SetupWindowController: NSObject, NSWindowDelegate {
    /// Some earlier copy left its folder or its registration behind. Read in main.swift
    /// before anything creates the folder.
    static var ranBefore = false

    private enum Key {
        static let lastVersion = "setup.lastVersion"
        static let finished = "setup.finished"
        static let done = "setup.done"
    }

    private static let refreshEvery: Duration = .seconds(1)
    /// The longest the launch check waits for `claude` and the notification permission.
    private static let readWithin: TimeInterval = 10

    private let model: SetupModel
    private var window: NSWindow?
    private var polling: Task<Void, Never>?
    private let log = AppLog("setup")

    init(store: SessionStore) {
        model = SetupModel(store: store)
    }

    // MARK: - Launch

    /// Decides once per launch whether the window opens, and keeps the record of what is on.
    func checkAtLaunch() {
        Task {
            await waitForState()
            let defaults = UserDefaults.standard
            let before = Self.storedDone
            let record = SetupRecord(lastVersion: defaults.string(forKey: Key.lastVersion),
                                     finished: defaults.bool(forKey: Key.finished), done: before)
            let launch = SetupPlan.launch(record, version: Self.version, ranBefore: Self.ranBefore)
            let store = model.store
            let terminal = TerminalApp.current
            let automation = AutomationPermission.of(terminal)
            let done = SetupModel.done(store: store, accessibility: TerminalHighlight.isAllowed, automation: automation)
            let known = SetupModel.known(store: store, automation: automation)
            let steps = SetupPlan.steps(for: launch, available: SetupModel.available(terminal: terminal),
                                        known: known, done: done, before: before)
            log.info("launch \(String(describing: launch)) done=\(done.map(\.rawValue).sorted()) listing=\(steps?.map(\.rawValue) ?? [])")
            defaults.set(Self.version, forKey: Key.lastVersion)
            // A copy from before this window never sees the welcome.
            if case .update = launch { defaults.set(true, forKey: Key.finished) }
            save(SetupPlan.record(done: done, known: known, before: before))
            guard let steps else { return }
            switch launch {
            case .firstInstall: present(.welcome, steps: steps)
            case .update(let knowsBefore): present(.update(knowsBefore: knowsBefore), steps: steps)
            case .same: break
            }
        }
    }

    /// `claude` is looked for and the notification permission read in the background at
    /// launch; deciding before they are known would call them off.
    private func waitForState() async {
        let deadline = Date().addingTimeInterval(Self.readWithin)
        let store = model.store
        while (store.claude == .locating || store.notifier.permission == .unknown) && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(200))
        }
    }

    private static var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
    }

    private static var storedDone: Set<SetupStep>? {
        UserDefaults.standard.stringArray(forKey: Key.done).map { Set($0.compactMap(SetupStep.init(rawValue:))) }
    }

    private func save(_ done: Set<SetupStep>) {
        UserDefaults.standard.set(done.map(\.rawValue).sorted(), forKey: Key.done)
    }

    // MARK: - Window

    /// Settings › 权限: every step that applies, whatever the launch was.
    func show() {
        let steps = SetupStep.allCases.filter(SetupModel.available(terminal: TerminalApp.current).contains)
        present(.manual, steps: steps)
    }

    private func present(_ mode: SetupModel.Mode, steps: [SetupStep]) {
        model.reset(mode: mode, steps: steps)
        let window = self.window ?? makeWindow()
        self.window = window
        DockPresence.show(window)
        NSApp.activate()
        if !window.isVisible { window.center() }
        window.makeKeyAndOrderFront(nil)
        startPolling()
    }

    private func makeWindow() -> NSWindow {
        let view = SetupView(model: model, finish: { [weak self] in self?.finish() })
        let host = NSHostingController(rootView: view)
        host.sizingOptions = [.preferredContentSize]
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.title = "设置 \(AppBrand.displayName)"
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.delegate = self
        return window
    }

    /// System Settings is where the switches are: the window reads again each second, so
    /// a step turns green while the user is still there.
    private func startPolling() {
        polling?.cancel()
        polling = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                // Hooks change only through this window or Settings, which read them again.
                await self.model.store.notifier.refresh()
                self.model.refresh()
                try? await Task.sleep(for: Self.refreshEvery)
            }
        }
    }

    /// 开始使用, 完成 or 以后再说; closing records the rest.
    private func finish() {
        window?.close()
    }

    /// Closing a welcome with the required steps done counts as 开始使用; without them it
    /// comes back next launch.
    func windowWillClose(_ notification: Notification) {
        polling?.cancel()
        polling = nil
        if model.mode == .welcome && model.canFinish { UserDefaults.standard.set(true, forKey: Key.finished) }
        let store = model.store
        let known = SetupModel.known(store: store, automation: model.automation)
        save(SetupPlan.record(done: model.done, known: known, before: Self.storedDone))
    }
}
