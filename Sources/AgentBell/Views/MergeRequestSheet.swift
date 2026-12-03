import BellCore
import SwiftUI

/// 提交 MR, as a sheet over the task: the branch is checked first, then a form already
/// filled in (title from the task, assignee yourself, the default or last reviewers) is
/// sent with the summary as the description, once 提交前检查 (rebase, format) passed.
/// Nothing leaves the Mac until 创建 MR.
struct MergeRequestSheet: View {
    let task: DevTask
    let stage: TaskMergeRequests.Stage
    let mergeRequests: TaskMergeRequests

    static let width: CGFloat = 400
    /// Fits the menu bar panel (520 pt) with room for its arrow.
    static let maxHeight: CGFloat = 480

    var body: some View {
        Group {
            switch stage {
            case .checking:
                message {
                    ProgressView().controlSize(.small)
                    Text("正在检查分支和 GitLab…").foregroundStyle(.secondary)
                } buttons: {
                    Button("取消") { mergeRequests.close(task.id) }
                        .keyboardShortcut(.cancelAction)
                }
            case .failed(let directory, let text):
                message {
                    Text(text)
                        .foregroundStyle(Color.bellRed)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                } buttons: {
                    Button("关闭") { mergeRequests.close(task.id) }
                        .keyboardShortcut(.cancelAction)
                    Button("重试") { mergeRequests.open(task.id, directory: directory) }
                        .keyboardShortcut(.defaultAction)
                }
            // One case, so the fields keep what was typed while it is being sent.
            case .ready(let check), .submitting(let check):
                MergeRequestForm(task: task, check: check, submitting: isSubmitting, mergeRequests: mergeRequests)
                    .id(check.directory.path + "\n" + check.branch)
            }
        }
        .frame(width: Self.width)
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
    let check: MergeRequestPublisher.Check
    let submitting: Bool
    let mergeRequests: TaskMergeRequests

    @ViewState private var title: String
    @ViewState private var target: String
    @ViewState private var assignees: [String]
    @ViewState private var reviewers: [String]
    /// Pushing is sent to origin: ticked by hand, never by default.
    @ViewState private var pushFirst = false
    /// 提交前检查 all through, for this commit and target.
    @ViewState private var checksPassed = false

    init(task: DevTask, check: MergeRequestPublisher.Check, submitting: Bool, mergeRequests: TaskMergeRequests) {
        self.task = task
        self.check = check
        self.submitting = submitting
        self.mergeRequests = mergeRequests
        let saved = mergeRequests.savedDrafts[task.id]
        _title = ViewState(initialValue: saved?.title ?? task.title)
        _target = ViewState(initialValue: saved?.targetBranch ?? check.existing?.targetBranch ?? check.defaultTarget)
        _assignees = ViewState(initialValue: saved?.assignees ?? [check.username])
        _reviewers = ViewState(initialValue: saved?.reviewers ?? TaskMergeRequests.initialReviewers(for: check.project)
            .filter { $0 != check.username })
        _pushFirst = ViewState(initialValue: saved?.pushFirst ?? false)
    }

    /// The task's directories still on disk; a task over several repositories picks one.
    private var directories: [String] {
        task.workspaces.map(\.cwd).filter { FileManager.default.fileExists(atPath: $0) }
    }

    private var failure: MergeRequestPublisher.DeliveryFailure? { mergeRequests.deliveryFailures[task.id] }
    private var awaitingConfirmation: Bool { failure?.pending != nil }
    private var needsPush: Bool { check.push != .pushed && failure?.pushConfirmed != true }

    private var progressLabel: String {
        switch mergeRequests.deliveryProgress[task.id] {
        case .checking, nil: "检查分支和 GitLab…"
        case .pushing: "正在推送分支…"
        case .pushed: "分支已推送"
        case .sending: "分支已推送，正在提交 MR…"
        case .confirming: "分支已推送，正在 GitLab 核对结果…"
        }
    }

    private var canSubmit: Bool {
        !submitting && checksPassed && !check.hasUncommittedChanges && (!needsPush || pushFirst) && !task.summary.isEmpty
            && !title.trimmingCharacters(in: .whitespaces).isEmpty
            && !target.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// The task's MR from another branch, still open: submitting makes a second MR and the
    /// task follows the new one.
    private var otherOpenRequest: TaskMergeRequest? {
        guard check.existing == nil, let request = task.mergeRequest,
              request.state != .closed, request.state != .merged, request.sourceBranch != check.branch else { return nil }
        return request
    }

    /// Commits made after the summary was written may be missing from it.
    private var summaryIsOlder: Bool {
        task.summaryRun.map { check.lastCommitAt > $0.at } ?? false
    }

    var body: some View {
        VStack(spacing: 0) {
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
                                Button("只核对结果") { mergeRequests.verify(task.id) }
                                if let url = URL(string: "https://\(check.project.host)/\(check.project.path)/-/merge_requests") {
                                    Link("在 GitLab 查看 MR", destination: url)
                                }
                            }
                        } else {
                            Button("重新检查分支") { mergeRequests.open(task.id, directory: check.directory.path) }
                                .controlSize(.small)
                        }
                    } header: { Text(awaitingConfirmation ? "MR 待确认" : "提交未完成") }
                }
                Section {
                    if directories.count > 1 {
                        Picker("工作区", selection: Binding(
                            get: { check.directory.path },
                            set: { mergeRequests.open(task.id, directory: $0) }
                        )) {
                            ForEach(directories, id: \.self) {
                                Text(($0 as NSString).lastPathComponent).tag($0)
                            }
                        }
                    }
                    LabeledContent("分支") {
                        Text(check.branch).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    }
                    TextField("合并到", text: $target, prompt: Text(check.defaultTarget))
                    TextField("标题", text: $title, prompt: Text("MR 标题"))
                    if let other = otherOpenRequest {
                        Text("任务关联的 \(other.number.map { "!\($0)" } ?? "MR")（\(other.sourceBranch)）还开着。"
                             + "这次会从 \(check.branch) 新建一个 MR，任务改为关联新的 MR；"
                             + "原来的不会被关闭，不要的话到 GitLab 上关掉。")
                            .font(.rowDetail)
                            .foregroundStyle(Color.amberText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } header: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(heading)
                        Text(check.project.path)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                }
                .disabled(awaitingConfirmation)
                Section {
                    peopleRow("指派给") {
                        PeoplePicker(selection: $assignees, members: check.members, prompt: "搜索成员")
                    }
                    peopleRow("评审人") {
                        PeoplePicker(
                            selection: $reviewers, members: check.members, prompt: "搜索成员，姓名或用户名",
                            excluded: [check.username],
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
                    DisclosureGroup {
                        ScrollView {
                            MarkdownReport(task.summary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 200)
                    } label: {
                        Text(summaryLabel)
                    }
                } header: {
                    Text("描述")
                } footer: {
                    if summaryIsOlder {
                        Text("小结生成之后又有新的提交，描述可能没写到。需要的话先关掉这里，重新生成小结。")
                            .foregroundStyle(Color.amberText)
                    }
                }
                if check.hasUncommittedChanges || needsPush {
                    Section { checks }
                }
                MergeRequestChecks(directory: check.directory.path, branch: check.branch, target: target,
                                   passed: $checksPassed)
            }
            .formStyle(.grouped)
            .disabled(submitting)

            Divider()
            HStack(spacing: 8) {
                if submitting {
                    ProgressView().controlSize(.small)
                    Text(progressLabel).font(.rowDetail).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Button("取消") { mergeRequests.close(task.id) }
                    .keyboardShortcut(.cancelAction)
                    .disabled(submitting)
                Button(submitLabel, action: submit)
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSubmit)
                    .help(checksPassed ? "⌘↩" : "提交前检查都通过后才能提交")
            }
            .padding(16)
        }
        .frame(maxHeight: MergeRequestSheet.maxHeight)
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
        guard let run = task.summaryRun else { return "任务小结" }
        return "任务小结 · " + run.at.formatted(.dateTime.month().day().hour().minute()) + " 生成"
    }

    @ViewBuilder private var checks: some View {
        if check.hasUncommittedChanges {
            HStack {
                Text("工作区有未提交的改动，先提交再创建 MR。")
                    .foregroundStyle(Color.bellRed)
                Spacer(minLength: 8)
                Button("重新检查") { mergeRequests.open(task.id, directory: check.directory.path) }
                    .controlSize(.small)
            }
        }
        if needsPush {
            Toggle(isOn: $pushFirst) {
                Text("先推送到 origin")
                Text(check.push == .notOnRemote ? "远端还没有这个分支" : pushedCount)
            }
            .toggleStyle(.checkbox)
        }
    }

    private var pushedCount: String {
        if case .ahead(let count) = check.push { return "有 \(count) 个提交还没推送" }
        return ""
    }

    private func peopleRow<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
            content()
        }
    }

    private func submit() {
        guard canSubmit else { return }
        mergeRequests.submit(task.id, draft: MergeRequestPublisher.Draft(
            title: title.trimmingCharacters(in: .whitespaces),
            description: task.summary,
            targetBranch: target.trimmingCharacters(in: .whitespaces),
            assignees: assignees,
            reviewers: reviewers,
            pushFirst: pushFirst
        ))
    }
}
