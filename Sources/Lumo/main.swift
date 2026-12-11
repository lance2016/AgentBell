import AppKit
import BellCore
import BellSupport
import BellUI
import PeerChat

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private static let runningKey = "app.running"
    private let store = SessionStore()
    private var panel: PanelController?
    private var window: PanelController?
    private var statusItem: StatusItemController?
    private var desktop: DesktopIconController?
    private var settings: SettingsWindowController?
    private var setup: SetupWindowController?
    private var reviews: ReviewStore?
    private var remoteReviews: RemoteReviews?
    private var remoteRequirements: RemoteRequirements?
    private var weekly: WeeklyStore?
    private var reminders: MilestoneReminders?
    private var dailyReminders: DailyReminders?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let running = Self.otherCopy() {
            handOver(to: running)
            return
        }
        let info = Bundle.main.infoDictionary
        let log = AppLog("app")
        log.info("LUMO \(info?["CFBundleShortVersionString"] as? String ?? "dev") started on macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
        // Set until a clean quit: still set at launch, the last run crashed or was killed.
        if UserDefaults.standard.bool(forKey: Self.runningKey) {
            log.warning("the last run did not quit normally: it crashed or was force quit")
        }
        UserDefaults.standard.set(true, forKey: Self.runningKey)
        installMainMenu()
        let settings = SettingsWindowController(store: store)
        let setup = SetupWindowController(store: store)
        settings.openSetup = { setup.show() }
        let reviews = ReviewStore(sessions: store)
        let review = ReviewWindowController(store: store, reviews: reviews, openSettings: { settings.showWorkflows(.review) })
        let weekly = WeeklyStore(sessions: store)
        let reports = WeeklyWindowController(store: store, weekly: weekly, openSettings: { settings.showWorkflows(.weekly) })
        let summary = TaskSummaryWindowController(store: store)
        let panel = PanelController(store: store, reviews: reviews, weekly: weekly, presentation: .popover)
        let window = PanelController(store: store, reviews: reviews, weekly: weekly, presentation: .window)
        panel.openSettings = { settings.show() }
        window.openSettings = { settings.show() }
        store.peers.openSettings = { settings.showProfile() }
        store.peers.openConversation = { [weak store, weak panel, weak window] device in
            guard let store, let peer = store.peers.peers.first(where: { $0.deviceID == device }) else { return }
            (Entry.menuBar ? panel : window)?.openConversation(store.chat.conversation(with: peer).id)
        }
        // Use the work window for normal report navigation. A detached window is optional.
        review.openTask = { [weak panel, weak window] id in (Entry.menuBar ? panel : window)?.openTask(id) }
        review.isWatchedInPanel = { [weak panel, weak window] id in
            [panel, window].contains { $0?.isWatchingReport(id, on: .reviews) == true }
        }
        reports.isWatchedInPanel = { [weak panel, weak window] id in
            [panel, window].contains { $0?.isWatchingReport(id, on: .weekly) == true }
        }
        for controller in [panel, window] {
            controller.openReview = { review.show(selecting: $0) }
            controller.openWeekly = { reports.show(selecting: $0) }
            controller.openWorkflowSettings = { settings.showWorkflows($0) }
            controller.openTransferSettings = { settings.showTransfer() }
            controller.openSummary = { summary.show($0) }
            controller.installUpdate = { [weak self] in self?.installUpdate() }
        }
        let openBackground = { [weak self] (work: BackgroundWork, id: String) in
            switch work {
            case .review: window.openReport(id, on: .reviews)
            case .incoming: window.openReport(PeerExchange.selectionPrefix + id, on: .reviews)
            case .message: (Entry.menuBar ? panel : window).openConversation(id)
            case .assigned: window.reviewAssigned(id.isEmpty ? nil : id)
            case .weekly: window.openReport(id, on: .weekly)
            case .task:
                if let task = UUID(uuidString: id) { (Entry.menuBar ? panel : window).openTask(task) }
            case .requirement:
                if let requirement = UUID(uuidString: id) { (Entry.menuBar ? panel : window).openRequirement(requirement) }
            case .access:
                settings.showChannels()
            case .reminder:
                break
            case .update:
                self?.installUpdate()
            case .setup:
                setup.show()
            }
        }
        // In the Dock and the app switcher while the window is open, as a regular app.
        window.onVisibilityChange = { [weak window] shown in
            if let window { DockPresence.set(ObjectIdentifier(window), open: shown) }
        }
        let statusItem = StatusItemController(store: store, panel: panel)
        statusItem.openSettings = { settings.show() }
        statusItem.checkForUpdates = { [weak self] in self?.checkForUpdates() }

        let desktop = DesktopIconController(store: store)
        desktop.onClick = { [weak window] in window?.toggleFromIcon() }
        desktop.openWindow = { [weak window] in window?.show() }
        desktop.openQuickLinks = { [weak window] in window?.openQuickLinks() }
        // Both 设置… open the pane last shown, as the menu bar's does.
        desktop.openSettings = { settings.show() }
        desktop.openSession = { [weak window] id in window?.open(sessionID: id) }
        desktop.checkForUpdates = { [weak self] in self?.checkForUpdates() }
        // A bubble or a notification for a session that has ended opens the panel instead;
        // the window when the menu bar icon is off. Both land in the same place.
        let openNoticeSession = { [weak panel, weak window] (id: String) -> Void in
            (Entry.menuBar ? panel : window)?.open(sessionID: id)
        }
        desktop.bubbles.onOpen = { id in
            if let background = BackgroundWork.parse(id) {
                openBackground(background.work, background.id)
            } else {
                openNoticeSession(id)
            }
        }
        store.notifier.onChanges = { [weak desktop] changes in desktop?.applyNotices(changes) }
        desktop.bubbles.onEvict = { [weak store] notices in store?.notifier.evicted(notices) }
        desktop.bubbles.onSnooze = { [weak store] notice in store?.notifier.snooze(notice) }
        desktop.bubbles.onPutAway = { [weak store] id in store?.notifier.clearDelivered(id) }
        // The menu bar menu offers 收起所有气泡 while bubbles are up.
        statusItem.bubbles = desktop.bubbles
        store.notifier.onOpen = openNoticeSession
        store.notifier.onOpenWorkspace = { [weak panel, weak window] in
            (Entry.menuBar ? panel : window)?.showUnprompted()
        }
        store.notifier.onOpenBackground = openBackground
        store.summaries.onFinish = { [weak store] id, title, body, failed in
            store?.notifier.postBackground(.task, id: id.uuidString, title: title, body: body,
                                           kind: failed ? .failed : .done)
        }

        self.settings = settings
        self.setup = setup
        self.reviews = reviews
        self.weekly = weekly
        self.panel = panel
        self.window = window
        self.statusItem = statusItem
        self.desktop = desktop
        applyEntries()
        GlobalHotKeys.shared.onPress = { [weak self] in self?.perform($0) }
        GlobalHotKeys.shared.apply()
        NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.applyEntries()
                GlobalHotKeys.shared.apply()
            }
        }
        store.start()
        setup.checkAtLaunch()
        // A jump without the ring says why, once a run: the user saw nothing happen.
        var toldNoRing = false
        TerminalHighlight.onSkipped = { [weak store] in
            guard !toldNoRing, let store else { return }
            toldNoRing = true
            store.notifier.postBackground(.setup, id: SetupStep.accessibility.rawValue,
                                          title: "跳过去了，但没标出是哪个分屏",
                                          body: "打开辅助功能后，跳回时会用一圈边框标出来。点一下去打开",
                                          kind: .lightReminder)
        }
        store.feishu.start()
        store.peers.onReceive = { [weak store] item in
            let message = item.message
            let title = switch message.kind {
            case .test: "\(message.from) 发来一条测试消息"
            case .message: "\(message.from)"
            case .review, .nudge: "\(message.from) 发来审查报告"
            }
            let body = message.kind == .message
                ? message.text ?? ""
                : [message.repository, item.header?.range].compactMap { $0 }.joined(separator: " · ")
            store?.notifier.postBackground(.incoming, id: item.id, title: title,
                                           body: body.isEmpty ? item.title : body, kind: .message)
        }
        // Stickers first: tidying chat's attachments must know which files they keep.
        store.stickers.load()
        store.chat.load()
        // A message lands in its conversation; it rings unless that conversation is open in front.
        store.chat.onReceive = { [weak store, weak panel, weak window] conversation, message in
            guard let store, !conversation.muted,
                  ![panel, window].contains(where: { $0?.isReadingConversation(conversation.id) == true }) else { return }
            store.notifier.postBackground(.message, id: conversation.id,
                                          title: [conversation.avatar, conversation.name].compactMap { $0 }.joined(separator: " "),
                                          body: message.content.preview, kind: .message)
        }
        // 戳一戳 in chat: the mascot reacts, and a notification unless the conversation is open.
        store.chat.onInteraction = { [weak store, weak panel, weak window, weak desktop] conversation, message in
            guard let store, !conversation.muted else { return }
            desktop?.poke()
            guard ![panel, window].contains(where: { $0?.isReadingConversation(conversation.id) == true }) else { return }
            let what = message.content.action == ChatInteraction.poke ? "戳了戳你" : message.content.text ?? "戳了戳你"
            store.notifier.postBackground(.message, id: conversation.id,
                                          title: [conversation.avatar, conversation.name].compactMap { $0 }.joined(separator: " "),
                                          body: what, kind: .message)
        }
        store.peers.start(movingMessagesTo: store.chat)
        reviews.assigned.onNew = { [weak store] new in
            guard let store else { return }
            if new.count > 2 {
                store.notifier.postBackground(.assigned, id: "", title: "有 \(new.count) 个 MR 等你审查",
                                              body: new.map { "!\($0.iid)" }.joined(separator: "、"), kind: .message)
                return
            }
            for request in new {
                let who = request.authorName.isEmpty ? request.authorUsername : request.authorName
                store.notifier.postBackground(.assigned, id: request.url, title: "\(who) 请你审查 !\(request.iid)",
                                              body: request.title, kind: .message)
            }
        }
        followAssigned(reviews.assigned)
        reviews.reload()
        // Reviews asked for in Feishu, and Feishu cards when reviews end.
        let remoteReviews = RemoteReviews(channel: store.feishu, reviews: reviews) { [weak store] in
            store.map { ReviewPreference.projects(in: $0).map { URL(fileURLWithPath: $0, isDirectory: true) } } ?? []
        }
        store.feishu.onReview = { [weak remoteReviews] message, text in remoteReviews?.handle(message, text: text) }
        reviews.onEnd = { [weak remoteReviews] job, ending in remoteReviews?.ended(job, ending) }
        self.remoteReviews = remoteReviews
        // Requirements asked for in Feishu.
        let remoteRequirements = RemoteRequirements(channel: store.feishu, store: store.requirements,
                                                    task: { [weak store] id in store?.tasks.task(id) }) { [weak store] requirement in
            let who = requirement.reporter?.name.isEmpty == false ? requirement.reporter!.name : "飞书里有人"
            let what = switch requirement.kind {
            case .feature: "提了需求 \(requirement.code)"
            case .bug: "报了 Bug \(requirement.code)"
            case .supplement: "补充了 " + (requirement.parentID.flatMap { store?.requirements.requirement($0)?.code } ?? "需求")
            }
            store?.notifier.postBackground(.requirement, id: requirement.id.uuidString,
                                           title: "\(who) \(what)", body: requirement.title, kind: .message)
        }
        store.feishu.onRequirement = { [weak remoteRequirements] message, text, card in
            remoteRequirements?.handle(message, text: text, card: card)
        }
        store.feishu.myRequirements = { [weak remoteRequirements] openID in remoteRequirements?.list(for: openID) ?? RequirementProgress.list([], tasks: { _ in nil }) }
        store.requirements.onStatusChange = { [weak remoteRequirements] before, after in
            remoteRequirements?.statusChanged(from: before, to: after)
        }
        store.feishu.isRequirementCard = { [weak remoteRequirements] id in remoteRequirements?.isCard(id) ?? false }
        // Questions about a project's code run the Claude Code sessions use.
        store.feishu.questions.claude = { [weak store] () -> URL? in
            guard case .ready(let url)? = store?.claude else { return nil }
            return url
        }
        store.feishu.onRequirementCard = { [weak remoteRequirements] click in remoteRequirements?.handleCard(click) }
        // Development started from Feishu: Claude hosted here, a task for each session.
        store.feishu.dev.claude = store.feishu.questions.claude
        store.feishu.tools.claude = store.feishu.questions.claude
        store.feishu.dev.makeTask = { [weak store] title, note in
            guard let store, let task = store.tasks.add(title: title) else { return nil }
            store.tasks.update(task.id) { current in
                var next = current
                next.note = note
                next.status = .inProgress
                return next
            }
            return task.id
        }
        store.feishu.dev.linkTask = { [weak store] session, id in store?.tasks.link(session, to: id) }
        store.feishu.dev.openInTerminal = { [weak store] record in
            guard case .ready(let claude)? = store?.claude else { return false }
            do {
                try await TerminalJumper.launchClaude(in: TerminalApp.current, executable: claude,
                                                      directory: record.directory, resumeSessionID: record.id) {}
                return true
            } catch {
                return false
            }
        }
        store.feishu.draftRequirement = { [weak remoteRequirements] message, draft, document in
            await remoteRequirements?.written(draft, from: message, document: document) ?? ""
        }
        // 申请开通 from Feishu waits in Settings; the bubble says so.
        store.feishu.access.onRequest = { [weak store] request in
            guard let store else { return }
            let via = store.feishu.bots.count > 1 ? store.feishu.bot(request.bot).map { "经 \($0.title) · " } ?? "" : ""
            store.notifier.postBackground(.access, id: request.id.uuidString,
                                          title: "\(request.name) 申请开通飞书机器人",
                                          body: via + "想用：\(RemoteCapability.summary(request.capabilities))。在设置 › 飞书机器人里处理",
                                          kind: .message)
        }
        remoteRequirements.start()
        self.remoteRequirements = remoteRequirements
        store.peers.hasReviewed = { [weak reviews] mergeRequest, head in
            reviews?.records.contains { record in
                record.head == head && record.mergeRequest.map { NudgePolicy.same($0, mergeRequest) } == true
            } ?? false
        }
        // 催审查: a report a reviewer sent back for the MR's latest commit counts as reviewed.
        store.feishu.chase.reportedBy = { [weak store] mergeRequest, head, reviewer in
            guard let peers = store?.peers, head.count >= 7 else { return false }
            return peers.inbox.contains { item in
                guard item.message.kind == .review, let header = item.header, let reported = header.head, reported.count >= 7,
                      head.hasPrefix(reported) || reported.hasPrefix(head),
                      header.mergeRequest.map({ NudgePolicy.same($0, mergeRequest) }) == true else { return false }
                if let id = item.message.senderID, let peer = peers.peers.first(where: { $0.deviceID == id }) {
                    return peer.isPerson(reviewer.text)
                }
                return [reviewer.name, reviewer.username].contains {
                    !$0.isEmpty && $0.caseInsensitiveCompare(item.message.sender) == .orderedSame
                }
            }
        }
        store.peers.onNudge = { [weak store, weak reviews, weak desktop] message, rings in
            reviews?.assigned.refresh()
            guard rings, let store, let mergeRequest = message.mergeRequest else { return }
            let number = ReviewHeader.number(ofMergeRequest: mergeRequest).map { "!\($0) " } ?? ""
            store.notifier.postBackground(.assigned, id: mergeRequest, title: "\(message.from) 戳了戳你",
                                          body: "请审查 \(number)\(message.title ?? "")", kind: .message)
            desktop?.poke()
        }
        reviews.assigned.start()
        // 早报: GitLab, requirements and the working day come from here.
        store.feishu.briefs.assigned = reviews.assigned
        store.feishu.briefs.holidays = store.holidays
        store.feishu.briefs.newRequirements = { [weak store] in
            store?.requirements.requirements.filter { $0.status == .new }.sorted { $0.number < $1.number } ?? []
        }
        store.feishu.briefs.start()
        let reminders = MilestoneReminders(tasks: store.tasks, notifier: store.notifier)
        reminders.start()
        self.reminders = reminders
        let dailyReminders = DailyReminders(notifier: store.notifier, holidays: store.holidays)
        dailyReminders.start()
        self.dailyReminders = dailyReminders
        // Quiet, like a light reminder: a bubble that fades, a banner only without bubbles.
        store.updates.onFound = { [weak store] release in
            store?.notifier.postBackground(.update, id: release.version,
                                           title: "\(AppBrand.displayName) \(release.version) 可以更新了",
                                           body: "点一下安装，装好后重启即可", kind: .lightReminder)
        }
        store.updates.start()
        UpdateInstaller.confirmStartup(arguments: CommandLine.arguments)
        AppRegistration.refreshIfChanged()
    }

    /// The MRs 待我审查 listed last time; one that leaves the list takes its notice with it.
    private var assignedURLs: Set<String> = []

    private func followAssigned(_ assigned: AssignedReviewStore) {
        let urls = withObservationTracking {
            Set(assigned.requests.map(\.url))
        } onChange: { [weak self, weak assigned] in
            Task { @MainActor in
                if let assigned { self?.followAssigned(assigned) }
            }
        }
        var gone = Array(assignedURLs.subtracting(urls))
        // The one that stood for several, once none is left.
        if urls.isEmpty && !assignedURLs.isEmpty { gone.append("") }
        assignedURLs = urls
        if !gone.isEmpty { store.notifier.withdrawBackground(.assigned, ids: gone, kind: .message) }
    }

    /// Another copy already running, such as `/Applications` next to `build/`. Two would
    /// compete for the hook socket and post every notification twice.
    private static func otherCopy() -> NSRunningApplication? {
        guard let id = Bundle.main.bundleIdentifier else { return nil }
        return NSRunningApplication.runningApplications(withBundleIdentifier: id)
            .first { $0 != .current && !$0.isTerminated }
    }

    /// The copy already running stays: it is reopened, which shows its window, and this
    /// one quits. `open -a` sends the reopen; `NSWorkspace.openApplication` only
    /// activates a running app, which shows nothing for a menu bar app.
    private func handOver(to running: NSRunningApplication) {
        guard let url = running.bundleURL else {
            NSApp.terminate(nil)
            return
        }
        let reopen = Process()
        reopen.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        reopen.arguments = ["-a", url.path]
        reopen.terminationHandler = { _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
        do {
            try reopen.run()
        } catch {
            NSApp.terminate(nil)
        }
    }

    /// Shows the ways in that Settings has on. Settings keeps one of them on; should both
    /// be off anyway, the menu bar icon stays.
    private func applyEntries() {
        let desktopOn = Entry.desktop
        statusItem?.setVisible(Entry.menuBar || !desktopOn)
        desktop?.applySize(Entry.desktopSize)
        desktop?.setVisible(desktopOn)
        desktop?.bubbles.enabled = Notifier.isOn(Notifier.Key.bubble)
    }

    /// The global shortcuts. The menu bar panel, or the window when the icon is off, as
    /// a notification opens.
    private func perform(_ shortcut: Shortcut) {
        guard let target = Entry.menuBar ? panel : window else { return }
        switch shortcut {
        case .openPanel:
            target.toggleUnprompted()
        case .jumpToWaiting:
            if let session = PanelLayout.nextAttention(store.liveSessions) {
                target.open(sessionID: session.id)
            } else {
                target.showUnprompted()
            }
        case .dismissBubble:
            desktop?.bubbles.dismissTop()
        case .toggleMeeting:
            if MeetingMode.shared.isOn {
                MeetingMode.shared.end()
            } else {
                MeetingMode.shared.start(.untilEnded)
            }
        }
    }

    /// A click on the Dock icon, or opening the app again from Finder.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        window?.show()
        return false
    }

    /// Reviews, weekly reports and summaries being written live only in this run. Quitting asks first, then stops
    /// their claude processes, which would otherwise run on unseen and use up quota.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let runningReviews = reviews?.jobs.filter(\.running).map(\.id) ?? []
        let runningWeekly = weekly?.jobs.filter(\.running).map(\.id) ?? []
        let count = runningReviews.count + runningWeekly.count + store.summaries.runningCount
        guard count > 0 else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "还有 \(count) 项审查、周报或小结没完成"
        alert.informativeText = "退出会中止它们，结果不会保存，下次需要重新开始。"
        alert.addButton(withTitle: "退出")
        alert.addButton(withTitle: "取消")
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else {
            store.updates.quitCancelled()
            return .terminateCancel
        }
        runningReviews.forEach { reviews?.cancel($0) }
        runningWeekly.forEach { weekly?.cancel($0) }
        store.summaries.cancelAll()
        return .terminateNow
    }

    /// Releases the socket, so the next launch finds no stale file, and writes the state
    /// still waiting to be saved.
    func applicationWillTerminate(_ notification: Notification) {
        AppLog("app").info("LUMO quit")
        UserDefaults.standard.set(false, forKey: Self.runningKey)
        store.hooks.stop()
        store.feishu.stop()
        store.saveNow()
        store.updates.quitting()
    }

    /// Quitting LUMO never touches a Claude session.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// Shown while the session window puts LUMO in the Dock. The Edit menu also
    /// gives text fields their ⌘C, ⌘V and ⌘A; ⌘W and ⌘M come from the Window menu.
    private func installMainMenu() {
        let main = NSMenu()

        let app = NSMenu()
        app.addItem(withTitle: "关于 \(AppBrand.displayName)", action: #selector(showAbout), keyEquivalent: "").target = self
        app.addItem(withTitle: "检查更新…", action: #selector(checkForUpdates), keyEquivalent: "").target = self
        app.addItem(.separator())
        app.addItem(withTitle: "设置…", action: #selector(showSettings), keyEquivalent: ",").target = self
        app.addItem(.separator())
        app.addItem(withTitle: "隐藏 \(AppBrand.displayName)", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "退出 \(AppBrand.displayName)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        main.addItem(submenu: app, title: AppBrand.displayName)

        let edit = NSMenu(title: "编辑")
        edit.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        main.addItem(submenu: edit, title: "编辑")

        // The workspace's pages in the sidebar's order, the detail's tabs and the sidebar.
        let view = NSMenu(title: "显示")
        let pages = ["待处理", "开发任务", ToolPage.requirements.title, ReportPage.reviews.title, ReportPage.weekly.title]
            + PanelController.shortcutPages.map(\.title)
        for (index, title) in pages.enumerated() {
            // ⌘1–⌘9, then ⌘0 for the tenth; any later page has no shortcut.
            let key = index < 9 ? "\(index + 1)" : index == 9 ? "0" : ""
            let item = view.addItem(withTitle: title, action: #selector(showWorkspacePage(_:)), keyEquivalent: key)
            item.tag = index + 1
            item.target = self
            // 数据 sits under 周报, as in the sidebar, without a shortcut of its own.
            if title == ReportPage.weekly.title {
                view.addItem(withTitle: ToolPage.stats.title, action: #selector(showStatsPage), keyEquivalent: "").target = self
            }
        }
        view.addItem(.separator())
        view.addItem(withTitle: "显示下一个标签", action: #selector(showNextDetailTab), keyEquivalent: "\t")
            .keyEquivalentModifierMask = [.control]
        view.items.last?.target = self
        // ⇧Tab arrives as the back-tab character, U+0019.
        view.addItem(withTitle: "显示上一个标签", action: #selector(showPreviousDetailTab), keyEquivalent: "\u{19}")
            .keyEquivalentModifierMask = [.control, .shift]
        view.items.last?.target = self
        view.addItem(.separator())
        // Retitled 展开侧栏 while it is folded (`validateMenuItem`).
        view.addItem(withTitle: "收起侧栏", action: #selector(toggleWorkspaceSidebar), keyEquivalent: "s")
            .keyEquivalentModifierMask = [.control, .command]
        view.items.last?.target = self
        main.addItem(submenu: view, title: "显示")

        let workspace = NSMenu(title: "工作台")
        // Retitled for the page: 新建会话, 新建任务, 新建代码审查 or 生成周报.
        workspace.addItem(withTitle: "新建会话", action: #selector(newInWorkspace), keyEquivalent: "n").target = self
        workspace.addItem(withTitle: "记问题", action: #selector(captureWorkspaceIssue), keyEquivalent: "n")
            .keyEquivalentModifierMask = [.command, .shift]
        workspace.items.last?.target = self
        workspace.addItem(.separator())
        workspace.addItem(withTitle: "搜索当前页", action: #selector(searchWorkspace), keyEquivalent: "f").target = self
        workspace.addItem(withTitle: "全局搜索", action: #selector(searchAllWorkspaces), keyEquivalent: "f")
            .keyEquivalentModifierMask = [.command, .shift]
        workspace.items.last?.target = self
        workspace.addItem(.separator())
        workspace.addItem(withTitle: "聚焦会话列表", action: #selector(focusWorkspaceSessionList), keyEquivalent: "l")
            .keyEquivalentModifierMask = [.command, .control]
        workspace.items.last?.target = self
        workspace.addItem(withTitle: "查看详情", action: #selector(showWorkspaceDetail), keyEquivalent: "i").target = self
        workspace.addItem(.separator())
        // Not on each tool page: one place for files in and out, in Settings.
        workspace.addItem(withTitle: "导入与导出工具配置…", action: #selector(showTransferSettings), keyEquivalent: "").target = self
        main.addItem(submenu: workspace, title: "工作台")

        let windows = NSMenu(title: "窗口")
        windows.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windows.addItem(withTitle: "缩放", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        // AppKit retitles this item to 退出全屏幕 while the window is in full screen.
        windows.addItem(withTitle: "进入全屏幕", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
            .keyEquivalentModifierMask = [.control, .command]
        windows.addItem(.separator())
        windows.addItem(withTitle: "关闭", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        main.addItem(submenu: windows, title: "窗口")
        NSApp.windowsMenu = windows

        NSApp.mainMenu = main
    }

    private var activeWorkspace: PanelController? {
        [panel, window].compactMap { $0 }.first { $0.isKeyWorkspace }
    }

    @objc private func searchWorkspace() { activeWorkspace?.searchCurrentPage() }
    @objc private func searchAllWorkspaces() { activeWorkspace?.searchGlobally() }
    @objc private func focusWorkspaceSessionList() { activeWorkspace?.focusSessionList() }
    @objc private func newInWorkspace() { activeWorkspace?.newOnCurrentPage() }
    @objc private func captureWorkspaceIssue() { activeWorkspace?.captureIssue() }
    @objc private func showWorkspaceDetail() { activeWorkspace?.showSelectedDetail() }
    @objc private func showWorkspacePage(_ sender: NSMenuItem) { activeWorkspace?.showPage(sender.tag) }
    @objc private func showStatsPage() { activeWorkspace?.showStatsPage() }
    @objc private func showNextDetailTab() { activeWorkspace?.cycleDetailTab(by: 1) }
    @objc private func showPreviousDetailTab() { activeWorkspace?.cycleDetailTab(by: -1) }
    @objc private func toggleWorkspaceSidebar() { activeWorkspace?.toggleSidebar() }

    @objc private func showTransferSettings() { settings?.showTransfer() }

    @objc private func showSettings() {
        settings?.show()
    }

    @objc private func showAbout() {
        settings?.showAbout()
    }

    /// Shows the result where it appears, in Settings › 关于.
    @objc private func checkForUpdates() {
        settings?.showAbout()
        Task { await store.updates.check() }
    }

    /// Settings › 关于 shows the download and then the restart. A release without an
    /// archive offers its download page there instead.
    private func installUpdate() {
        settings?.showAbout()
        guard let release = store.updates.available, release.archive != nil else { return }
        Task { await store.updates.install(release) }
    }
}

/// The workspace's commands act on the panel or window in front: with Settings in front,
/// or where the page has nothing for them, they are greyed rather than doing nothing.
extension AppDelegate: NSMenuItemValidation {
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        let workspace = activeWorkspace
        switch menuItem.action {
        case #selector(searchWorkspace): return workspace?.canSearchCurrentPage == true
        case #selector(searchAllWorkspaces): return workspace?.canSearchGlobally == true
        case #selector(focusWorkspaceSessionList): return workspace?.canFocusSessionList == true
        case #selector(showWorkspaceDetail): return workspace?.canShowSelectedDetail == true
        case #selector(newInWorkspace):
            menuItem.title = workspace?.newItemTitle ?? "新建会话"
            return workspace?.canCreateOnCurrentPage == true
        case #selector(captureWorkspaceIssue): return workspace?.canCaptureIssue == true
        case #selector(showWorkspacePage(_:)):
            // A tool page turned off in Settings › 工具 leaves the menu; the others keep their keys.
            let turnedOff = menuItem.tag >= PanelController.firstToolShortcut
                && PanelController.toolPage(forShortcut: menuItem.tag) == nil
            menuItem.isHidden = turnedOff
            return workspace != nil && !turnedOff
        case #selector(showStatsPage): return workspace != nil
        case #selector(showNextDetailTab), #selector(showPreviousDetailTab):
            return workspace?.canCycleDetailTab == true
        case #selector(toggleWorkspaceSidebar):
            menuItem.title = UserDefaults.standard.bool(forKey: PanelView.sidebarCollapsedKey) ? "展开侧栏" : "收起侧栏"
            return workspace?.canToggleSidebar == true
        default: return true
        }
    }
}

private extension NSMenu {
    func addItem(submenu: NSMenu, title: String) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = submenu
        addItem(item)
    }
}

// First, so the update helper's `open` and every terminal the app starts get a clean environment.
for key in InheritedEnvironment.strayKeys(in: ProcessInfo.processInfo.environment) { unsetenv(key) }

_ = UpdateInstaller.runHelper(arguments: Array(CommandLine.arguments.dropFirst()))
LegacyMigration.runIfNeeded()

MainActor.assumeIsolated {
    let app = NSApplication.shared
    // Before the delegate's store creates the support folder.
    SetupWindowController.ranBefore = FileManager.default.fileExists(atPath: BellPaths.supportDirectory.path)
        || UserDefaults.standard.object(forKey: AppRegistration.key) != nil
    let delegate = AppDelegate()
    app.delegate = delegate
    // Menu bar only until the session window opens: no Dock icon even when run outside
    // the bundle.
    app.setActivationPolicy(.accessory)
    app.run()
}
