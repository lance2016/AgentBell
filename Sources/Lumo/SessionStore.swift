import BellCore
import BellHooks
import BellSupport
import Foundation
import Observation
import PeerChat

/// Owns the session list and the polling loop. Read-only towards Claude Code: it only
/// runs `claude agents --json`.
@MainActor
@Observable
final class SessionStore {
    enum ClaudeState: Equatable {
        case locating
        case notFound
        case ready(URL)
    }

    private(set) var claude: ClaudeState = .locating
    /// The last `claude agents --json` call failed (old Claude Code, broken install).
    private(set) var listFailed = false
    private(set) var listIncomplete = false
    private(set) var tracker = SessionTracker()
    private static let pinnedProjectsKey = "pinnedProjects"
    private(set) var pinnedProjects = UserDefaults.standard.stringArray(forKey: pinnedProjectsKey) ?? []
    private static let hiddenProjectsKey = "hiddenProjects"
    /// Projects taken off the list, with when: one comes back with a session newer than that.
    private(set) var hiddenProjects =
        UserDefaults.standard.dictionary(forKey: hiddenProjectsKey) as? [String: Date] ?? [:]
    /// Claude Code's hooks: connection and incoming events.
    @ObservationIgnored let hooks = HookController()
    @ObservationIgnored let notifier = Notifier()
    @ObservationIgnored let updates = UpdateChecker()
    @ObservationIgnored let tasks = TaskStore()
    @ObservationIgnored let requirements = RequirementStore()
    /// Requirements Claude is writing up from typed words, in the background.
    @ObservationIgnored let intakes = RequirementIntakes()
    /// Questions about a project's code asked in LUMO, with their answers.
    @ObservationIgnored let asks = ProjectAsks()
    /// The 数据 page's ledger and figures.
    @ObservationIgnored let stats = StatsStore()
    @ObservationIgnored let peers = PeerExchange()
    /// Feishu as a remote channel: its connection, settings and recent traffic.
    @ObservationIgnored let feishu = FeishuChannel()
    /// Chat with colleagues, on the same messenger as the review exchange. Made before the
    /// messenger starts, since it registers its kinds.
    @ObservationIgnored private(set) lazy var chat: ChatCenter = {
        let chat = ChatCenter(messenger: peers.messenger,
                              root: BellPaths.supportDirectory.appendingPathComponent("Messages/Conversations", isDirectory: true))
        chat.log = { AppLog("chat").error($0) }
        chat.takesInteractions = { PeerExchange.nudgesEnabled }
        chat.sendsReadReceipts = { UserDefaults.standard.object(forKey: PeerExchange.Key.readReceipts) as? Bool ?? true }
        // Tidying the attachments leaves the stickers' files.
        chat.otherAttachmentsInUse = { [weak self] in self?.stickers.inUse ?? [] }
        return chat
    }()
    /// The user's stickers, kept beside chat's attachments.
    @ObservationIgnored private(set) lazy var stickers: StickerShelf = {
        let shelf = StickerShelf(root: BellPaths.supportDirectory.appendingPathComponent("Messages/Stickers", isDirectory: true),
                                 blobs: peers.messenger.blobs)
        shelf.log = { AppLog("chat").error($0) }
        return shelf
    }()
    /// China's holiday schedule, for 工作日 reminders.
    @ObservationIgnored let holidays = HolidayUpdater()
    /// The sessions Claude Code keeps on disk, past what `tracker.recent` holds.
    @ObservationIgnored let history = HistoryStore()
    /// Summaries being written for tasks.
    @ObservationIgnored private(set) lazy var summaries = TaskSummaries(sessions: self)
    /// Merge requests being checked or submitted from tasks.
    @ObservationIgnored private(set) lazy var mergeRequests = TaskMergeRequests(tasks: tasks)

    /// Polls faster while a panel is visible: the menu bar's, the window, or both.
    @ObservationIgnored private var openPanels = 0
    private var panelOpen: Bool { openPanels > 0 }

