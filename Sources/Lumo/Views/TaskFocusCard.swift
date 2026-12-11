import AppKit
import BellCore
import BellUI
import SwiftUI

/// What to do with the work in one repository now, for the stage it is in (`TaskStage`):
/// the stage, one line on where it stands, and the action for that stage. A task over
/// several repositories has a card for each, named after its repository.
struct TaskFocusCard: View {
    let task: DevTask
    /// The repository the card is about; the task's only one for most tasks.
    let repository: String
    /// Whether the card's action is the page's one prominent button: on the card of the
    /// repository furthest behind.
    var prominent = true
    let store: SessionStore
    let state: PanelState
    let actions: TaskActions

    private var key: DeliveryKey { DeliveryKey(task: task.id, repository: repository) }
    private var delivery: TaskDelivery { task.delivery(repository) }
    /// A closed task, done or cancelled, has one card for all its repositories.
    private var stage: TaskStage { task.status.isClosed ? .done : task.stage(of: repository) }

    private enum GitSheet: String, Identifiable {
        case commit, push
        var id: String { rawValue }
    }

    /// The delivery directory's branch, read every few seconds while delivering.
    @ViewState private var git: WorkspaceGit.Status?
    @ViewState private var gitChecked = false
    @ViewState private var gitSheet: GitSheet?
    @ViewState private var confirmingUnlink = false
    @ViewState private var nudging = false

