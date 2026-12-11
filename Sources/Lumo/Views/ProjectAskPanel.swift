import AppKit
import BellCore
import BellUI
import SwiftUI

/// The bottom of a project's page: the answers to what was asked about it, oldest first,
/// above the bar that asks. Claude reads the code on this Mac, uncommitted edits included.
struct ProjectAskPanel: View {
    let project: ProjectEntry
    let asks: ProjectAsks
    let actions: PanelActions

    /// Answers stay this tall at most, so the sessions above keep their room.
    private static let answersHeight: CGFloat = 360

    var body: some View {
        let mine = asks.asks(in: project.id)
        VStack(spacing: 0) {
            if !mine.isEmpty {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: BellLayout.cardGap) {
                            ForEach(mine) { ask in
                                AskCard(ask: ask, actions: actions, asks: asks).id(ask.id)
                            }
                        }
                        .padding(.horizontal, BellLayout.inset)
                        .padding(.vertical, 8)
                    }
                    .frame(maxHeight: Self.answersHeight)
                    .fixedSize(horizontal: false, vertical: true)
                    .overlay(alignment: .top) { CardDivider() }
                    .onChange(of: mine.count) { proxy.scrollTo(mine.last?.id, anchor: .bottom) }
                }
            }
            AskComposer(verb: "问 \(project.name)", prompt: "这个字段在哪用到？",
                        help: "\(ProjectQuestion.modelTitle) 只读这个项目的代码回答") { question in
                actions.askProject(question, project.id)
            } footer: { _ in
                Text("\(ProjectQuestion.modelTitle) 只读本机代码，包括还没提交的改动，要等一两分钟")
            }
            // A half-typed question stays with its project.
            .id(project.id)
        }
    }
}

private struct AskCard: View {
    let ask: ProjectAsks.Ask
    let actions: PanelActions
    let asks: ProjectAsks

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(ask.question)
                    .font(.rowTitle)
                    .lineLimit(2)
                    .textSelection(.enabled)
                Spacer(minLength: 4)
                Button { asks.dismiss(ask.id) } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
                .accessibilityLabel("关掉")
                .help(ask.isRunning ? "关掉，并停掉还在读代码的 Claude" : "关掉")
            }
            switch ask.state {
            case .running(let since):
                TimelineView(.periodic(from: since, by: 1)) { context in
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Claude 在读代码 · \(ReviewActions.elapsed(since: since, now: context.date))")
                            .font(.rowDetail)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
            case .answered(let answer):
                MarkdownReport(answer)
                    .font(.body)
                HStack(spacing: 8) {
                    Button("开会话深入") { actions.continueAsk(ask) }
                        .help("在这个项目开一个新会话，带上问题和回答接着问")
                    Button("转成需求") { actions.askToRequirement(ask) }
                        .help("把问题和回答交给 Claude 整理成一条需求")
                    Button("复制") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(answer, forType: .string)
                    }
                }
                .controlSize(.small)
            case .failed(let reason):
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(reason)
                        .font(.rowDetail)
                        .foregroundStyle(Color.bellRed)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button("重试") {
                        if actions.askProject(ask.question, ask.project) { asks.dismiss(ask.id) }
                    }
                    .controlSize(.small)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(SessionGroupSurface())
    }
}

private extension ProjectAsks.Ask {
    var isRunning: Bool {
        if case .running = state { return true }
        return false
    }
}