    func panelDidShow() {
        openPanels += 1
        if openPanels == 1 {
            pollNow()
            history.refresh()
        }
    }

    func panelDidHide() {
        openPanels = max(openPanels - 1, 0)
    }

    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var pollDelay: Task<Void, Never>?
    @ObservationIgnored private var pollRequested = false
    @ObservationIgnored private var claudePathRevision = 0
    @ObservationIgnored private let log = AppLog("store")
    @ObservationIgnored private let overrideKey = "claudePathOverride"
    /// Transcript summaries by session id, re-read only when the file changes.
    @ObservationIgnored private var transcripts: [String: CachedTranscript] = [:]
    @ObservationIgnored private var hookPoll: Task<Void, Never>?
    @ObservationIgnored private var pendingSave: Task<Void, Never>?
    @ObservationIgnored private var roundsChanged = false
    @ObservationIgnored private var sessionsChanged = false
    private static let saveDelay: Duration = .seconds(1)

    @ObservationIgnored private var gitCache: [String: (snapshot: GitSnapshot?, at: Date)] = [:]
    @ObservationIgnored private var gitReads: [String: Task<GitSnapshot?, Never>] = [:]

    /// The branch checked out in each project folder, by root, for the content header.
    /// A session's own branch can differ: it may run in a worktree.
    private(set) var rootBranches: [String: String] = [:]

    var liveSessions: [Session] { Array(tracker.live.values) }

    /// The branch a session last worked on (`Session.workBranch`), from its file when it
    /// is not listed or was saved before sessions kept their branch.
    func workBranch(of id: String, cwd: String) -> String? {
        if let branch = listedSession(id)?.workBranch { return branch }
        return history.branch(of: id, cwd: cwd)
    }

    /// The same, waiting for the file when it has to be read.
    func readWorkBranch(of id: String, cwd: String) async -> String? {
        if let branch = listedSession(id)?.workBranch { return branch }
        return await HistoryStore.readBranch(of: id, cwd: cwd)
    }

    private func listedSession(_ id: String) -> Session? {
        tracker.live[id] ?? tracker.recent.first { $0.id == id } ?? history.sessions[id]
    }

    /// Where each live session runs, by id: worked out once per process, not per drawing.
    private(set) var hosts: [String: SessionHost] = [:]
    @ObservationIgnored private var hostPIDs: [String: Int32] = [:]

    private func updateHosts() {
        var next: [String: SessionHost] = [:]
        var pids: [String: Int32] = [:]
        for session in tracker.live.values {
            if hostPIDs[session.id] == session.pid, let known = hosts[session.id] {
                next[session.id] = known
            } else if let host = TerminalJumper.host(of: session) {
                next[session.id] = host
            } else {
                continue
            }
            pids[session.id] = session.pid
        }
        hostPIDs = pids
        if next != hosts { hosts = next }
    }

    func toggleProjectPin(_ id: String) {
        if pinnedProjects.contains(id) {
            pinnedProjects.removeAll { $0 == id }
        } else {
            pinnedProjects.insert(id, at: 0)
        }
        UserDefaults.standard.set(pinnedProjects, forKey: Self.pinnedProjectsKey)
    }

    /// Takes a project with nothing open off the sidebar, pin and all, 更早的项目 included.
    /// Only LUMO's list changes; its next session brings it back.
    func forgetProject(_ root: String) {
        let before = tracker
        tracker.forgetClosed(project: root)
        save(ifChangedFrom: before)
        if pinnedProjects.contains(root) { toggleProjectPin(root) }
        hiddenProjects[root] = Date()
        UserDefaults.standard.set(hiddenProjects, forKey: Self.hiddenProjectsKey)
    }

