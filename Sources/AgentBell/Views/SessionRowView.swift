import BellCore
import SwiftUI

/// One session. A click does the one thing you came for: back to its terminal, or, once
/// the session has ended, copy `claude --resume`. Everything else (the detail, renaming,
/// closing) is in the trailing ··· menu, the same as the context menu.
struct SessionRowView: View {
    let session: Session
    let now: Date
    let showProject: Bool
    let compact: Bool
    /// The list has room for the question and where it stands, each on its own line.
    let wide: Bool
    let selected: Bool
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

    @ViewState private var hovered = false

    /// What the row keeps clear inside its fill where the card has no inset around it.
    private var innerInset: CGFloat { fillsCard ? BellLayout.rowInset : 0 }

    private var kind: LampKind { LampKind(session) }

    private var primaryTitle: String { session.isEnded ? "在终端恢复" : (host ?? .terminal).backTitle }

    /// The unfinished task this session was added to, if any: the row's one real tag.
    private var task: DevTask? {
        compact ? nil : tasks.tasks(containing: session.id).first { $0.status != .done }
    }

    private var review: ReviewCheckout? { session.project.review }

    /// A review's checkout is a detached commit: what it compares says more.
    private var branch: String? { review == nil ? session.project.branch : review?.range }

    /// The name of the linked checkout, including checkouts used for code review.
    private var worktreeName: String? {
        guard let worktree = session.project.worktree else { return nil }
        return (worktree as NSString).lastPathComponent
    }

    private var checkoutTitle: String? {
        if worktreeName != nil { return "Worktree" }
        return session.project.branch == nil ? nil : "主检出"
    }

    private var revealTitle: String {
        worktreeName == nil ? "在访达中显示" : "在访达中显示 Worktree"
    }

    private var weekly: WeeklyCheckout? { session.project.weekly }

