import BellCore
import BellUI
import SwiftUI

/// 提交 MR, as a sheet over the task: the branch is checked first, then a form already
/// filled in (title from the task, assignee yourself, the default or last reviewers) is
/// sent with the summary as the description, once 分支和推送前检查 passed.
/// Nothing leaves the Mac until 创建 MR.
struct MergeRequestSheet: View {
    let task: DevTask
    let key: DeliveryKey
    let stage: TaskMergeRequests.Stage
    let mergeRequests: TaskMergeRequests
    /// Hands a rebase stopped on clashes in the folder to Claude.
    let resolveConflicts: (String) -> Void

    static let width: CGFloat = 400

    /// The window the sheet hangs from: the sheet stays inside the menu bar panel.
    @ViewState private var parentWidth: CGFloat?

    var body: some View {
        Group {
            switch stage {
            case .checking:
                message {
                    ProgressView().controlSize(.small)
                    Text("正在检查分支和 GitLab…").foregroundStyle(.secondary)
                } buttons: {
                    Button("取消") { mergeRequests.close(key) }
                        .keyboardShortcut(.cancelAction)
                }
            case .failed(let directory, let text):
                message {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(text)
                            .foregroundStyle(Color.bellRed)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                        ToolSetupHint(message: text)
                    }
                } buttons: {
                    Button("取消") { mergeRequests.close(key) }
                        .keyboardShortcut(.cancelAction)
                    Button("重试") { mergeRequests.open(key, directory: directory) }
                        .keyboardShortcut(.defaultAction)
                }
            // One case, so the fields keep what was typed while it is being sent.
            case .ready(let check), .submitting(let check):
                MergeRequestForm(task: task, key: key, check: check, submitting: isSubmitting,
                                 mergeRequests: mergeRequests, resolveConflicts: resolveConflicts)
                    .id(check.directory.path + "\n" + check.branch)
            }
        }
        .frame(width: SheetHeight.width(Self.width, parent: parentWidth))
        .background(SheetParentSize { parentWidth = $0?.width })
        .interactiveDismissDisabled(isSubmitting)
    }

    private var isSubmitting: Bool {
        if case .submitting = stage { return true }
        return false
    }

    private func message<Content: View, Buttons: View>(
        @ViewBuilder _ content: () -> Content, @ViewBuilder buttons: () -> Buttons
    ) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("提交 MR").font(.headline)
            HStack(alignment: .firstTextBaseline, spacing: 8) { content() }
                .font(.system(size: 13))
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                buttons()
            }
        }
        .padding(20)
    }
}

private struct MergeRequestForm: View {
    let task: DevTask
    let key: DeliveryKey
    let check: MergeRequestPublisher.Check
    let submitting: Bool
    let mergeRequests: TaskMergeRequests
    let resolveConflicts: (String) -> Void

    @ViewState private var title: String
    @ViewState private var target: String
    @ViewState private var assignees: [String]
    @ViewState private var reviewers: [String]
    /// Typed in the people fields and not yet taken with Return.
    @ViewState private var assigneeQuery = ""
    @ViewState private var reviewerQuery = ""
    /// Pushing is sent to origin: ticked by hand, never by default.
    @ViewState private var pushFirst = false
    /// 分支和推送前检查 all through, for this commit and target.
    @ViewState private var checksPassed = false
    /// The window the sheet hangs from: a large one lets the form grow.
    @ViewState private var parentHeight: CGFloat?
    /// A rebase in 分支和推送前检查 not finished yet.
    @ViewState private var rebaseHold: MergeRequestChecks.Hold?
    @ViewState private var confirmingClose = false