    var body: some View {
        let stage = stage
        let quiet = stage == .done
        VStack(alignment: .leading, spacing: 8) {
            // Only the stages inside 进行中 say more than the status tag above the card.
            if stage != .notStarted && !quiet {
                Text(task.spansRepositories ? "\(repository) · \(stage.title)" : stage.title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
            }
            content(stage)
        }
        // Inset and surface as the cards under it.
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(SessionGroupSurface())
        .accessibilityElement(children: .contain)
        .task(id: stage == .delivering ? deliveryDirectory : nil) {
            git = nil
            gitChecked = false
            guard stage == .delivering, let deliveryDirectory else { return }
            while !Task.isCancelled {
                let status = await WorkspaceGit.status(cwd: deliveryDirectory)
                guard !Task.isCancelled else { return }
                // Kept while a sheet drawn from it is open, so one failed read does not
                // blank the sheet.
                if status != nil || gitSheet == nil { git = status }
                gitChecked = true
                try? await Task.sleep(for: .seconds(10))
            }
        }
        .confirmationDialog("解除 MR 关联？", isPresented: $confirmingUnlink) {
            Button("解除关联", role: .destructive) { store.mergeRequests.unlink(key) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("任务不再记录这个 MR，之后可以重新生成小结、提交新的 MR。GitLab 上的 MR 不受影响，还开着的话需要自己去关。")
        }
        .sheet(item: $gitSheet, onDismiss: refreshGit) { sheet in
            if let git, let deliveryDirectory {
                switch sheet {
                case .commit:
                    CommitSheet(status: git, live: live(in: deliveryDirectory), actions: actions) { gitSheet = nil }
                case .push:
                    PushSheet(cwd: deliveryDirectory, live: live(in: deliveryDirectory), actions: actions,
                              handOff: { actions.resolveConflicts(task.id, deliveryDirectory) }) { gitSheet = nil }
                }
            }
        }
    }

    @ViewBuilder private func content(_ stage: TaskStage) -> some View {
        switch stage {
        case .notStarted:
            EmptyView()
        case .developing:
            developing
        case .delivering:
            delivering
        case .awaitingMerge:
            awaitingMerge
        case .handlingReview:
            handlingReview
        case .merged:
            merged
        case .done:
            done
        }
    }

    // MARK: - Stages

    @ViewBuilder private var developing: some View {
        let running = task.workspaces(in: repository).compactMap(live).sorted { $0.stateSince > $1.stateSince }
        if let latest = running.first {
            TimelineView(.everyMinute) { context in
                headline(running.count > 1
                         ? "\(running.count) 个会话在运行，最近活跃的是「\(latest.title)」"
                         : "「\(latest.title)」在运行，已经 \(Copy.roundLength(context.date.timeIntervalSince(latest.startedAt)))")
            }
        } else if let workspace = latestWorkspace {
            headline(workspace.sessionID == nil ? "已关联目录，还没有会话" : "会话都已关闭，可以在原目录恢复")
        }
        if !openIssues.isEmpty {
            meta(Text("还有 \(openIssues.count) 条问题待处理"))
        }
        buttons {
            if let latest = running.first {
                primary("回到终端", symbol: "terminal") { actions.activate(latest) }
            } else if let workspace = latestWorkspace {
                primary(workspace.sessionID == nil ? "新建会话" : "在终端恢复",
                        symbol: workspace.sessionID == nil ? "plus" : "arrow.uturn.forward") { actions.resume(workspace) }
            }
            secondary("生成小结", symbol: "doc.text") { store.summaries.start(key) }
                .disabled(store.summaries.stages[key]?.running == true)
                .help(task.spansRepositories
                      ? "读这个任务在 \(repository) 的会话，写出这边改了什么、为什么、哪些没做"
                      : "读这个任务所有会话的提问和回答，写出改了什么、为什么、哪些没做")
        }
    }

    private enum DeliveryStep: Int {
        case commit, push, mergeRequest
    }

    /// Committed, then pushed, then the MR; nil until the branch is read.
    private var deliveryStep: DeliveryStep? {
        guard let git else { return nil }
        if git.changes > 0 { return .commit }
        switch git.sync {
        case .notOnRemote, .ahead: return .push
        // A long-lived branch that split from origin is sorted out in a terminal, as the
        // workspace's git bar says.
        case .diverged where !git.isProtected: return .push
        default: return .mergeRequest
        }
    }

    /// A rebase stopped in the delivery directory comes before every step.
    @ViewBuilder private var delivering: some View {
        if let rebase = git?.rebase, let deliveryDirectory {
            RebaseStoppedView(cwd: deliveryDirectory, rebase: rebase,
                              handOff: { actions.resolveConflicts(task.id, deliveryDirectory) }) { refreshGit() }
        } else {
            deliverySteps
        }
    }

    @ViewBuilder private var deliverySteps: some View {
        let step = deliveryStep
        switch step {
        case .commit:
            headline("分支 \(git?.branch ?? "") 还有 \(git?.changes ?? 0) 个改动没提交")
        case .push:
            headline(pushHeadline)
        case .mergeRequest:
            headline("小结已写好，可以用作 MR 描述")
        case nil:
            if deliveryDirectory == nil {
                headline("当前任务没有可用的工作区")
            } else if gitChecked {
                headline("无法读取分支状态")
                meta(Text("请在终端确认提交和推送情况。"))
            } else {
                headline("正在检查分支状态…")
            }
        }
        if let step { steps(current: step) }
        if let closed = delivery.mergeRequest, closed.state == .closed {
            meta(Text("\(closed.number.map { "!\($0)" } ?? "MR")（\(closed.sourceBranch)）已关闭，"
                      + "按当前分支重新提交，任务会改为关联新的 MR"))
        }
        let after = task.sessionsAfterSummary(in: repository)
        if after > 0 {
            meta(Text("小结生成后又有 \(after) 个会话，提交 MR 前可以重新生成").foregroundStyle(Color.amberText))
        }
        if step != nil || gitChecked {
            buttons {
                deliveryAction(step)
            }
        }
    }

    /// The branches have split: the push replaces origin's commits.
    private var forcePush: Bool {
        if case .diverged = git?.sync { return true }
        return false
    }

    private var pushHeadline: String {
        if git?.sync == .notOnRemote { return "分支还没推送到 origin" }
        if case .diverged(let ahead, let behind) = git?.sync {
            return "和 origin 已分叉：本地多 \(ahead) 个，origin 多 \(behind) 个"
        }
        return "有 \(git?.ahead ?? 0) 个提交没推送"
    }

    @ViewBuilder private func deliveryAction(_ step: DeliveryStep?) -> some View {
        switch step {
        case .commit:
            primary("提交…", symbol: "checkmark.circle") { gitSheet = .commit }
        case .push where forcePush:
            // Named as in the workspace's git bar: this push overwrites origin.
            primary("强制推送…", symbol: "exclamationmark.triangle") { gitSheet = .push }
                .tint(Color.bellRed)
                .help("用本地的提交覆盖 origin/\(git?.branch ?? "")，推送前会列出被覆盖的提交")
        case .push:
            primary("推送…", symbol: "arrow.up") { gitSheet = .push }
        case .mergeRequest, nil:
            primary("提交 MR…", symbol: "arrow.triangle.pull") {
                if let deliveryDirectory { store.mergeRequests.open(key, directory: deliveryDirectory) }
            }
            .disabled(deliveryDirectory == nil)
            .help(deliveryDirectory == nil ? Self.noDirectory : "检查分支后提交 GitLab MR")
        }
    }

    /// Why the MR buttons are greyed out.
    private static let noDirectory = "任务关联的目录都不在了，不知道从哪个分支提交"

    /// 小结, 提交, 推送 and 提交 MR, ticked up to the step at hand.
    private func steps(current: DeliveryStep) -> some View {
        let at = current.rawValue
        let names = ["提交", "推送", "提交 MR"]
        return HStack(spacing: 14) {
            stepLabel("小结", done: true, current: false)
            ForEach(names.indices, id: \.self) { index in
                stepLabel(names[index], done: index < at, current: index == at)
            }
        }
        .font(.rowDetail)
        .accessibilityElement(children: .combine)
    }

    private func stepLabel(_ name: String, done: Bool, current: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: done ? "checkmark.circle.fill" : current ? "circle.inset.filled" : "circle")
                .font(.system(size: 10))
                .foregroundStyle(done ? Color.greenLamp : current ? Color.bellAccent : Color.secondary)
            Text(name)
                .foregroundStyle(current ? Color.primary : Color.secondary)
                .fontWeight(current ? .semibold : .regular)
        }
        .accessibilityLabel(name + (done ? "，已完成" : current ? "，当前" : ""))
    }