    /// Names a session in LUMO only; Claude Code has no way to be told. The name is
    /// the user's own writing, so it is on disk before it shows: when saving fails, the
    /// session keeps its old name and the error goes back to the field.
    func rename(_ session: Session, to title: String) throws {
        var next = tracker
        next.rename(session.id, to: title)
        guard next.titles != tracker.titles else { return }
        do {
            try SavedState.save(next.titles, to: SavedState.titlesFile)
        } catch {
            log.error("saving session names failed: \(String(describing: error))")
            throw error
        }
        let before = tracker
        tracker = next
        save(ifChangedFrom: before)
    }

    func workspaceSnapshot(cwd: String, force: Bool) async -> GitSnapshot? {
        if let running = gitReads[cwd] { return await running.value }
        let now = Date()
        gitCache = gitCache.filter { now.timeIntervalSince($0.value.at) < 5 }
        if !force, let cached = gitCache[cwd] { return cached.snapshot }
        let task = Task { await GitSnapshot.load(cwd: cwd) }
        gitReads[cwd] = task
        let snapshot = await task.value
        gitCache[cwd] = (snapshot, Date())
        gitReads[cwd] = nil
        return snapshot
    }

    func start() {
        tasks.load()
        requirements.load()
        tasks.onRemove = { [weak requirements] task in requirements?.forget(task: task.id, title: task.title) }
        mergeRequests.startWatching()
        stats.startWatching()
        tracker.restore(
            SavedState.load([String: HookState].self, from: SavedState.roundsFile) ?? [:],
            sessions: SavedState.load([Session].self, from: SavedState.sessionsFile) ?? [],
            titles: SavedState.load([String: String].self, from: SavedState.titlesFile) ?? [:]
        )
        feishu.readState = { [weak self] in
            guard let self else { return ([], [], []) }
            return (Array(self.tracker.live.values), self.tracker.recent, self.tasks.tasks)
        }
        hooks.start { [weak self] event in self?.applyHook(event) }
        pollNow()
    }

    /// Wakes the loop, or queues one refresh behind the command already running.
    func pollNow() {
        pollRequested = true
        pollDelay?.cancel()
        guard loop == nil else { return }
        loop = Task { await runLoop() }
    }

    /// A hook event: show it at once, and poll within 0.3 s so a session that just
    /// started or ended shows too. Events in a burst share one poll.
    func applyHook(_ event: HookEvent) {
        log.debug("hook \(event.event) session \(AppLog.short(event.session))\(event.tool.map { " tool=" + $0 } ?? "")")
        if event.event == "StopFailure" {
            log.warning("session \(AppLog.short(event.session)) failed: \(event.error ?? "unknown")")
        }
        // Which work keeps a finished turn showing 后台在跑, to tell real work from watches.
        if let tasks = event.backgroundTasks {
            log.info("session \(AppLog.short(event.session)) ended its turn with background tasks: \(tasks.joined(separator: " | "))")
        }
        hooks.noteEvent()
        let before = tracker
        tracker.applyHook(event)
        logChanges(from: before.live)
        save(ifChangedFrom: before)
        // Before the first poll nothing is listed and nothing changes here.
        if tracker.live != before.live {
            notifier.update(tracker.live)
            feishu.sessionsChanged(tracker.live)
        }
        guard ["SessionStart", "SessionEnd", "UserPromptSubmit", "PermissionRequest", "Notification", "Stop", "StopFailure"].contains(event.event),
              hookPoll == nil else { return }
        hookPoll = Task {
            try? await Task.sleep(for: .milliseconds(300))
            hookPoll = nil
            pollNow()
        }
    }

    private func logChanges(from before: [String: Session]) {
        guard before != tracker.live else { return }
        SessionLog.changes(from: before, to: tracker.live).forEach { log.info($0) }
    }

    /// Keeps hook state and the session list across restarts. Each file is a few KB.
    /// Every tool call changes them, so writes wait a moment and go out together.
    /// The user went back to the session or opened its detail: a finished round stops
    /// standing out.
    func markSeen(_ id: String) {
        mark { $0.markSeen(id) }
    }

