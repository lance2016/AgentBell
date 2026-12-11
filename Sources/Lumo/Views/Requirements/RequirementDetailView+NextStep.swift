import BellCore
import BellUI
import SwiftUI

/// The top of a requirement: the steps of its kind with the current one marked, a line
/// on what is going on, and the one thing to do next, with at most a couple of others.
extension RequirementDetailView {
    var nextStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let current = stage.step(for: requirement.kind) {
                FlowBar(steps: RequirementStage.steps(requirement.kind), current: current)
            }
            VStack(alignment: .leading, spacing: 10) {
                Text(situation)
                    .font(.rowDetail)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    actionsForStage
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(SessionGroupSurface())
    }

    /// What is going on, in a line.
    private var situation: String {
        switch stage {
        case .draft:
            return "草稿：等提出人在飞书里确认"
        case .triage:
            return requirement.kind == .supplement ? "这是一条补充：选好补充给哪条，再并进去" : "先看一下是新需求还是 Bug，再决定做不做"
        case .analysis:
            return isBug ? "先排查原因：在你选的项目里开一个 Claude 会话，读需求和代码找原因，结论写进「排查」，不改代码"
                : "先出技术方案：在你选的项目里开一个 Claude 会话，读需求和代码，方案写进「方案」，不改代码"
        case .analyzing:
            return isBug ? "会话在排查，结论写好后会出现在「排查」里" : "会话在写方案，写好后会出现在「方案」里"
        case .review:
            if isBug { return "排查有结论了。要改代码就转成修复任务，不用改就直接完成" }
            return planTasks.count > 1 ? "方案写好了，拆成 \(planTasks.count) 个任务。看完再决定" : "方案写好了，看完再决定"
        case .ready:
            return requirement.planDecision == .skipped ? "跳过了方案，还没有在做的任务" : "方案已通过，还没有在做的任务"
        case .building:
            let open = linkedTasks.filter { !$0.status.isClosed }.count
            return "\(open) 个任务在做，全部做完后在这里验收"
        case .verifying:
            return "关联的任务都做完了。确认没问题就标为已完成" + (fromFeishu ? "，会私聊告诉提出人" : "")
        case .merged:
            return mergedSituation
        case .done:
            return "已完成"
        case .rejected:
            return requirement.rejectReason.isEmpty ? "不做" : "不做：\(requirement.rejectReason)"
        case .withdrawn:
            return "已撤回"
        }
    }

    private var mergedSituation: String {
        let parent = requirement.parentID.flatMap(requirements.requirement)
        if let task = linkedTasks.first { return "已记到开发任务「\(task.title)」的问题里" }
        return parent.map { "已并入 \($0.code) 的正文，跟它一起完成" } ?? "已并入原需求"
    }

    @ViewBuilder private var actionsForStage: some View {
        switch stage {
        case .draft:
            Button("直接提交") { requirements.setStatus(.new, of: requirement.id) }
                .buttonStyle(.borderedProminent)
                .help("不等提出人，直接转成待评估。飞书卡片上再点提交会提示已经处理过")
        case .triage:
            triageActions
        case .analysis:
            startMenu(isBug ? "开始排查" : "写技术方案", prominent: true)
            if isBug {
                Button("直接转成修复任务") { makeTasks([]) }
                    .help("原因已经清楚，不用排查")
            } else {
                skipPlanButton
            }
        case .analyzing:
            if let session = requirement.sessions.last {
                Button(isLive(session.id) ? "回到会话" : "在终端继续") { actions.resume(session) }
                    .buttonStyle(.borderedProminent)
            }
            // The session ended without a plan, or its folder is gone: start again, or go on without one.
            startMenu(isBug ? "重新排查" : "重新写方案", prominent: false)
            if isBug {
                Button("直接转成修复任务") { makeTasks([]) }
            } else {
                skipPlanButton
            }
        case .review:
            if isBug {
                Button(planTasks.count > 1 ? "转成 \(planTasks.count) 个修复任务…" : "转成修复任务") { confirmTasks(planTasks) }
                    .buttonStyle(.borderedProminent)
                Button("不用改代码，标为已完成") { requirements.setStatus(.done, of: requirement.id) }
            } else {
                Button(planTasks.count > 1 ? "通过并建 \(planTasks.count) 个任务…" : "通过并建任务") {
                    if planTasks.count > 1 {
                        confirmTasks(planTasks, approving: true)
                    } else {
                        requirements.decidePlan(.approved, of: requirement.id)
                        makeTasks(planTasks)
                    }
                }
                .buttonStyle(.borderedProminent)
                .help("任务说明里写上需求和方案的位置")
            }
            Button(isBug ? "看结论" : "看方案") { tab = .plan }
        case .ready:
            Button("建开发任务") {
                if linkedTasks.isEmpty {
                    confirmTasks(requirement.planDecision == .approved ? planTasks : [])
                } else {
                    splitTitle = ""
                    splitting = true
                }
            }
            .buttonStyle(.borderedProminent)
        case .building:
            if let open = linkedTasks.first(where: { !$0.status.isClosed }) {
                Button("打开任务") { openTask(open.id) }
            }
        case .verifying:
            Button("标为已完成") { requirements.setStatus(.done, of: requirement.id) }
                .buttonStyle(.borderedProminent)
        case .merged:
            if let parent = requirement.parentID.flatMap(requirements.requirement) {
                Button("打开 \(parent.code)") { openRequirement(parent.id) }
            }
        case .done:
            Button("重新打开") { requirements.setStatus(.accepted, of: requirement.id) }
        case .rejected, .withdrawn:
            Button("改回待评估") { requirements.setStatus(.new, of: requirement.id) }
        }
    }