    init(task: DevTask, key: DeliveryKey, check: MergeRequestPublisher.Check, submitting: Bool,
         mergeRequests: TaskMergeRequests, resolveConflicts: @escaping (String) -> Void) {
        self.task = task
        self.key = key
        self.check = check
        self.submitting = submitting
        self.mergeRequests = mergeRequests
        self.resolveConflicts = resolveConflicts
        let saved = mergeRequests.savedDrafts[key]
        // Another workspace may be another repository, with branches of its own.
        let savedTarget = mergeRequests.draftDirectories[key] == check.directory.path ? saved?.targetBranch : nil
        _title = ViewState(initialValue: saved?.title ?? task.title)
        _target = ViewState(initialValue: savedTarget ?? check.existing?.targetBranch ?? check.defaultTarget)
        _assignees = ViewState(initialValue: saved?.assignees ?? [check.username])
        _reviewers = ViewState(initialValue: saved?.reviewers ?? TaskMergeRequests.initialReviewers(for: check.project)
            .filter { $0 != check.username })
        _pushFirst = ViewState(initialValue: saved?.pushFirst ?? false)
    }

    /// The folders the repository's work is in, still on disk; with several, one is picked.
    private var directories: [String] {
        var seen: Set<String> = []
        return task.workspaces(in: key.repository).map(\.workDirectory)
            .filter { seen.insert($0).inserted && FileManager.default.fileExists(atPath: $0) }
    }

    private var delivery: TaskDelivery { task.delivery(key.repository) }

    private var failure: MergeRequestPublisher.DeliveryFailure? { mergeRequests.deliveryFailures[key] }
    private var awaitingConfirmation: Bool { failure?.pending != nil }
    private var needsPush: Bool { check.push != .pushed && failure?.pushConfirmed != true }

    private var progressLabel: String {
        switch mergeRequests.deliveryProgress[key] {
        case .checking, nil: "检查分支和 GitLab…"
        case .pushing: "正在推送分支…"
        case .pushed: "分支已推送"
        case .sending: "分支已推送，正在提交 MR…"
        case .confirming: "分支已推送，正在 GitLab 核对结果…"
        }
    }

    private var canSubmit: Bool { !submitting && blockedReason == nil }

    /// Why the submit button is greyed out, said beside it: the first thing to fix.
    private var blockedReason: String? {
        if let refusal = MergeRequestPublisher.sourceRefusal(
            branch: check.branch, target: target.trimmingCharacters(in: .whitespaces), defaultBranch: check.defaultTarget
        ) { return refusal }
        if check.hasUncommittedChanges { return "工作区有未提交的改动，先提交再创建 MR" }
        if needsPush && !pushFirst { return "\(pushDetail)，勾选「先推送到 origin」后才能提交" }
        if delivery.summary.isEmpty {
            return task.spansRepositories ? "\(key.repository) 还没有小结，先生成小结作为 MR 描述"
                : "任务还没有小结，先生成小结作为 MR 描述"
        }
        if title.trimmingCharacters(in: .whitespaces).isEmpty { return "填写 MR 标题" }
        if target.trimmingCharacters(in: .whitespaces).isEmpty { return "填写要合并到的分支" }
        // Sent as is it would be dropped: said instead, so nobody is left off unseen.
        for (field, query) in [("指派给", assigneeQuery), ("审查人", reviewerQuery)] {
            let typed = query.trimmingCharacters(in: .whitespaces)
            if !typed.isEmpty { return "「\(field)」里的「\(typed)」还没添加，按回车添加或清空" }
        }
        if !checksPassed { return "分支和推送前检查都通过后才能提交" }
        return nil
    }

    /// The task's MR from another branch, still open: submitting makes a second MR and the
    /// task follows the new one.
    private var otherOpenRequest: TaskMergeRequest? {
        guard check.existing == nil, let request = delivery.mergeRequest,
              request.state != .closed, request.state != .merged, request.sourceBranch != check.branch else { return nil }
        return request
    }