    /// A code review, a weekly report, or a session in an unfinished task, named beside the
    /// title so it stands apart from plain sessions.
    private var kindTag: (text: String, symbol: String)? {
        if review != nil { return ("代码审查", "text.magnifyingglass") }
        if weekly != nil { return ("周报", "calendar") }
        if let task {
            // Short enough to leave the title room; the detail names the task in full.
            let name = task.title.count > 16 ? task.title.prefix(16) + "…" : task.title
            return ("任务 · \(name)", "checklist")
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
            statusPending ? "会话状态待确认" : nil,
            kindDescription,
            worktreeName.map { "Worktree \($0)" } ?? checkoutTitle,
            task.map { "任务 \($0.title)" }
        ]
        return parts.compactMap { $0 }.joined(separator: "，")
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: fillsCard ? BellLayout.groupRadius : BellLayout.rowRadius + 2,
                                     style: .continuous)
        HStack(alignment: .top, spacing: 0) {
            if renaming {
                // Not inside the row's button: clicks in the field must not go to the terminal.
                rowContent {
                    RenameField(title: session.title, size: .row,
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
                                .lineLimit(1)
                            if let kindTag {
                                // What kind of session, not how it stands: a plain one has none.
                                KindTag(text: kindTag.text, symbol: kindTag.symbol)
                                    .layoutPriority(1)
                            }
                            Spacer(minLength: 4)
                            statusAndTime
                                .font(.rowTime)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .fixedSize()
                        }
                    }
                }
                .buttonStyle(.plain)
                .help(primaryTitle)
                .accessibilityLabel(Copy.accessibilityLabel(session, now: now))
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityHint(primaryTitle)
                .accessibilityValue(accessibilityValue)
                .accessibilityAction(named: "查看详情", onDetail)
                .accessibilityAction(named: "复制恢复命令", onCopy)
                .accessibilityAction(named: Text(revealTitle), onReveal)
                .accessibilityAction(named: "重命名") { renaming = true }
                .accessibilityActions {
                    if let onClose { Button("关闭会话", action: onClose) }
                }

                // Level with the title, however many lines stand under it.
                moreMenu
                    .padding(.leading, 4)
                    .padding(.trailing, 6 + innerInset)
                    .padding(.top, (compact ? 4 : 6) + innerInset)
            }
        }
        .background(selected ? BellLayout.selectionFill : hovered ? BellLayout.controlFill : .clear, in: shape)
        .padding(.horizontal, BellLayout.rowInset - innerInset)
        .onHover { hovered = $0 }
        .contextMenu { commands }
    }

    /// The row's commands, the same in its ··· menu and its context menu. A click already
    /// goes back to the terminal, so the menu opens on the rest: first what happens inside
    /// AgentBell, then what goes outside it, the destructive one last on its own. The keys
    /// shown are the panel's own, acting on the selected row.
    @ViewBuilder private var commands: some View {
        Button("查看详情", systemImage: "info.circle", action: onDetail)
            .keyboardShortcut("i", modifiers: .command)
        Button("重命名…", systemImage: "pencil") { renaming = true }
        Menu("加入任务", systemImage: "checklist") {
            TaskMenuItems(session: session, tasks: tasks, actions: taskActions)
        }
        Button("生成小结", systemImage: "doc.text") { taskActions.summarize(session) }
        Divider()
        Button(primaryTitle, systemImage: session.isEnded ? "arrow.uturn.forward" : "terminal", action: onActivate)
            .keyboardShortcut(.return, modifiers: [])
        Button("复制恢复命令", systemImage: "doc.on.doc", action: onCopy)
            .keyboardShortcut("c", modifiers: .command)
        Button(revealTitle, systemImage: "folder", action: onReveal)
        if let onClose {
            Divider()
            Button("关闭会话…", systemImage: "xmark.circle", role: .destructive, action: onClose)
        }
    }

    /// One way into everything else the row can do. Shown on the row being pointed at or
    /// picked, its place always kept, so the lamp stays the loudest thing and rows never jump.
    private var moreMenu: some View {
        let shown = hovered || selected
        return Menu { commands } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 13))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .foregroundStyle(.secondary)
        .frame(width: BellLayout.inlineControlSize, height: BellLayout.inlineControlSize)
        .opacity(shown ? 1 : 0)
        .allowsHitTesting(shown)
        .help("更多")
        .accessibilityLabel("更多操作：\(session.title)")
    }

    /// "等你 · 3 分钟前": the state in words beside the lamp's colour, then how long. A
    /// closed row keeps to its time, as does one whose state is still being checked.
    private var statusAndTime: Text {
        let time = Text(now.relativeLabel(since: Copy.since(session)))
        guard !compact, !session.isEnded, !statusPending else { return time }
        let color: Color = switch kind {
        case .waiting: .amberText
        case .failed: .bellRed
        default: .secondary
        }
        return Text(Copy.statusWord(session)).foregroundStyle(color) + Text(" · ") + time
    }

    /// Lamp, then the title line, summary and meta. The field is 6 pt taller than the
    /// title, so the padding gives those back and the row keeps its height while renaming.
    private func rowContent<Title: View>(@ViewBuilder title: () -> Title) -> some View {
        let padding: CGFloat = (compact ? 8 : 10) - (renaming ? 3 : 0)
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

    /// Under the title, one line: how the latest round stands, or what was asked when
    /// that says more. A closed session keeps to its name; its last round is old news.
    @ViewBuilder private var summary: some View {
        if let feedback {
            Label(feedback, systemImage: "checkmark")
                .labelStyle(TightLabelStyle())
                .font(.rowDetail)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        } else if statusPending {
            Text("会话状态待确认")
                .font(.rowDetail)
                .foregroundStyle(.secondary)
        } else if !compact {
            let lines = wide ? Copy.summaryLines(session) : [Copy.summary(session)]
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
                    .foregroundStyle(summaryColor(line, answersQuestion: lines.count > 1))
                    .lineLimit(1)
                    .truncationMode(.tail)
                }
            }
        }
    }

    /// The question stays quiet. Under it, the answer is one step darker so the two
    /// lines never read as one wrapped sentence; only what it waits for takes the amber.
    private func summaryColor(_ line: Copy.Summary, answersQuestion: Bool) -> Color {
        if line.asked { return .secondary }
        if kind == .waiting { return .amberText }
        return answersQuestion ? .primary : .secondary
    }

    /// Project, branch and worktree, each only when there is one; no line at all otherwise.
    /// Closed rows retain their checkout when it identifies a linked worktree.
    @ViewBuilder private var meta: some View {
        let project = showProject ? session.project.name : nil
        // Branch search can also reveal the main checkout metadata on a closed row.
        let showsMeta = !compact || worktreeName != nil || SearchHighlight.contains(branch, highlight)
        if showsMeta, host != nil || project != nil || branch != nil || worktreeName != nil {
            HStack(spacing: 12) {
                if let host {
                    // Terminal, VS Code or another app: where a click goes back to.
                    MetaChip(text: host.title, symbol: host.symbol)
                }
                if let project {
                    MetaChip(text: project, symbol: "folder", highlight: highlight)
                }
                if let checkoutTitle {
                    MetaChip(text: checkoutTitle, symbol: worktreeName == nil ? "folder" : "rectangle.stack",
                             helpText: session.project.worktree ?? session.project.root)
                        .padding(.horizontal, 5)
                        .background(.secondary.opacity(0.09), in: RoundedRectangle(cornerRadius: 4))
                        .fixedSize()
                }
                if let branch {
                    MetaChip(text: branch, symbol: "arrow.triangle.branch", monospaced: true,
                             color: .branchText, highlight: highlight)
                        .layoutPriority(1)
                }
            }
            // 8 under the summary: the meta is its own group, not a third summary line.
            .padding(.top, 4)
            .accessibilityHidden(true)
        }
    }
}

/// An item in the row's meta line: text with its icon, so it never reads as a button
/// and never takes the lamps' colours. Quiet, except the branch in its own colour.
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

/// The kind of a session that is not a plain one, beside its title: the one tag in the
/// row, in the accent, so code reviews, weekly reports and task work stand apart.
private struct KindTag: View {
    let text: String
    let symbol: String

    var body: some View {
        Label {
            Text(text).lineLimit(1).truncationMode(.tail)
        } icon: {
            Image(systemName: symbol).font(.system(size: 9.5))
        }
        .labelStyle(TightLabelStyle())
        .font(.rowMeta)
        .foregroundStyle(Color.bellAccent)
        .padding(.horizontal, 6)
        .frame(height: 18)
        .background(Color.bellAccent.opacity(0.1), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
        .fixedSize()
        .help(text)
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
