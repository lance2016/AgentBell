import BellCore
import BellUI
import SwiftUI

/// A click on the row goes back to the session in its terminal; the button beside it
/// opens the session's details, which the row itself no longer does.
struct SessionRowView: View {
    let session: Session
    let now: Date
    let showProject: Bool
    let compact: Bool
    /// The list has room to show elapsed time alongside the textual status.
    let wide: Bool
    let selected: Bool
    let keyboardFocused: Bool
    /// The search term to mark in the title and branch, while a search shows.
    let highlight: String?
    let feedback: String?
    let statusPending: Bool
    let onActivate: () -> Void
    let onCopy: () -> Void
    let onReveal: () -> Void
    /// Nil once the session has ended: there is no process left to close.
    let onClose: (() -> Void)?
    let onDetail: () -> Void
    /// The name is open for editing in the row.
    @Binding var renaming: Bool
    let onRename: (String) throws -> Void
    let tasks: TaskStore
    let taskActions: TaskActions
    /// The row is its card's only content: its fill runs to the card's edge in the card's
    /// corners, with no inset ring left around it. The inset moves inside, so the text
    /// stays where it is in a list of rows.
    var fillsCard = false
    /// Where the live session runs; nil once it has ended or is not known yet.
    var host: SessionHost? = nil
    /// The branch the session last worked on (`SessionStore.workBranch`).
    var workBranch: String? = nil
    /// The feedback says something failed.
    var feedbackFailed = false
    /// The branch the page's header already shows, which the row then leaves out.
    var headerBranch: String? = nil
    /// 标为已读 on a finished round nobody looked at, 标为未读 on an idle one; nil for
    /// a session at work, waiting or closed, which says more as it is.
    var onToggleSeen: (() -> Void)? = nil
    /// 全部标为已读; nil unless another session has a finished round to look at too.
    var onAllSeen: (() -> Void)? = nil

    @ViewState private var hovered = false

    /// What the row keeps clear inside its fill where the card has no inset around it.
    private var innerInset: CGFloat { fillsCard ? BellLayout.rowInset : 0 }

    /// ⓘ and ···, shown on hover. They cover the status and time, so a row the arrow keys
    /// select keeps those in view; ⌘I and the context menu act on it instead.
    private var showsActions: Bool { hovered }

    /// The two buttons side by side; the time keeps at least this much room for them.
    private static let actionsWidth = BellLayout.inlineControlSize * 2 + 2

    private var kind: LampKind { LampKind(session) }

    /// As the detail's main button says it: where it runs, a terminal until known.
    private var primaryTitle: String { session.isEnded ? "在终端恢复" : (host ?? .terminal).backTitle }

    private var primarySymbol: String { session.isEnded ? "arrow.uturn.forward" : (host ?? .terminal).symbol }

    /// The task not closed this session was added to, if any: the row's one real tag.
    private var task: DevTask? {
        compact ? nil : tasks.tasks(containing: session.id).first { !$0.status.isClosed }
    }

    private var review: ReviewCheckout? { session.project.review }

    /// What a review compares, else the session's own branch.
    private var branch: String? {
        session.project.review?.range ?? workBranch ?? session.project.worktreeBranchLabel
    }

    /// What the open session's checkout holds now, when another session moved it off the
    /// session's own branch.
    private var movedTo: String? {
        guard !session.isEnded, session.project.review == nil, let workBranch,
              session.project.branch != workBranch else { return nil }
        return session.project.branch ?? "游离 HEAD"
    }

    /// The name of the linked checkout, including checkouts used for code review.
    private var worktreeName: String? {
        guard let worktree = session.project.worktree else { return nil }
        return (worktree as NSString).lastPathComponent
    }

    private var revealTitle: String {
        worktreeName == nil ? "在访达中显示" : "在访达中显示 Worktree"
    }

    private var weekly: WeeklyCheckout? { session.project.weekly }

    /// The associated task or workflow, alongside the other session metadata.
    private var kindTag: (text: String, symbol: String)? {
        if review != nil { return ("代码审查", "text.magnifyingglass") }
        if weekly != nil { return ("周报", "calendar") }
        if let task {
            return ("任务 · \(task.title)", "checklist")
        }
        return nil
    }

    /// The tag is hidden from VoiceOver, so the kind of session is said here.
    private var kindDescription: String? {
        if let weekly { return weekly.title }
        guard review != nil else { return branch.map { "分支 \($0)" } }
        return review?.range.map { "代码审查 \($0)" } ?? "代码审查"
    }

