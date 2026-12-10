import BellCore
import BellUI
import SwiftUI

extension PanelView {
    /// A project's closed sessions on one card under the open ones, by day, a page at a
    /// time: the ones AgentBell saw close and the older ones from Claude Code's own files.
    /// Its rows resume in the terminal.
    @ViewBuilder func closedCard(_ project: ProjectEntry, now: Date) -> some View {
        let items = state.closedItems(project, store)
        if !items.isEmpty {
            let expanded = state.showsClosed(project)
            let page = state.closedPage(items, of: project)
            let unread = page.compactMap(\.saved)
            let sessions = state.closedSessions(page, store).filter { state.matches($0) }
            VStack(spacing: 0) {
                closedHeading(project, count: items.count, expanded: expanded)
                if expanded {
                    CardDivider()
                    ForEach(Self.byDay(sessions, now: now), id: \.title) { day in
                        Text(day.title)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.leading, BellLayout.rowTextLeading)
                            .padding(.top, 10)
                            .accessibilityAddTraits(.isHeader)
                        sessionRows(day.sessions, now: now, compact: true)
                    }
                    if store.history.isLoading(unread) {
                        ProgressView().controlSize(.small).frame(height: 36)
                    } else if items.count > page.count {
                        // Quiet, like the detail's 加载更早的对话: the link style would paint it in the accent.
                        Button { state.showMoreClosed(project.id) } label: {
                            Text("显示更多（还有 \(items.count - page.count) 个）")
                                .font(.rowDetail)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .frame(height: 24)
                        }
                        .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
                        .frame(height: 36)
                    }
                }
            }
            .modifier(SessionGroupSurface())
            .task(id: unread.map(\.file.id)) { store.history.load(unread) }
        }
    }

    /// A fold while something is open; with nothing open, the closed ones are the page.
    @ViewBuilder private func closedHeading(_ project: ProjectEntry, count: Int, expanded: Bool) -> some View {
        let foldable = !project.live.isEmpty
        let heading = HStack(spacing: 8) {
            PanelSymbol(name: "clock")
            Text("已关闭").font(.groupName)
            Spacer(minLength: 4)
            CountBadge(count: count).accessibilityLabel("\(count) 个会话")
            disclosure(foldable ? expanded : nil)
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .contentShape(Rectangle())
        .help("关闭的会话一直留到 Claude Code 清理它的记录，默认 30 天。点一行在终端恢复，ⓘ 看详情")
        if foldable {
            Button { state.toggleHistory(for: project.id) } label: { heading }
                .buttonStyle(BellButtonStyle())
                .accessibilityValue(expanded ? "已展开" : "已折叠")
        } else {
            heading
        }
    }

    /// Sessions under the day they were last used, keeping their order.
    private static func byDay(_ sessions: [Session], now: Date) -> [(title: String, sessions: [Session])] {
        var days: [(title: String, sessions: [Session])] = []
        for session in sessions {
            let title = SessionHistory.dayTitle(session.endedAt ?? now, now: now)
            if days.last?.title == title {
                days[days.count - 1].sessions.append(session)
            } else {
                days.append((title, [session]))
            }
        }
        return days
    }
}