    /// 全部标为已读: every finished round stops standing out.
    func markAllSeen() {
        mark { $0.markAllSeen() }
    }

    /// 标为未读: an idle session to come back to stands out as 做完 again.
    func markUnseen(_ id: String) {
        mark { $0.markUnseen(id, at: Date()) }
    }

    private func mark(_ change: (inout SessionTracker) -> Void) {
        let before = tracker
        change(&tracker)
        logChanges(from: before.live)
        save(ifChangedFrom: before)
    }

    private func save(ifChangedFrom before: SessionTracker) {
        if tracker.rounds != before.rounds { roundsChanged = true }
        if tracker.live != before.live || tracker.recent != before.recent { sessionsChanged = true }
        guard roundsChanged || sessionsChanged, pendingSave == nil else { return }
        pendingSave = Task {
            try? await Task.sleep(for: Self.saveDelay)
            guard !Task.isCancelled else { return }
            pendingSave = nil
            saveNow()
        }
    }

    /// Writes what is waiting; also called on quit, so nothing waiting is lost.
    func saveNow() {
        pendingSave?.cancel()
        pendingSave = nil
        tasks.saveNow()
        requirements.saveNow()
        do {
            if roundsChanged {
                try SavedState.save(tracker.rounds, to: SavedState.roundsFile)
                roundsChanged = false
            }
            if sessionsChanged {
                try SavedState.save(tracker.savedSessions, to: SavedState.sessionsFile)
                sessionsChanged = false
            }
        } catch {
            log.error("saving state failed: \(String(describing: error))")
        }
    }

    func useClaude(at path: String) {
        UserDefaults.standard.set(path, forKey: overrideKey)
        claudePathRevision += 1
        claude = .locating
        tracker.invalidatePendingClosures()
        pollNow()
    }

    /// Each poll starts `claude agents`, about 0.1 s of CPU and 160 MB at its peak. With
    /// the hooks connected, every start, end, prompt and stop already polls within
    /// 0.3 s, so the timer only catches what no hook reports: an Esc, a closed terminal.
    private var interval: Duration {
        // Went idle mid-round: look again once the grace for a late Stop has passed.
        if tracker.needsRecheck { return .seconds(3.2) }
        if panelOpen { return .seconds(2) }
        if hooks.isReady { return tracker.live.isEmpty ? .seconds(60) : .seconds(20) }
        return tracker.live.isEmpty ? .seconds(30) : .seconds(10)
    }

    private func runLoop() async {
        defer { loop = nil }
        while !Task.isCancelled {
            pollRequested = false
            let revision = claudePathRevision
            let executable = await resolveClaude(revision: revision)
            if let executable { await refresh(executable: executable, revision: revision) }
            if pollRequested { continue }
            guard executable != nil else { return }
            let interval = interval
            let delay = Task { _ = try? await Task.sleep(for: interval) }
            pollDelay = delay
            await delay.value
            pollDelay = nil
        }
    }

    private func resolveClaude(revision: Int) async -> URL? {
        if case .ready(let url) = claude { return url }
        let override = UserDefaults.standard.string(forKey: overrideKey)
        let found = await ClaudeCLI.locate(override: override)
        guard !Task.isCancelled, revision == claudePathRevision else { return nil }
        claude = found.map(ClaudeState.ready) ?? .notFound
        if found == nil { log.error("claude executable not found") }
        return found
    }