    @ViewBuilder private var awaitingMerge: some View {
        headline("MR 已提交，等待评审和合并")
        mergeRequestLine
        let unlinked = task.unlinkedCompanions(of: repository).count
        if unlinked > 0 {
            meta(Text("之后又提了 \(unlinked) 个配套 MR，这个 MR 的描述里还没有，可以更新描述加上")
                .foregroundStyle(Color.amberText))
        }
        // In the narrow panel the row would run out of room: 更新描述 goes into ··· first.
        ViewThatFits(in: .horizontal) {
            buttons {
                openMergeRequestButton(prominent: true)
                nudgeButton
                if unlinked > 0 { updateDescriptionButton }
                mergeRequestMenu(withUpdate: false)
            }
            buttons {
                openMergeRequestButton(prominent: true)
                nudgeButton
                mergeRequestMenu(withUpdate: unlinked > 0)
            }
        }
        .popover(isPresented: $nudging, arrowEdge: .bottom) {
            if let mergeRequest = delivery.mergeRequest {
                NudgePopover(mergeRequest: mergeRequest.url, peers: store.peers)
            }
        }
    }

    @ViewBuilder private var nudgeButton: some View {
        if delivery.mergeRequest != nil {
            secondary("戳一下审查人", symbol: "hand.point.right") { nudging = true }
                .help("提醒审查人来审这个 MR：对方桌面上的 LUMI 会跳一下并弹出提醒")
        }
    }

    private var updateDescriptionButton: some View {
        secondary("更新描述…", symbol: "arrow.triangle.pull") {
            if let deliveryDirectory { store.mergeRequests.open(key, directory: deliveryDirectory) }
        }
        .disabled(deliveryDirectory == nil)
        .help(deliveryDirectory == nil ? Self.noDirectory : "把之后提的配套 MR 加进这个 MR 的描述")
    }