    private var accessibilityValue: String {
        let parts: [String?] = [
            statusPending ? "可能已关闭" : nil,
            kindDescription,
            movedTo.map { "目录现在检出的是 \($0)" },
            worktreeName.map { "Worktree \($0)" },
            task.map { "任务 \($0.title)" }
        ]
        return parts.compactMap { $0 }.joined(separator: "，")
    }

    var body: some View {
        let radius = fillsCard ? BellLayout.groupRadius : BellLayout.rowRadius + 2
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        HStack(alignment: .top, spacing: 0) {
            if renaming {
                // Not inside the row's button: clicks in the field must not go to the terminal.
                rowContent {
                    RenameField(title: session.title, size: .row, original: session.ownTitle,
                                onSave: { try onRename($0); renaming = false },
                                onCancel: { renaming = false })
                }
                .padding(.trailing, 6 + innerInset)
            } else {
                Button(action: onActivate) {
                    rowContent {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(SearchHighlight.text(session.title, term: highlight))
                                .font(session.isEnded ? .rowTitle : .sessionTitle)
                                .foregroundStyle(session.isEnded ? .secondary : .primary)
                                .lineLimit(wide ? 1 : 2)
                            Spacer(minLength: 4)
                            statusAndTime
                                .font(.rowTime)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .fixedSize()
                                // The buttons take its place on hover, as a sidebar count
                                // gives way to its ···, so no room is held for them.
                                .frame(minWidth: Self.actionsWidth, alignment: .trailing)
                                .opacity(showsActions ? 0 : 1)
                        }
                    }
                    .padding(.trailing, 6 + innerInset)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                // The full title, cut short in the row, and what a click does, as ↩ does.
                // ⌘I is left out: it acts only on a row shown as selected.
                .help("\(session.title)\n点按\(primaryTitle)")
                .accessibilityLabel(Copy.accessibilityLabel(session, now: now))
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityHint(Text(primaryTitle))
                .accessibilityValue(accessibilityValue)
                .accessibilityAction(named: "查看详情", onDetail)
                .accessibilityAction(named: "复制恢复命令", onCopy)
                .accessibilityAction(named: Text(revealTitle), onReveal)
                .accessibilityAction(named: "重命名") { renaming = true }
                .accessibilityActions {
                    if let task { Button("打开任务") { taskActions.open(task.id) } }
                    if let onClose { Button("关闭会话", action: onClose) }
                }
            }
        }
        .overlay(alignment: .topTrailing) {
            // Left out, not hidden, while they do not show, so Tab never stops on them.
            // The row's own actions keep them reachable.
            if showsActions && !renaming {
                HStack(spacing: 2) {
                    // Bare, as the ··· beside it is: two icon buttons side by side look alike.
                    Button(action: onDetail) {
                        Image(systemName: "info.circle")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: BellLayout.inlineControlSize, height: BellLayout.inlineControlSize)
                    }
                    .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
                    .accessibilityLabel("查看详情：\(session.title)")
                    .help("查看详情")
                    moreMenu
                }
                .padding(.trailing, 6 + innerInset)
                .padding(.top, (compact ? 4 : 7) + innerInset)
            }
        }
        .background(selected ? BellLayout.selectionFill : hovered ? BellLayout.controlFill : .clear, in: shape)
        .modifier(ListRowFocus(focused: keyboardFocused, radius: radius))
        .padding(.horizontal, BellLayout.rowInset - innerInset)
        .onHover { hovered = $0 }
        .contextMenu { commands(showingKeys: true) }
    }

    /// The row's commands, the same in its ··· menu and its context menu. The keys
    /// shown are the panel's own, acting on the selected row. Only the context menu shows
    /// them: the ··· menu stays in the window, where its key equivalents would answer ↩
    /// for whichever row comes first rather than the selected one.
    @ViewBuilder private func commands(showingKeys: Bool) -> some View {
        Button("查看详情", systemImage: "info.circle", action: onDetail)
            .keyboardShortcut(showingKeys ? KeyboardShortcut("i", modifiers: .command) : nil)
        Button("重命名…", systemImage: "pencil") { renaming = true }
        if let task {
            Button("打开任务", systemImage: "checklist") { taskActions.open(task.id) }
        }
        Menu("加入任务", systemImage: "checklist") {
            TaskMenuItems(session: session, tasks: tasks, actions: taskActions)
        }
        Button("生成小结", systemImage: "doc.text") { taskActions.summarize(session) }
        if let onToggleSeen {
            Divider()
            if session.state == .completed {
                Button("标为已读", systemImage: "checkmark.circle", action: onToggleSeen)
            } else {
                Button("标为未读", systemImage: "circle.inset.filled", action: onToggleSeen)
            }
            if let onAllSeen {
                Button("全部标为已读", systemImage: "checkmark.circle.fill", action: onAllSeen)
            }
        }
        Divider()
        Button(primaryTitle, systemImage: primarySymbol, action: onActivate)
            .keyboardShortcut(showingKeys ? KeyboardShortcut(.return, modifiers: []) : nil)
        Button("复制恢复命令", systemImage: "doc.on.doc", action: onCopy)
            .keyboardShortcut(showingKeys ? KeyboardShortcut("c", modifiers: .command) : nil)
        Button(revealTitle, systemImage: "folder", action: onReveal)
        if let onClose {
            Divider()
            Button("关闭会话…", systemImage: "xmark.circle", role: .destructive, action: onClose)
        }
    }

    /// The row keeps one entry point for the rest of its actions, shown on hover or selection.
    private var moreMenu: some View {
        MoreMenu(label: "更多操作：\(session.title)") { commands(showingKeys: false) }
    }

    /// "等你 · 3 分钟前": the state in words beside the lamp's colour, then how long. A
    /// compact row keeps the state in words even when time has to give up its space. An
    /// idle row writes only the time: its hollow lamp already says there is nothing to do.
    private var statusAndTime: Text {
        let time = Text(now.relativeLabel(since: Copy.since(session)))
        if !statusPending && !session.isEnded && session.state == .idle { return time }
        let label = statusPending ? "可能已关闭" : Copy.statusWord(session)
        // Not the lamp's colour while it may be gone: nothing waits on the user there.
        let color: Color = switch kind {
        case _ where statusPending: .secondary
        case .waiting: .amberText
        case .failed: .bellRed
        default: .secondary
        }
        let status = Text(label).foregroundStyle(color)
        return wide ? status + Text(" · ") + time : status
    }

    /// Lamp, then the title line, summary and meta. The field is 6 pt taller than the
    /// title, so the padding gives those back and the row keeps its height while renaming.
    private func rowContent<Title: View>(@ViewBuilder title: () -> Title) -> some View {
        let padding: CGFloat = (compact ? 6 : 10) - (renaming ? 3 : 0)
        return HStack(alignment: .top, spacing: BellLayout.rowGap) {
            // Centred on the title's line, whatever stands under it.
            LampView(kind: kind).padding(.top, renaming ? 5 : 2)
            VStack(alignment: .leading, spacing: 4) {
                title()
                summary
                meta
            }
        }
        .padding(.leading, BellLayout.rowLeading + innerInset)
        .padding(.vertical, padding + innerInset)
        .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
        .contentShape(Rectangle())
    }

    /// Under the title: how the latest round stands, or what was asked when that says
    /// more. A wide list shows both, what was asked above how it stands.
    @ViewBuilder private var summary: some View {
        if let feedback {
            Label(feedback, systemImage: feedbackFailed ? "exclamationmark.circle" : "checkmark")
                .labelStyle(TightLabelStyle())
                .font(.rowDetail)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        } else if !compact && !statusPending {
            // The state's word alone repeats the status beside the title.
            let lines = (wide ? Copy.summaryLines(session) : [Copy.summary(session)])
                .filter { !$0.text.isEmpty && ($0.asked || $0.text != Copy.statusWord(session)) }
            if !lines.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(lines.indices, id: \.self) { index in
                        let line = lines[index]
                        Group {
                            if line.asked {
                                Text("你：").fontWeight(.medium) + Text(line.text)
                            } else {
                                Text(line.text)
                            }
                        }
                        .font(.rowDetail)
                        .foregroundStyle(summaryColor(line))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    }
                }
            }
        }
    }

    /// Both lines sit below the title, which keeps the only primary text. The question
    /// keeps the answer's grey, as tertiary is too faint to read on a card; its bold
    /// "你：" keeps the two from reading as one wrapped sentence. Only what it waits for
    /// takes the amber.
    private func summaryColor(_ line: Copy.Summary) -> AnyShapeStyle {
        if line.asked { return AnyShapeStyle(.secondary) }
        return kind == .waiting ? AnyShapeStyle(Color.amberText) : AnyShapeStyle(.secondary)
    }

    /// Task, project and checkout context each appear only when there is something to show.
    /// Closed rows retain their checkout when it identifies a linked worktree.
    @ViewBuilder private var meta: some View {
        let project = showProject ? session.project.name : nil
        // A closed row keeps its branch: it says where resuming goes. Not when the header
        // above already says it, unless the checkout has moved off it.
        let branch = self.branch.flatMap { $0 == headerBranch && movedTo == nil ? nil : $0 }
        let showsMeta = !compact || project != nil || worktreeName != nil || branch != nil
        let worktree = session.project.worktree
        let tag = kindTag
        if showsMeta, tag != nil || project != nil || branch != nil || worktree != nil {
            HStack(spacing: 8) {
                if let tag {
                    if review == nil, weekly == nil, let task {
                        // Its own button inside the row's: the tag goes to the task, not the terminal.
                        Button { taskActions.open(task.id) } label: {
                            KindTag(text: tag.text, symbol: tag.symbol, helpText: "打开任务：\(task.title)")
                        }
                        .buttonStyle(.plain)
                    } else {
                        KindTag(text: tag.text, symbol: tag.symbol)
                    }
                }
                if let project {
                    MetaChip(text: project, symbol: "folder", highlight: highlight)
                }
                if let worktree, branch == nil {
                    MetaChip(text: "Worktree", symbol: "rectangle.stack", helpText: worktree)
                        .fixedSize()
                }
                if let branch {
                    // In a worktree the branch takes the worktree's icon instead of a chip of its
                    // own. Moved off: a warning sign besides the colour, for those who cannot tell amber.
                    let symbol = movedTo != nil ? "exclamationmark.triangle"
                        : worktree != nil ? "rectangle.stack" : "arrow.triangle.branch"
                    MetaChip(text: branch, symbol: symbol,
                             monospaced: true,
                             color: movedTo == nil ? .secondary : .amberText, highlight: highlight,
                             helpText: movedTo.map { "目录现在检出的是 \($0)，回到会话时会提示切回 \(branch)" }
                                ?? worktree.map { "\(branch)\nWorktree：\($0)" })
                        .layoutPriority(1)
                }
            }
            // With the stack's 4: 8 from the summary, as UI_DESIGN.md §4.4 asks.
            .padding(.top, 4)
            .accessibilityHidden(true)
        }
    }
}