    /// Commits made after the summary was written may be missing from it.
    private var summaryIsOlder: Bool {
        delivery.summaryRun.map { check.lastCommitAt > $0.at } ?? false
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text(heading).font(.headline).accessibilityAddTraits(.isHeader)
                Text(check.project.path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 16)
            Form {
                if let failure {
                    Section {
                        if failure.pushConfirmed {
                            Label("分支已推送", systemImage: "checkmark.circle")
                                .foregroundStyle(.secondary)
                        }
                        Text(failure.message)
                            .foregroundStyle(Color.bellRed)
                            .font(.rowDetail)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                        if awaitingConfirmation {
                            HStack {
                                Button("只核对结果") { mergeRequests.verify(key) }
                                if let url = URL(string: "https://\(check.project.host)/\(check.project.path)/-/merge_requests") {
                                    Link("在 GitLab 查看 MR", destination: url)
                                }
                            }
                        } else {
                            Button("重新检查分支") { recheck(in: check.directory.path) }
                                .controlSize(.small)
                        }
                    } header: { Text(awaitingConfirmation ? "MR 待确认" : "提交未完成") }
                }
                Section {
                    if directories.count > 1 {
                        Picker("工作区", selection: Binding(
                            get: { check.directory.path },
                            set: { recheck(in: $0) }
                        )) {
                            ForEach(directories, id: \.self) {
                                Text(($0 as NSString).lastPathComponent).tag($0)
                            }
                        }
                    }
                    LabeledContent("分支") {
                        Text(check.branch).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    }
                    TextField("合并到", text: $target, prompt: Text("目标分支"))
                        .help("默认分支是 \(check.defaultTarget)")
                    TextField("标题", text: $title, prompt: Text("MR 标题"))
                    if let other = otherOpenRequest {
                        Text("任务关联的 \(other.number.map { "!\($0)" } ?? "MR")（\(other.sourceBranch)）还开着。"
                             + "这次会从 \(check.branch) 新建一个 MR，任务改为关联新的 MR；"
                             + "原来的不会被关闭，不要的话到 GitLab 上关掉。")
                            .font(.rowDetail)
                            .foregroundStyle(Color.amberText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .disabled(awaitingConfirmation)
                Section {
                    peopleRow("指派给") {
                        PeoplePicker(selection: $assignees, query: $assigneeQuery, members: check.members,
                                     label: "指派给", prompt: "搜索成员")
                    }
                    peopleRow("审查人") {
                        PeoplePicker(
                            selection: $reviewers, query: $reviewerQuery, members: check.members, label: "审查人",
                            prompt: "搜索成员，姓名或用户名", excluded: [check.username],
                            suggestions: TaskMergeRequests.recentReviewers(for: check.project)
                        )
                    }
                } footer: {
                    if check.members.isEmpty {
                        Text("没能读到项目成员，直接输入 GitLab 用户名后回车。")
                    }
                }
                .disabled(awaitingConfirmation)
                Section {
                    // In the form's own scroll, not a box of its own scrolling inside it.
                    DisclosureGroup {
                        MarkdownReport(task.mergeRequestDescription(for: key.repository))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } label: {
                        Text(summaryLabel)
                    }
                } header: {
                    Text("描述")
                } footer: {
                    if summaryIsOlder {
                        Text("小结生成之后又有新的提交，描述可能没写到。需要的话关掉这里重新生成小结，已填的内容会留着。")
                            .foregroundStyle(Color.amberText)
                    }
                }
                if check.hasUncommittedChanges {
                    Section { uncommittedChanges }
                }
                MergeRequestChecks(directory: check.directory.path, branch: check.branch, target: target,
                                   passed: $checksPassed, hold: $rebaseHold,
                                   handOff: {
                                       mergeRequests.close(key, keeping: draft, typedIn: check.directory.path)
                                       resolveConflicts(check.directory.path)
                                   },
                                   branchMoved: { recheck(in: check.directory.path) })
            }
            .formStyle(.grouped)
            .disabled(submitting)

            Divider()
            VStack(alignment: .leading, spacing: 10) {
                if !submitting, let blockedReason {
                    Text(blockedReason)
                        .font(.rowDetail)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 8) {
                    if submitting {
                        ProgressView().controlSize(.small)
                        Text(progressLabel).font(.rowDetail).foregroundStyle(.secondary)
                    } else if needsPush {
                        // Beside the button it unlocks, not below the fold of the form.
                        Toggle("先推送到 origin", isOn: $pushFirst)
                            .toggleStyle(.checkbox)
                            .help(pushDetail)
                            .disabled(awaitingConfirmation)
                    }
                    Spacer(minLength: 0)
                    Button("取消") {
                        if rebaseHold == nil { close() } else { confirmingClose = true }
                    }
                    .keyboardShortcut(.cancelAction)
                    .disabled(submitting || rebaseHold == .running)
                    Button(action: submit) {
                        HStack(spacing: 6) {
                            Text(submitLabel)
                            KeyCap(keys: "⌘↩")
                        }
                    }
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSubmit)
                    .help(blockedReason ?? "⌘↩")
                }
            }
            .padding(16)
        }
        .frame(maxHeight: SheetHeight.limit(parent: parentHeight))
        .background(SheetParentSize { parentHeight = $0?.height })
        .interactiveDismissDisabled(rebaseHold != nil)
        .confirmationDialog("变基还没做完，关掉提交 MR？", isPresented: $confirmingClose) {
            Button("关掉") { close() }
            Button("留下", role: .cancel) {}
        } message: {
            if case .waiting(let text) = rebaseHold { Text(text) }
        }
    }

    /// What was typed is kept for the next time the form opens.
    private func close() {
        mergeRequests.close(key, keeping: draft, typedIn: check.directory.path)
    }

    private var submitLabel: String {
        if awaitingConfirmation { return "核对并重试" }
        if failure != nil { return "重新提交" }
        if check.existing != nil { return "更新 MR" }
        return otherOpenRequest != nil ? "创建新 MR" : "创建 MR"
    }

    private var heading: String {
        guard let existing = check.existing else { return "提交 MR" }
        return "更新 MR" + (existing.number.map { " !\($0)" } ?? "")
    }

    private var summaryLabel: String {
        let name = task.spansRepositories ? "\(key.repository) 的小结" : "任务小结"
        let companions = task.companionMergeRequests(of: key.repository).count
        let links = companions > 0 ? "，附 \(companions) 个配套 MR" : ""
        guard let run = delivery.summaryRun else { return name + links }
        return name + " · " + run.at.formatted(.dateTime.month().day().hour().minute()) + " 生成" + links
    }

    private var uncommittedChanges: some View {
        HStack {
            Text("工作区有未提交的改动，先提交再创建 MR。")
                .foregroundStyle(Color.bellRed)
            Spacer(minLength: 8)
            Button("重新检查") { recheck(in: check.directory.path) }
                .controlSize(.small)
        }
    }

    private var pushDetail: String {
        if case .ahead(let count) = check.push { return "有 \(count) 个提交还没推送" }
        return "远端还没有这个分支"
    }

    /// Checks the branch again, keeping what was typed: the check rebuilds the form.
    private func recheck(in directory: String) {
        mergeRequests.keepDraft(key, draft, directory: check.directory.path)
        mergeRequests.open(key, directory: directory)
    }

    private var draft: MergeRequestPublisher.Draft {
        MergeRequestPublisher.Draft(
            title: title.trimmingCharacters(in: .whitespaces),
            description: task.mergeRequestDescription(for: key.repository),
            targetBranch: target.trimmingCharacters(in: .whitespaces),
            assignees: assignees,
            reviewers: reviewers,
            pushFirst: pushFirst
        )
    }

    private func peopleRow<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
            content()
        }
    }

    private func submit() {
        guard canSubmit else { return }
        mergeRequests.submit(key, draft: draft)
    }
}