    private func mergeRequestMenu(withUpdate: Bool) -> some View {
        Menu {
            if withUpdate {
                Button("更新描述…", systemImage: "arrow.triangle.pull") {
                    if let deliveryDirectory { store.mergeRequests.open(key, directory: deliveryDirectory) }
                }
                .disabled(deliveryDirectory == nil)
            }
            Button("更新或换分支提交 MR…", systemImage: "arrow.triangle.pull") {
                if let deliveryDirectory { store.mergeRequests.open(key, directory: deliveryDirectory) }
            }
            .disabled(deliveryDirectory == nil)
            Divider()
            Button("解除 MR 关联…", systemImage: "xmark.circle") { confirmingUnlink = true }
        } label: {
            Image(systemName: "ellipsis")
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("更新 MR、换分支提交，或解除关联后重新交付")
        .accessibilityLabel("更多 MR 操作")
    }

    @ViewBuilder private var handlingReview: some View {
        if let review = task.reviews(in: repository).last(where: { !$0.isHandled }) {
            headline("第 \(review.number) 轮评审还没处理" + (review.sessionIDs.isEmpty ? "" : "，已交给会话"))
            if delivery.mergeRequest != nil { mergeRequestLine }
            buttons {
                primary("交给新会话", symbol: "play") { actions.startReview(task.id, review.number) }
                    .help("在任务的工作区开一个新会话：先逐条给出处置，确认后再改")
                secondary("查看报告", symbol: "text.bubble") {
                    state.show(.delivery, of: task)
                    state.setSummaryOpen(false, of: task, in: repository)
                    state.reviewToOpen = TaskReviewSelection(taskID: task.id, number: review.number)
                }
            }
        }
    }

    /// 标记完成 waits for every repository's MR: until then the card only says this one
    /// is merged.
    @ViewBuilder private var merged: some View {
        if let mergeRequest = delivery.mergeRequest {
            headline(mergedLine(mergeRequest))
            if !openIssues.isEmpty {
                meta(Text("还有 \(openIssues.count) 条问题待处理").foregroundStyle(Color.amberText))
            }
            // As `DevTask.stage` counts them: a repository with nothing left holds nothing up.
            let behind = task.repositories.filter { ![.merged, .notStarted].contains(task.stage(of: $0)) }
            if !behind.isEmpty {
                meta(Text("还要等 \(behind.joined(separator: "、")) 合并后才能标记完成"))
            }
            buttons {
                if behind.isEmpty {
                    primary("标记完成", symbol: "checkmark") { setStatus(.done) }
                }
                openMergeRequestButton(prominent: !behind.isEmpty)
            }
        }
    }

    @ViewBuilder private var done: some View {
        let merged = task.deliveries.filter { $0.mergeRequest?.state == .merged }
        if merged.isEmpty {
            headline(task.status == .cancelled ? "任务已取消" : "任务已完成")
        } else {
            ForEach(merged, id: \.repository) { delivery in
                if let mergeRequest = delivery.mergeRequest {
                    headline((task.spansRepositories ? "\(delivery.repository) " : "") + mergedLine(mergeRequest))
                }
            }
        }
        buttons {
            secondary("重新打开", symbol: "arrow.uturn.backward") { setStatus(.inProgress) }
        }
    }

    private func mergedLine(_ mergeRequest: TaskMergeRequest) -> String {
        let number = mergeRequest.number.map { "!\($0) " } ?? "MR "
        let when = mergeRequest.mergedAt.map { "，" + $0.formatted(.dateTime.month().day().hour().minute()) } ?? ""
        return "\(number)已合并到 \(mergeRequest.targetBranch)\(when)"
    }

    // MARK: - MR state

    /// The MR, its branches, and what GitLab said and when, with a way to ask again.
    @ViewBuilder private var mergeRequestLine: some View {
        if let mergeRequest = delivery.mergeRequest {
            let refreshing = store.mergeRequests.refreshing.contains(key)
            let failure = store.mergeRequests.refreshFailures[key]
            HStack(spacing: 6) {
                Text(mergeRequest.number.map { "!\($0)" } ?? "MR").monospacedDigit()
                Text("\(mergeRequest.sourceBranch) → \(mergeRequest.targetBranch)")
                    .font(.system(size: 11, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if refreshing {
                    ProgressView().controlSize(.mini)
                    Text("正在同步…")
                } else if let failure {
                    Text(failure).foregroundStyle(Color.bellRed).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                } else {
                    TimelineView(.everyMinute) { context in
                        Text(stateText(mergeRequest, now: context.date))
                    }
                }
                if failure != nil && !refreshing {
                    Button { store.mergeRequests.refresh(key) } label: {
                        Image(systemName: "arrow.clockwise")
                            .frame(width: BellLayout.inlineControlSize, height: BellLayout.inlineControlSize)
                    }
                    .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
                    .help("重试同步 MR 状态")
                    .accessibilityLabel("重试同步 MR 状态")
                }
            }
            .font(.rowDetail)
            .foregroundStyle(.secondary)
        }
    }

    private func stateText(_ mergeRequest: TaskMergeRequest, now: Date) -> String {
        let state = switch mergeRequest.state {
        case .merged: "已合并"
        case .closed: "已关闭"
        case .opened, nil: "待合并"
        }
        guard let checked = mergeRequest.checkedAt else { return state }
        return state + "，\(now.relativeLabel(since: checked))同步"
    }

    private func openMergeRequestButton(prominent: Bool) -> some View {
        let open = { if let url = delivery.mergeRequest.flatMap({ URL(string: $0.url) }) { NSWorkspace.shared.open(url) } }
        return Group {
            if prominent {
                primary("打开 MR", symbol: "safari", action: open)
            } else {
                secondary("打开 MR", symbol: "safari", action: open)
            }
        }
        .help(delivery.mergeRequest?.url ?? "")
    }

    // MARK: - Pieces

    private func headline(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 15, weight: .medium))
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }

    private func meta(_ text: Text) -> some View {
        text.font(.rowDetail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func buttons<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 8) { content() }
    }

    /// The one prominent button on the page; a plain one on the card of a repository
    /// further along than another.
    @ViewBuilder private func primary(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        if prominent {
            Button(action: action) { Label(title, systemImage: symbol) }
                .buttonStyle(.borderedProminent)
                .fixedSize()
        } else {
            secondary(title, symbol: symbol, action: action)
        }
    }

    /// A plain push button beside the prominent one: the same size and shape, so the pair
    /// reads as two choices rather than a button and a link (HIG).
    private func secondary(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: symbol) }
            .buttonStyle(.bordered)
            .fixedSize()
    }

    // MARK: - Data

    private func live(_ workspace: TaskWorkspace) -> Session? {
        workspace.sessionID.flatMap { store.tracker.live[$0] }
    }

    private func live(in directory: String) -> Session? {
        task.workspaces.first { $0.workDirectory == directory }.flatMap(live)
    }

    /// The issues about the repository or the whole task, still to deal with.
    private var openIssues: [TaskIssue] {
        task.issues(for: repository).filter { $0.status == .open }
    }

    /// The repository's directory the task was last linked in.
    private var latestWorkspace: TaskWorkspace? {
        let workspaces = task.workspaces(in: repository)
        guard let cwd = task.sessions.last(where: { $0.projectName == repository })?.cwd else { return workspaces.first }
        return workspaces.first { $0.cwd == cwd }
    }

    /// The repository's latest linked directory still on disk: where the branch is read
    /// and the MR made.
    private var deliveryDirectory: String? {
        task.recentDirectories(in: repository).first { FileManager.default.fileExists(atPath: $0) }
    }

    private func refreshGit() {
        guard let deliveryDirectory else { return }
        Task { git = await WorkspaceGit.status(cwd: deliveryDirectory) }
    }

    private func setStatus(_ status: DevTask.Status) {
        store.tasks.update(task.id) { current in
            var next = current
            next.status = status
            return next
        }
    }
}