/// An item in the row's meta line: text with its icon, so it never reads as a button
/// and never takes the lamps' colours. Quiet, amber only for a branch the checkout moved off.
private struct MetaChip: View {
    let text: String
    let symbol: String
    var monospaced = false
    var color: Color = .secondary
    var highlight: String?
    var helpText: String?

    var body: some View {
        Label {
            Text(SearchHighlight.text(text, term: highlight)).lineLimit(1).truncationMode(.middle)
        } icon: {
            Image(systemName: symbol).font(.system(size: 9.5))
        }
        .labelStyle(TightLabelStyle())
        .font(monospaced ? .system(size: 11, design: .monospaced) : .rowMeta)
        .foregroundStyle(color)
        .frame(height: 18)
        .help(helpText ?? text)
    }
}

/// A single tag for associated work, on an accent wash to set it apart from Git metadata;
/// the text stays primary, as small accent text is too faint.
private struct KindTag: View {
    let text: String
    let symbol: String
    var helpText: String?

    var body: some View {
        Label {
            Text(text).lineLimit(1).truncationMode(.tail)
        } icon: {
            Image(systemName: symbol).font(.system(size: 9.5))
        }
        .labelStyle(TightLabelStyle())
        .font(.rowMeta)
        .foregroundStyle(.primary)
        .padding(.horizontal, 6)
        .frame(height: 18)
        .background(Color.bellAccent.opacity(0.1), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
        .fixedSize(horizontal: false, vertical: true)
        .help(helpText ?? text)
        .accessibilityHidden(true)
    }
}

extension Date {
    /// "刚刚", "5 分钟前", "2 小时前", "3 天前": how long ago, as the rows show it.
    func relativeLabel(since earlier: Date) -> String {
        let minutes = Int(max(timeIntervalSince(earlier), 0) / 60)
        if minutes < 1 { return "刚刚" }
        if minutes < 60 { return "\(minutes) 分钟前" }
        if minutes < 24 * 60 { return "\(minutes / 60) 小时前" }
        return "\(minutes / (24 * 60)) 天前"
    }
}
