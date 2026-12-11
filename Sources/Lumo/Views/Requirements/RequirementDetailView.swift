import AppKit
import BellCore
import BellUI
import SwiftUI

/// One requirement: where it stands and the one thing to do next on top, then a tab each
/// for its words and tasks, its plan or a bug's findings, and where it came from with its
/// history. The next step lives in `RequirementDetailView+NextStep`, the plan tab in
/// `RequirementDetailView+Plan`.
struct RequirementDetailView: View {
    let requirement: Requirement
    let requirements: RequirementStore
    let intakes: RequirementIntakes
    let tasks: TaskStore
    let chat: FeishuChat
    let actions: RequirementActions
    /// Where a plan session can start, latest first.
    let projects: [ProjectEntry]
    let isLive: (String) -> Bool
    let openTask: (UUID) -> Void
    let openRequirement: (UUID) -> Void
    /// After it is deleted.
    let closed: () -> Void

    enum Tab: String, CaseIterable, Identifiable {
        case words, plan, record
        var id: String { rawValue }
    }

    @State var tab: Tab = .words
    @State private var tidying = false
    @State private var tidyFailure: String?
    @State private var confirmingDelete = false
    @State private var reading: RequirementSource?
    /// The task 取消关联… asks about.
    @State private var unlinking: DevTask?
    @State var splitting = false
    @State var splitTitle = ""
    @State var rejecting = false
    @State var rejectReason = ""
    /// Several tasks about to be made, waiting for 建 N 个任务 to be confirmed.
    @State var pendingTasks: PendingTasks?
    /// The project a plan is written again in, asked for what to change first.
    @State var redoProject: String??
    @State var feedback = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: BellLayout.cardGap + 6) {
                header
                nextStep
                Picker("内容", selection: $tab) {
                    ForEach(tabs) { Text(title(of: $0)).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                switch tabs.contains(tab) ? tab : .words {
                case .words: wordsTab
                case .plan: planTab
                case .record: recordTab
                }
            }
            // As a task's detail: from the divider, kept to a reading width.
            .workspaceColumn(maxWidth: BellLayout.readingWidth, top: 12)
        }
        .confirmationDialog("删除 \(requirement.code)？", isPresented: $confirmingDelete) {
            Button("移到废纸篓", role: .destructive) {
                intakes.cancel(requirement.id)
                requirements.remove(requirement.id)
                closed()
            }
        } message: {
            Text("需求文件夹会移到废纸篓，方案也在里面，可以从那里放回来。关联的开发任务不受影响")
        }
        .sheet(item: $reading) { source in
            OriginalTextSheet(title: source.summary, text: requirements.original(of: source, in: requirement) ?? "")
        }
        .confirmationDialog("取消关联「\(unlinking?.title ?? "")」？",
                            isPresented: Binding(get: { unlinking != nil }, set: { if !$0 { unlinking = nil } }),
                            presenting: unlinking) { task in
            if task.isUntouched {
                Button("删除这个任务", role: .destructive) { tasks.remove(task.id) }
            }
            Button("只取消关联，任务留着") {
                requirements.unlink(task: task.id, title: task.title, from: requirement.id)
            }
            Button("取消", role: .cancel) {}
        } message: { task in
            Text(task.isUntouched
                 ? "这个任务还没有会话、问题和 MR。用不上就删掉，任务文件夹会移到废纸篓"
                 : "这个任务已经有会话、问题或 MR，这里只取消关联。要删除请到「开发任务」里删")
        }
        .alert("再拆一个任务", isPresented: $splitting) {
            TextField("任务名称", text: $splitTitle)
            Button("新建") { makeTasks([splitTitle]) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("新任务关联到 \(requirement.code)，需求的内容写进任务说明")
        }
        .alert("不做 \(requirement.code)", isPresented: $rejecting) {
            TextField("原因", text: $rejectReason)
            Button("不做", role: .destructive) {
                requirements.setStatus(.rejected, of: requirement.id,
                                       reason: rejectReason.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            .disabled(rejectReason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("取消", role: .cancel) {}
        } message: {
            Text(fromFeishu ? "写上原因，会一起私聊发给提出人，比如：重复、以后再说" : "写上原因，比如：重复、不合理、以后再说")
        }
        .confirmationDialog("建 \(pendingTasks?.titles.count ?? 0) 个开发任务？",
                            isPresented: Binding(get: { pendingTasks != nil }, set: { if !$0 { pendingTasks = nil } }),
                            presenting: pendingTasks) { pending in
            Button("建 \(pending.titles.count) 个任务") {
                if pending.approving { requirements.decidePlan(.approved, of: requirement.id) }
                makeTasks(pending.titles)
            }
            Button("取消", role: .cancel) {}
        } message: { pending in
            Text(pending.titles.map { "· \($0)" }.joined(separator: "\n")
                 + "\n\n每个任务都关联到 \(requirement.code)。建好后在「需求」页的「开发任务」里，要删得一个个删")
        }
        .alert(requirement.kind == .bug ? "重新排查" : "重写方案",
               isPresented: Binding(get: { redoProject != nil }, set: { if !$0 { redoProject = nil } }),
               presenting: redoProject) { project in
            TextField("要改什么", text: $feedback)
            Button("开始") { actions.analyze(requirement.id, project, feedback) }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("开一个新会话，带上现在的\(isBug ? "结论" : "方案")和你的意见重写。旧会话还在，也可以回到那里直接说")
        }
    }

    /// Titles of the tasks 建 N 个任务 would make, and whether it also approves the plan.
    struct PendingTasks {
        let titles: [String]
        let approving: Bool
    }

    func change(_ edit: @escaping (inout Requirement) -> Void) {
        requirements.update(requirement.id) { current in
            var next = current
            edit(&next)
            return next
        }
    }

    // MARK: Facts

    /// Asked for in Feishu: the reporter hears of status changes there.
    var fromFeishu: Bool { requirement.reporter?.feishuOpenID?.isEmpty == false }

    /// The tasks it has now; a task deleted outside the app is left out.
    var linkedTasks: [DevTask] {
        (requirements.requirement(requirement.id)?.taskIDs ?? requirement.taskIDs).compactMap(tasks.task)
    }

    var plan: String? { requirements.plan(of: requirement.id) }

    var planTasks: [String] { plan.map(RequirementPlan.tasks(in:)) ?? [] }

    var stage: RequirementStage { RequirementStage.of(requirement, tasks: linkedTasks, hasPlan: plan != nil) }

    var isBug: Bool { requirement.kind == .bug }

    /// A supplement is taken on by merging it or handing it to a task, never by hand.
    private var settableStatuses: [Requirement.Status] {
        Requirement.Status.settable.filter {
            requirement.kind != .supplement || $0 != .accepted || requirement.status == .accepted
        }
    }

    /// A supplement has no plan of its own.
    private var tabs: [Tab] { requirement.kind == .supplement ? [.words, .record] : Tab.allCases }

    private func title(of tab: Tab) -> String {
        switch tab {
        case .words: "需求"
        case .plan: isBug ? "排查" : "方案"
        case .record: "来源和记录"
        }
    }

    /// Tasks made from it: one per title, or one named after it when there are none. One
    /// opens; several are listed under 开发任务 on the 需求 tab.
    func makeTasks(_ titles: [String]) {
        let made = RequirementWork.makeTasks(titles.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty },
                                             for: requirement.id, requirements: requirements, tasks: tasks)
        if made.count == 1, let task = made.first { openTask(task.id) } else if made.count > 1 { tab = .words }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text(requirement.code)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                // While it is looked at, the type is picked in the next step instead.
                if stage != .triage {
                    Picker("类型", selection: Binding(get: { requirement.kind },
                                                    set: { requirements.setKind($0, of: requirement.id) })) {
                        ForEach(Requirement.Kind.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .fixedSize()
                    .labelsHidden()
                    .help("新需求先出方案，Bug 先排查，补充并进原来那条")
                }
                Picker("优先级", selection: Binding(get: { requirement.priority }, set: { priority in
                    change { $0 = $0.noting("优先级改为 \(priority.title)", by: RequirementStore.me); $0.priority = priority }
                })) {
                    ForEach(DevTask.Priority.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .fixedSize()
                .labelsHidden()
                .help("优先级")
                Spacer(minLength: 0)
                MoreMenu(label: "更多") {
                    if requirement.status != .draft {
                        Picker("状态", selection: Binding(get: { requirement.status }, set: { status in
                            // 不做 always asks why: the reporter in Feishu is told.
                            if status == .rejected && requirement.status != .rejected {
                                rejectReason = ""
                                rejecting = true
                            } else {
                                requirements.setStatus(status, of: requirement.id, reason: requirement.rejectReason)
                            }
                        })) {
                            ForEach(settableStatuses, id: \.self) { Text($0.title).tag($0) }
                        }
                        Divider()
                    }
                    Button("在访达中显示") {
                        if let folder = requirements.folder(of: requirement.id) {
                            NSWorkspace.shared.activateFileViewerSelecting([folder])
                        }
                    }
                    .disabled(requirements.folder(of: requirement.id) == nil)
                    Divider()
                    Button("删除…", role: .destructive) { confirmingDelete = true }
                }
            }
            TextField("标题", text: Binding(get: { requirement.title }, set: { title in change { $0.title = title } }),
                      prompt: Text("一句话说清要什么"), axis: .vertical)
                .font(.system(size: 18, weight: .semibold))
                .textFieldStyle(.plain)
            if requirement.status == .rejected {
                TextField("不做的原因", text: Binding(get: { requirement.rejectReason },
                                                set: { reason in change { $0.rejectReason = reason } }),
                          prompt: Text(fromFeishu ? "会一起发给提出人，比如：重复、以后再说" : "比如：重复、不合理、以后再说"))
                    .textFieldStyle(.roundedBorder)
            }
        }
    }

    // MARK: 需求

    @ViewBuilder private var wordsTab: some View {
        if let intake = intakes.phase(of: requirement.id) {
            intakeBanner(intake)
        } else if requirement.needsTidying {
            tidyBanner
        }
        if requirement.kind == .supplement { parentCard }
        content
        let supplements = requirements.supplements(of: requirement.id)
        if !supplements.isEmpty { supplementsCard(supplements) }
        if requirement.kind != .supplement || !linkedTasks.isEmpty { tasksCard }
    }

    /// Claude writing it up from the words typed under the list, or why it could not.
    private func intakeBanner(_ phase: RequirementIntakes.Phase) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            if case .failed(let reason) = phase {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Claude 没整理完")
                    Text(reason)
                        .font(.rowDetail)
                        .foregroundStyle(Color.bellRed)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Button("重试") { actions.retryTidying(requirement.id) }
                Button("不用了") { intakes.dismiss(requirement.id) }
                    .help("原话留在背景里，可以自己改")
            } else {
                ProgressView().controlSize(.small)
                VStack(alignment: .leading, spacing: 2) {
                    Text(phase == .reading ? "在读飞书文档" : "Claude 在整理")
                    Text("整理好会填进下面各个部分，原话和飞书文档原文留在来源里")
                        .font(.rowDetail)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(12)
        .background(BellLayout.insetFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var tidyBanner: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("还没整理成各个部分")
                Text(tidyFailure ?? (chat.isConfigured ? "让模型把原话分成背景、期望和验收标准，原话会保留在来源里"
                                                      : "在「设置 › 飞书机器人 › 闲聊」里配置模型接口后可以自动整理，也可以直接手动改"))
                    .font(.rowDetail)
                    .foregroundStyle(tidyFailure == nil ? Color.secondary : Color.bellRed)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if tidying {
                ProgressView().controlSize(.small)
            }
            Button("用模型整理") { Task { await tidy() } }
                .disabled(tidying || !chat.isConfigured)
            Button("已整理") { change { $0.needsTidying = false } }
                .help("不用模型，内容已经手动改好了")
        }
        .padding(12)
        .background(BellLayout.insetFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func tidy() async {
        tidying = true
        tidyFailure = nil
        let sent = (requirement.title, requirement.body)
        let text = ([requirement.title] + RequirementBody.Field.allCases.map { requirement.body[$0] })
            .filter { !$0.isEmpty }.joined(separator: "\n\n")
        let result = await RequirementTidier.tidy(text, many: false, chat: chat)
        tidying = false
        guard let now = requirements.requirement(requirement.id), now.title == sent.0, now.body == sent.1 else {
            tidyFailure = "整理期间内容改过了，没有覆盖。要整理就再点一次"
            return
        }
        if let failure = result.failure {
            tidyFailure = "没能整理：\(failure)"
            return
        }
        let draft = result.drafts[0]
        change { requirement in
            requirement.title = draft.title
            requirement.body = draft.body
            if let priority = draft.priority { requirement.priority = priority }
            // Still being looked at: the model's guess at a bug or a feature is worth taking.
            if let kind = draft.kind, requirement.kind != .supplement, [.draft, .new].contains(requirement.status) {
                requirement.kind = kind
            }
            requirement.needsTidying = false
            requirement = requirement.noting("用模型整理", by: RequirementStore.me)
        }
    }

    private var content: some View {
        RequirementCard(title: "内容") {
            VStack(alignment: .leading, spacing: 14) {
                field("提出人", prompt: "谁提的", text: Binding(get: { requirement.reporter?.name ?? "" }, set: { name in
                    change { requirement in
                        let trimmed = name.trimmingCharacters(in: .whitespaces)
                        if trimmed.isEmpty, requirement.reporter?.feishuOpenID == nil {
                            requirement.reporter = nil
                        } else {
                            requirement.reporter = RequirementPerson(name: name, feishuOpenID: requirement.reporter?.feishuOpenID)
                        }
                    }
                }), note: requirement.reporter?.feishuOpenID == nil ? nil : "飞书用户")
                CardDivider()
                ForEach(RequirementBody.Field.allCases, id: \.self) { part in
                    field(label(part), prompt: prompt(part),
                          text: Binding(get: { requirement.body[part] }, set: { text in change { $0.body[part] = text } }))
                    if part != RequirementBody.Field.allCases.last { CardDivider() }
                }
            }
            .padding(12)
        }
    }

    private func field(_ label: String, prompt: String, text: Binding<String>, note: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(label).font(.rowDetail).foregroundStyle(.secondary)
                if let note { Text(note).font(.rowMeta).foregroundStyle(.tertiary) }
            }
            TextField(label, text: text, prompt: Text(prompt), axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...20)
                .labelsHidden()
        }
    }

    /// A bug's parts read as what happens, what should, and how to reproduce it; the
    /// headings in `requirement.md` stay the same.
    private func label(_ part: RequirementBody.Field) -> String {
        guard isBug else { return part.rawValue }
        switch part {
        case .background: return "现象"
        case .expectation: return "期望"
        case .acceptance: return "怎样算修好"
        case .notes: return "复现步骤和环境"
        }
    }

    private func prompt(_ part: RequirementBody.Field) -> String {
        switch (part, isBug) {
        case (.background, false): "现在是什么情况，或者为什么要做"
        case (.background, true): "出了什么问题，在哪个页面、什么时候"
        case (.expectation, _): "希望变成什么样"
        case (.acceptance, false): "怎样算做完"
        case (.acceptance, true): "怎样算修好"
        case (.notes, false): "其他说明"
        case (.notes, true): "怎么复现，版本、设备、账号"
        }
    }

    /// For a supplement: the requirement it adds to.
    private var parentCard: some View {
        let parent = requirement.parentID.flatMap(requirements.requirement)
        return RequirementCard(title: "补充给") {
            HStack(spacing: 8) {
                if let parent {
                    Button { openRequirement(parent.id) } label: {
                        HStack(spacing: 8) {
                            Text(parent.code).font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary)
                            Text(parent.title).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("打开 \(parent.code)")
                } else {
                    Text("还没选补充给哪条").foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
                parentMenu(parent == nil ? "选择…" : "换一条…")
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 36)
        }
    }

    /// The requirements a supplement can add to: the open ones first, then the latest.
    func parentMenu(_ title: String) -> some View {
        let candidates = requirements.requirements
            .filter { $0.id != requirement.id && $0.kind != .supplement && $0.status.isOpen }
            .sorted { ($0.status.isOpen ? 0 : 1, -$0.number) < ($1.status.isOpen ? 0 : 1, -$1.number) }
        return Menu(title) {
            ForEach(candidates.prefix(30)) { candidate in
                Button("\(candidate.code)  \(candidate.title)") { requirements.setParent(candidate.id, of: requirement.id) }
            }
        }
        .fixedSize()
        .disabled(candidates.isEmpty)
    }

    private func supplementsCard(_ supplements: [Requirement]) -> some View {
        RequirementCard(title: "补充", count: supplements.count) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(supplements.enumerated()), id: \.element.id) { index, supplement in
                    if index > 0 { CardDivider(leading: 12) }
                    Button { openRequirement(supplement.id) } label: {
                        HStack(spacing: 8) {
                            Text(supplement.code).font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary)
                            Text(supplement.title).lineLimit(1)
                            Spacer(minLength: 0)
                            Text(RequirementWork.stage(of: supplement, requirements: requirements, tasks: tasks)
                                .title(for: supplement.kind))
                                .font(.rowMeta)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 12)
                        .frame(minHeight: 36)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("打开 \(supplement.code)")
                }
            }
        }
    }

    private var tasksCard: some View {
        let linked = linkedTasks
        let candidates = tasks.tasks.filter { !$0.status.isClosed && !requirement.taskIDs.contains($0.id) }
        return RequirementCard(title: "开发任务", count: linked.isEmpty ? nil : linked.count) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(linked) { task in
                    HStack(spacing: 8) {
                        Button { openTask(task.id) } label: {
                            HStack(spacing: 8) {
                                Text(task.title).lineLimit(1)
                                TaskStatusTag(status: task.status, stage: task.stage)
                                Spacer(minLength: 0)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("打开这个开发任务")
                        Button("取消关联…") { unlinking = task }
                            .buttonStyle(.borderless)
                            .font(.rowDetail)
                    }
                    .padding(.horizontal, 12)
                    .frame(minHeight: 36)
                    CardDivider(leading: 12)
                }
                HStack(spacing: 8) {
                    if linked.isEmpty {
                        Text("按上面的下一步建任务，也可以关联已有的任务")
                            .font(.rowDetail)
                            .foregroundStyle(.secondary)
                    } else {
                        Button("再拆一个任务…") {
                            splitTitle = ""
                            splitting = true
                        }
                        .help("这条需求要分几块做时，再建一个任务")
                    }
                    Spacer(minLength: 0)
                    Menu("关联到任务") {
                        ForEach(candidates) { task in
                            Button(task.title) {
                                requirements.link(task: task.id, title: task.title, to: requirement.id, made: false)
                            }
                        }
                    }
                    .fixedSize()
                    .disabled(candidates.isEmpty)
                }
                .padding(12)
            }
        }
    }

    // MARK: 来源和记录

    @ViewBuilder private var recordTab: some View {
        RequirementCard(title: "来源", count: requirement.sources.count) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(requirement.sources.enumerated()), id: \.element.id) { index, source in
                    if index > 0 { CardDivider(leading: 40) }
                    SourceRow(source: source, isFirst: index == 0,
                              hasOriginal: source.snapshot != nil) { reading = source }
                }
            }
        }
        RequirementCard(title: "记录", count: requirement.events.count) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(requirement.events.enumerated().reversed()), id: \.offset) { _, event in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(event.at.formatted(.dateTime.month(.twoDigits).day(.twoDigits).hour().minute()))
                            .font(.rowTime)
                            .foregroundStyle(.secondary)
                        Text(event.by).font(.rowDetail).foregroundStyle(.secondary)
                        Text(event.text).font(.rowDetail).textSelection(.enabled)
                        Spacer(minLength: 0)
                    }
                }
            }
            .padding(12)
        }
    }
}
