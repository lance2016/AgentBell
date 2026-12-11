import AppKit
import BellCore
import BellUI
import SwiftUI

/// 方案, or 排查 for a bug: the `plan.md` a session wrote and the sessions that worked
/// on it. Before there is one, how to get one.
extension RequirementDetailView {
    @ViewBuilder var planTab: some View {
        if requirement.kind == .supplement {
            emptyPlan("补充不单独出方案，它会并进原需求，或者交给原需求的任务", start: false)
        } else if let plan {
            planCard(plan)
        } else {
            emptyPlan(requirement.sessions.isEmpty
                      ? (isBug ? "还没有排查。开一个 Claude 会话，在你选的项目里找原因，结论写到 plan.md"
                               : "还没有技术方案。开一个 Claude 会话，在你选的项目里读需求和代码，方案写到 plan.md，不改代码")
                      : (isBug ? "会话还没写出结论。回到会话看看进展" : "会话还没写出方案。回到会话看看进展"),
                      start: stage == .analysis || stage == .analyzing)
        }
        if !requirement.sessions.isEmpty { sessionsCard }
    }

    private var planTitle: String { isBug ? "排查结论" : "技术方案" }

    private func planCard(_ plan: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(planTitle).font(.groupName)
                if let decision = requirement.planDecision {
                    Text(decision == .approved ? "已通过" : "已跳过").font(.rowMeta).foregroundStyle(.secondary)
                } else if !isBug {
                    Text("待确认").font(.rowMeta).foregroundStyle(Color.bellAccent)
                }
                Spacer(minLength: 0)
                Button("用编辑器打开") {
                    if let url = requirements.planURL(of: requirement.id) { NSWorkspace.shared.open(url) }
                }
                .buttonStyle(.borderless)
                .font(.rowDetail)
                .help("plan.md 改完保存，这里会跟着变")
                redoMenu
                if requirement.planDecision == .approved {
                    Button("改回待确认") { requirements.decidePlan(nil, of: requirement.id) }
                        .buttonStyle(.borderless)
                        .font(.rowDetail)
                        .disabled(!linkedTasks.isEmpty)
                        .help(linkedTasks.isEmpty ? "" : "已经按方案建了任务")
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
            CardDivider()
            MarkdownReport(plan)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(SessionGroupSurface())
    }

    /// A new session that writes the plan again, told what to change.
    private var redoMenu: some View {
        Menu(isBug ? "重新排查…" : "重写…") {
            Section("在哪个项目里") {
                ForEach(projects.prefix(10)) { project in
                    Button(project.name) {
                        feedback = ""
                        redoProject = .some(project.id)
                    }
                }
            }
            Divider()
            Button("选择文件夹…") {
                feedback = ""
                redoProject = .some(nil)
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .font(.rowDetail)
    }

    private func emptyPlan(_ text: String, start: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(text)
                .font(.rowDetail)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if start {
                startMenu(isBug ? "开始排查" : "写技术方案", prominent: false)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(SessionGroupSurface())
    }

    private var sessionsCard: some View {
        RequirementCard(title: "会话", count: requirement.sessions.count) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(requirement.sessions.reversed().enumerated()), id: \.element.id) { index, session in
                    if index > 0 { CardDivider(leading: 12) }
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text((session.directory as NSString).abbreviatingWithTildeInPath)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text(session.startedAt.formatted(.dateTime.month().day().hour().minute())
                                 + (isLive(session.id) ? " · 进行中" : ""))
                                .font(.rowMeta)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        Button(isLive(session.id) ? "回到会话" : "在终端继续") { actions.resume(session) }
                            .buttonStyle(.borderless)
                            .font(.rowDetail)
                    }
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
                }
            }
        }
    }
}
