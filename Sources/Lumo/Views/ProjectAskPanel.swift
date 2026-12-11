import AppKit
import BellCore
import BellUI
import SwiftUI

/// 问 <项目> in the project page's header: a speech bubble that opens the field and the
/// answers, newest first. While Claude reads, the bubble shows an ellipsis; an answer not
/// seen yet puts a dot on it. Claude reads the code on this Mac, uncommitted edits included.
struct ProjectAskButton: View {
    let project: ProjectEntry
    let asks: ProjectAsks
    let actions: PanelActions

    var body: some View {
        let running = asks.isRunning(in: project.id)
        AskButton(title: "问 \(project.name)",
                  symbol: running ? "ellipsis.bubble" : "questionmark.bubble",
                  note: running ? "Claude 在读 \(project.name) 的代码" : "问 \(project.name) 的代码",
                  dot: asks.hasUnseen(in: project.id)) { close in
            ProjectAskPanel(project: project, asks: asks, actions: actions, close: close)
        }
    }
}

/// The popover: the field on top, then what was asked about the project, newest first.
private struct ProjectAskPanel: View {
    let project: ProjectEntry
    let asks: ProjectAsks
    let actions: PanelActions
    let close: () -> Void

    /// A half-typed question stays with its project.
    private var draft: Binding<String> {
        Binding { asks.drafts[project.id] ?? "" } set: { asks.drafts[project.id] = $0 }
    }

    /// Answers stay this tall at most, then scroll.
    private static let answersHeight: CGFloat = 420

    var body: some View {
        let mine = Array(asks.asks(in: project.id).reversed())
        VStack(alignment: .leading, spacing: 12) {
            Text("问 \(project.name)")
                .font(.rowTitle)
                .lineLimit(1)
                .truncationMode(.middle)
            AskComposer(label: "问 \(project.name)", prompt: "这个字段在哪用到？",
                        help: "\(ProjectQuestion.modelTitle) 只读这个项目的代码回答",
                        text: draft) { question in
                actions.askProject(question, project.id)
            } footer: { _ in
                Text("\(ProjectQuestion.modelTitle) 只读本机代码，包括还没提交的改动，要等一两分钟")
            }
            if !mine.isEmpty {
                ScrollView {
                    VStack(spacing: BellLayout.cardGap) {
                        ForEach(mine) { ask in
                            AskCard(ask: ask, actions: actions, asks: asks, close: close)
                        }
                    }
                }
                .frame(maxHeight: Self.answersHeight)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(width: 440)
        // Shown is seen, including an answer that arrives while the popover is open.
        .onChange(of: mine, initial: true) { asks.markSeen(in: project.id) }
    }
}

private struct AskCard: View {
    let ask: ProjectAsks.Ask
    let actions: PanelActions
    let asks: ProjectAsks
    let close: () -> Void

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
                    Button("开会话深入") {
                        close()
                        actions.continueAsk(ask)
                    }
                    .help("在这个项目开一个新会话，带上问题和回答接着问")
                    Button("转成需求") {
                        close()
                        actions.askToRequirement(ask)
                    }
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