    @ViewBuilder private var triageActions: some View {
        Picker("类型", selection: Binding(get: { requirement.kind }, set: { requirements.setKind($0, of: requirement.id) })) {
            ForEach(Requirement.Kind.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        if requirement.kind == .supplement {
            if let parent = requirement.parentID.flatMap(requirements.requirement), !parent.status.isOpen {
                Text("\(parent.code) 已经「\(parent.status.title)」，换一条，或者改成新需求、Bug 单独处理")
                    .font(.rowDetail)
                    .foregroundStyle(.secondary)
                parentMenu("换一条…")
            } else if let parent = requirement.parentID.flatMap(requirements.requirement) {
                // A task given up takes nothing more; a finished one is reopened by it.
                let parentTasks = parent.taskIDs.compactMap(tasks.task).filter { $0.status != .cancelled }
                if parentTasks.isEmpty {
                    Button("并入 \(parent.code) 的正文") { requirements.mergeSupplement(requirement.id) }
                        .buttonStyle(.borderedProminent)
                        .help("\(parent.code) 还没开工，补充直接写进它的「补充」里")
                } else {
                    Menu("记到任务…") {
                        ForEach(parentTasks) { task in
                            Button(task.title) {
                                RequirementWork.handOver(requirement.id, to: task.id, requirements: requirements, tasks: tasks)
                            }
                        }
                    }
                    .fixedSize()
                    .help("\(parent.code) 已经在做，补充记成任务里的一条问题")
                }
            } else {
                parentMenu("补充给哪条…")
            }
        } else {
            Button("接受") { requirements.setStatus(.accepted, of: requirement.id) }
                .buttonStyle(.borderedProminent)
                .help(fromFeishu ? "30 秒后私聊告诉提出人；这期间改回去就不发" : "")
        }
        Button("不做…", role: .destructive) {
            rejectReason = ""
            rejecting = true
        }
    }

    /// Several tasks are made only once their titles were seen: they cannot be taken back
    /// in one go. One is made at once.
    func confirmTasks(_ titles: [String], approving: Bool = false) {
        if titles.count > 1 {
            pendingTasks = PendingTasks(titles: titles, approving: approving)
        } else {
            if approving { requirements.decidePlan(.approved, of: requirement.id) }
            makeTasks(titles)
        }
    }

    private var skipPlanButton: some View {
        Button("跳过方案，直接建任务") {
            requirements.decidePlan(.skipped, of: requirement.id)
            makeTasks([])
        }
        .help("小需求不值得写方案")
    }

    /// A session in one of the recent projects, or a folder picked for it.
    func startMenu(_ title: String, prominent: Bool, feedback: Bool = false) -> some View {
        Menu(title) {
            Section("在哪个项目里") {
                ForEach(projects.prefix(10)) { project in
                    Button(project.name) { start(in: project.id, feedback: feedback) }
                }
            }
            Divider()
            Button("选择文件夹…") { start(in: nil, feedback: feedback) }
        }
        .menuStyle(.button)
        .fixedSize()
        .modifier(ProminentWhen(on: prominent))
    }

    private func start(in project: String?, feedback asks: Bool) {
        if asks {
            feedback = ""
            redoProject = .some(project)
        } else {
            actions.analyze(requirement.id, project, nil)
        }
    }
}

/// A filled button for the one main action.
private struct ProminentWhen: ViewModifier {
    let on: Bool

    func body(content: Content) -> some View {
        if on { content.buttonStyle(.borderedProminent) } else { content }
    }
}

/// The steps of a requirement's kind in a row: done ones ticked green, the current one in
/// the accent, those ahead faint, as a task's delivery steps.
private struct FlowBar: View {
    let steps: [String]
    /// `steps.count` once all are done.
    let current: Int

    var body: some View {
        HStack(spacing: 8) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                if index > 0 {
                    Rectangle()
                        .fill(index <= current ? Color.secondary.opacity(0.5) : Color.secondary.opacity(0.2))
                        .frame(width: 20, height: 1)
                        .accessibilityHidden(true)
                }
                HStack(spacing: 4) {
                    Image(systemName: index < current ? "checkmark.circle.fill" : index == current ? "circle.inset.filled" : "circle")
                        .font(.system(size: 12))
                        .foregroundStyle(index == current ? Color.bellAccent : index < current ? Color.greenLamp : Color.secondary.opacity(0.5))
                        .accessibilityHidden(true)
                    Text(step)
                        .font(.rowDetail.weight(index == current ? .medium : .regular))
                        .foregroundStyle(index == current ? Color.primary : index < current ? Color.secondary : Color.secondary.opacity(0.7))
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(current < steps.count ? "进度：\(steps[current])，第 \(current + 1) 步，共 \(steps.count) 步" : "进度：全部完成")
    }
}
