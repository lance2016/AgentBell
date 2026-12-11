import AppKit
import BellCore
import BellSupport
import Foundation
import Observation

/// Asks GitHub for the latest release at launch, every few hours and whenever the user asks, and
/// installs it in place when the user says so. It only reads the public release list and
/// downloads the release's files; nothing about the user is sent.
@MainActor
@Observable
final class UpdateChecker {
    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available(Release)
        /// Why, in words for the user.
        case failed(String)
        /// Progress from 0 to 1, or nil while the size is unknown.
        case downloading(Release, progress: Double?)
        /// Unpacked and checked next to the installed app; a restart swaps it in.
        case ready(Release)
        case installFailed(Release, String)
    }

    private(set) var state: State = .idle

    /// Nil when run outside the app bundle, such as `swift run`: no version to compare.
    let currentVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String

    /// A check of its own found a newer release not announced in the last day.
    @ObservationIgnored var onFound: ((Release) -> Void)?

    @ObservationIgnored private let log = AppLog("update")
    @ObservationIgnored private var staged: UpdateInstaller.Staged?
    /// Set by `restart` until the app quits or the quit is cancelled.
    @ObservationIgnored private var swapOnQuit = false
    @ObservationIgnored private var download: Task<Void, Never>?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var lastCheck: Date?

    private enum Key {
        static let remindedVersion = "update.remindedVersion"
        static let remindedAt = "update.remindedAt"
    }

    var available: Release? {
        if case .available(let release) = state { return release }
        return nil
    }

    /// Checks now and again every `ReleaseCheck.checkInterval`. The timer only looks at the
    /// clock, hourly: it stops while the Mac sleeps, the clock does not.
    func start() {
        // A download staged and never installed is left from an earlier run.
        if !CommandLine.arguments.contains(UpdateSwap.readyArgument) {
            UpdateInstaller.removeAbandonedStages(beside: Bundle.main.bundleURL)
        }
        checkAndRemind()
        timer = Timer.scheduledTimer(withTimeInterval: 60 * 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let lastCheck = self.lastCheck,
                      Date().timeIntervalSince(lastCheck) >= ReleaseCheck.checkInterval else { return }
                self.checkAndRemind()
            }
        }
    }

    private func checkAndRemind() {
        lastCheck = Date()
        Task {
            await check()
            guard let release = available else { return }
            let defaults = UserDefaults.standard
            let now = Date()
            guard ReleaseCheck.shouldRemind(release.version,
                                            lastVersion: defaults.string(forKey: Key.remindedVersion),
                                            lastAt: defaults.object(forKey: Key.remindedAt) as? Date,
                                            now: now) else { return }
            defaults.set(release.version, forKey: Key.remindedVersion)
            defaults.set(now, forKey: Key.remindedAt)
            log.info("reminding of \(release.version)")
            onFound?(release)
        }
    }

    var isInstalling: Bool {
        switch state {
        case .downloading, .ready: return true
        default: return false
        }
    }

    func check() async {
        switch state {
        case .checking, .downloading, .ready: return
        default: break
        }
        guard let currentVersion else { return }
        state = .checking
        do {
            let (data, response) = try await URLSession.shared.data(from: ReleaseCheck.latestURL)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            // 404: the repository has no published release yet.
            if status == 404 {
                state = .upToDate
                return
            }
            guard status == 200, let release = ReleaseCheck.decode(data) else {
                log.warning("update check got status \(status)")
                state = .failed(status == 200 ? "没读懂 GitHub 返回的版本信息" : "GitHub 返回了 \(status)")
                return
            }
            state = ReleaseCheck.isNewer(release.version, than: currentVersion) ? .available(release) : .upToDate
            log.info("update check latest=\(release.version) current=\(currentVersion)")
        } catch {
            log.warning("update check failed: \(String(describing: error))")
            state = .failed(error.localizedDescription)
        }
    }

    /// Downloads, verifies and unpacks the release next to the running app. After a failed
    /// attempt it can be tried again.
    func install(_ release: Release) async {
        switch state {
        case .available, .installFailed: break
        default: return
        }
        state = .downloading(release, progress: nil)
        let task = Task { await stage(release) }
        download = task
        await task.value
    }

    /// Stops a download in progress and leaves nothing of it behind.
    func cancelInstall() {
        guard case .downloading(let release, _) = state else { return }
        download?.cancel()
        state = .available(release)
        log.info("update \(release.version) download cancelled")
    }

    private func stage(_ release: Release) async {
        do {
            let staged = try await UpdateInstaller.stage(release, replacing: Bundle.main.bundleURL) { progress in
                Task { @MainActor [weak self] in
                    guard let self, case .downloading = self.state else { return }
                    self.state = .downloading(release, progress: progress)
                }
            }
            // Cancelled while unpacking: the work finished, but the user no longer wants it.
            guard !Task.isCancelled else {
                try? FileManager.default.removeItem(at: staged.directory)
                return
            }
            self.staged = staged
            state = .ready(release)
            log.info("update \(release.version) staged")
        } catch {
            guard !Task.isCancelled else { return }
            log.error("update install failed: \(String(describing: error))")
            let message = (error as? UpdateInstaller.Failure)?.message ?? "下载没有完成，检查网络后再试一次"
            state = .installFailed(release, message)
        }
    }

    /// Quits; a helper swaps the new app in once this process is gone and opens it. The
    /// helper starts only as the app really quits (`quitting`): one started earlier gave
    /// up after 45 seconds while the quit waited on the user to confirm.
    func restart() {
        guard case .ready = state, staged != nil else { return }
        swapOnQuit = true
        NSApp.terminate(nil)
    }

    /// The user kept the app open: the update waits for the next restart.
    func quitCancelled() {
        swapOnQuit = false
    }

    /// From `applicationWillTerminate`.
    func quitting() {
        guard swapOnQuit, let staged else { return }
        do {
            try UpdateInstaller.swapAfterExit(staged, replacing: Bundle.main.bundleURL)
        } catch {
            // Nothing can be shown now; the next launch offers the update again.
            log.error("update swap failed to start: \(String(describing: error))")
        }
    }
}