    private func refresh(executable: URL, revision: Int) async {
        do {
            let snapshot = try await ClaudeCLI.snapshot(executable: executable)
            // LUMO's own question and requirement runs are not sessions of the user's.
            let records = snapshot.records.filter { !BackgroundClaude.isUnlisted(cwd: $0.cwd) }
            let roots = Set(tracker.recent.map(\.project.root))
            let files = await Self.readFiles(records, roots: roots, cache: transcripts)
            guard !Task.isCancelled, revision == claudePathRevision else { return }
            listIncomplete = !snapshot.isComplete
            transcripts = files.transcripts
            if rootBranches != files.branches { rootBranches = files.branches }
            var next = tracker
            next.applyPoll(
                records,
                at: Date(),
                isComplete: snapshot.isComplete,
                project: { files.projects[$0] ?? ProjectInfo(root: $0, branch: nil) },
                transcript: { files.transcripts[$0]?.summary },
                checkout: { files.checkouts[$0] }
            )
            if next != tracker {
                let before = tracker
                tracker = next
                logChanges(from: before.live)
                save(ifChangedFrom: before)
            }
            // Every poll, not only on a change: a session restored at launch may already
            // have moved before the task was told.
            tasks.follow(tracker.live.values)
            transcripts = transcripts.filter { tracker.live[$0.key] != nil }
            updateHosts()
            notifier.update(tracker.live)
            feishu.sessionsChanged(tracker.live)
            if listFailed { listFailed = false }
        } catch {
            guard !Task.isCancelled, revision == claudePathRevision else { return }
            tracker.invalidatePendingClosures()
            log.warning("claude agents failed: \(String(describing: error))")
            listFailed = true
        }
    }

    /// Reads `.git` and the end of each transcript, off the main actor. A transcript is
    /// re-read only when its modification time changed since the last poll, and followed
    /// for the checkout its session works in (`WorkCheckout`) from where the last poll
    /// stopped. `roots` adds the folders of projects with only closed sessions, for their
    /// branch.
    nonisolated private static func readFiles(
        _ records: [AgentRecord],
        roots: Set<String>,
        cache: [String: CachedTranscript]
    ) async -> (projects: [String: ProjectInfo], branches: [String: String],
                transcripts: [String: CachedTranscript], checkouts: [String: String]) {
        var projects: [String: ProjectInfo] = [:]
        for cwd in Set(records.map(\.cwd)) {
            projects[cwd] = ProjectInfo.lookup(cwd: cwd)
        }
        var branches: [String: String] = [:]
        for root in roots.union(projects.values.map(\.root)) {
            branches[root] = ProjectInfo.lookup(cwd: root).branch
        }
        var transcripts = cache
        var checkouts: [String: String] = [:]
        for record in records where record.pid != nil {
            let cached = cache[record.sessionId]
            guard let url = cached.flatMap({ FileManager.default.fileExists(atPath: $0.url.path) ? $0.url : nil })
                ?? Transcript.locate(sessionID: record.sessionId, cwd: record.cwd)
            else { continue }
            let modified = Transcript.modificationDate(url)
            if let cached, cached.url == url, cached.summary.modifiedAt == modified {
                transcripts[record.sessionId] = cached
            } else if let summary = Transcript.read(url) {
                let launch = projects[record.cwd] ?? ProjectInfo.lookup(cwd: record.cwd)
                let previous = cached?.url == url ? cached?.scan : nil
                let scan = WorkCheckout.scan(url, launch: launch, after: previous) ?? previous
                transcripts[record.sessionId] = CachedTranscript(url: url, summary: summary, scan: scan)
            }
            // A worktree removed since, as after merging, no longer holds the session.
            if let checkout = transcripts[record.sessionId]?.scan?.checkout, isDirectory(checkout) {
                checkouts[record.sessionId] = checkout
                if projects[checkout] == nil { projects[checkout] = ProjectInfo.lookup(cwd: checkout) }
            }
        }
        return (projects, branches, transcripts, checkouts)
    }

    nonisolated private static func isDirectory(_ path: String) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &directory) && directory.boolValue
    }
}

struct CachedTranscript: Sendable {
    let url: URL
    let summary: TranscriptSummary
    /// How far the transcript was followed for its session's checkout.
    let scan: WorkCheckout.Scan?
}
