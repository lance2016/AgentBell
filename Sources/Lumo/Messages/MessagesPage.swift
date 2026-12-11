import BellCore
import BellUI
import PeerChat
import PeerTransport
import PeerWire
import SwiftUI

/// 消息: the colleagues talked with, latest first, then those on the network not yet
/// talked with; beside them, or in their place when narrow, the conversation open.
struct MessagesPage: View {
    let chat: ChatCenter
    let stickers: StickerShelf
    @Binding var conversationID: String?
    /// What each conversation holds unsent, kept on the panel's state while the page is away.
    @Binding var drafts: [String: ChatDraft]
    let openSettings: () -> Void
    /// Bumped when ⌘V holds a picture for the open conversation.
    var pasteRequest = 0
    /// The page's header already leads back to the list, as in the one-column panel: the
    /// conversation then shows no back button of its own.
    var backInHeader = false

    @State private var deleting: Conversation?
    @State private var query = ""
    /// The list has the keyboard: ↑↓ move, ↩ opens.
    @FocusState private var listFocused: Bool
    @State private var keyboardID: String?

    static let listWidth: CGFloat = 264
    /// Narrower than this, the list and the conversation take turns.
    static let splitWidth: CGFloat = 600

    var body: some View {
        GeometryReader { geometry in
            if geometry.size.width >= Self.splitWidth {
                HStack(spacing: 0) {
                    list
                        .frame(width: Self.listWidth)
                        .background(BellLayout.contentFill)
                    Rectangle().fill(BellLayout.hairline).frame(width: 1).accessibilityHidden(true)
                    detail(back: nil)
                }
            } else if open != nil {
                detail(back: backInHeader ? nil : { conversationID = nil })
            } else {
                list
            }
        }
        .alert("删除和 \(deleting?.name ?? "") 的聊天记录？", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), presenting: deleting) { conversation in
            Button("删除", role: .destructive) {
                if conversationID == conversation.id { conversationID = nil }
                chat.delete(conversation.id)
                drafts[conversation.id] = nil
            }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("只删除这台 Mac 上的记录，对方那里的不受影响。")
        }
    }

    // MARK: - The list

    /// A conversation, or a colleague on the network with none yet.
    private struct Row: Identifiable {
        let id: String
        let name: String
        let avatar: String?
        let online: Bool
        var presence: PeerPresence?
        let last: ChatMessage?
        let unread: Int
        var muted = false
        var pinned = false
    }

    private var talked: [Row] {
        chat.conversations.map { conversation in
            let peer = chat.peer(for: conversation)
            return Row(id: conversation.id, name: conversation.name, avatar: conversation.avatar,
                       online: peer != nil, presence: peer?.presence, last: conversation.last,
                       unread: conversation.unreadCount, muted: conversation.muted, pinned: conversation.pinned)
        }
    }

    private var others: [Row] {
        chat.messenger.peers.compactMap { peer in
            let conversation = chat.conversation(with: peer)
            guard chat.conversation(conversation.id) == nil else { return nil }
            return Row(id: conversation.id, name: peer.title(among: chat.messenger.peers), avatar: peer.avatar,
                       online: true, presence: peer.presence, last: nil, unread: 0)
        }
    }

    private var list: some View {
        let allTalked = talked
        let allOthers = others
        let talked = ReportSearch.filter(allTalked, query: query) { [$0.name] }
        let others = ReportSearch.filter(allOthers, query: query) { [$0.name] }
        let ids = (talked + others).map(\.id)
        return VStack(spacing: 0) {
            if chat.messenger.status != .ready { networkNote }
            if allTalked.isEmpty && allOthers.isEmpty {
                ContentUnavailableView {
                    Label("还没有同事", systemImage: "person.2")
                } description: {
                    Text("同一局域网里开着 \(AppBrand.displayName) 的同事会出现在这里")
                }
                .frame(maxHeight: .infinity)
            } else {
                ReportSearchField(prompt: "搜索同事", text: $query,
                                  moveDown: ids.isEmpty ? nil : { listFocused = true })
                    .padding(.horizontal, 8)
                    .padding(.top, 8)
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            if ids.isEmpty {
                                Text("没有匹配的同事")
                                    .font(.rowDetail)
                                    .foregroundStyle(.secondary)
                                    .padding(8)
                            }
                            ForEach(talked) { row($0) }
                            if !others.isEmpty {
                                Text("在线的同事")
                                    .font(.rowMeta)
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 8)
                                    .padding(.top, talked.isEmpty ? 4 : 16)
                                    .padding(.bottom, 4)
                                    .accessibilityAddTraits(.isHeader)
                                ForEach(others) { row($0) }
                            }
                        }
                        .padding(8)
                    }
                    .background(alignment: .topLeading) {
                        ListKeyboardTarget(enabled: !ids.isEmpty)
                            .focused($listFocused)
                            .accessibilityLabel("同事列表")
                            .accessibilityHint("用上下方向键选择，回车打开对话")
                            .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
                                guard listFocused, press.modifiers.isEmpty, !ids.isEmpty else { return .ignored }
                                let step = press.key == .upArrow ? -1 : 1
                                let next = ids.firstIndex { $0 == keyboardID }.map { $0 + step } ?? 0
                                let id = ids[min(max(next, 0), ids.count - 1)]
                                keyboardID = id
                                proxy.scrollTo(id)
                                return .handled
                            }
                            .onKeyPress(keys: [.return], phases: .down) { press in
                                guard listFocused, press.modifiers.isEmpty, let id = keyboardID, ids.contains(id)
                                else { return .ignored }
                                conversationID = id
                                return .handled
                            }
                    }
                    .onChange(of: listFocused) { _, focused in
                        guard focused, !ids.contains(where: { $0 == keyboardID }) else { return }
                        keyboardID = conversationID.flatMap { ids.contains($0) ? $0 : nil } ?? ids.first
                        if let id = keyboardID { proxy.scrollTo(id) }
                    }
                }
            }
        }
    }

    /// Why nothing can go or come now, with the way to fix it.
    private var networkNote: some View {
        HStack(spacing: 8) {
            Text(ProfileCard.status(chat.messenger.status, found: 0))
                .font(.rowDetail)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            Spacer(minLength: 8)
            if chat.messenger.status != .starting {
                Button("打开同事互传设置…", action: openSettings)
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) { CardDivider() }
    }

    private func row(_ row: Row) -> some View {
        let picked = conversationID == row.id
        return Button { conversationID = row.id } label: {
            HStack(spacing: 10) {
                PresenceAvatar(emoji: row.avatar, size: 32, online: row.online, presence: row.presence)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(row.name)
                            .font(row.unread > 0 ? .sessionTitle : .rowTitle)
                            .lineLimit(1)
                        if row.pinned {
                            Image(systemName: "pin.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(.secondary)
                                .help("已置顶")
                        }
                        if row.muted {
                            Image(systemName: "bell.slash.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(.secondary)
                                .help("消息免打扰")
                        }
                        Spacer(minLength: 4)
                        if let last = row.last {
                            Text(ChatTime.short(last.at))
                                .font(.rowTime)
                                .foregroundStyle(.secondary)
                        }
                    }
                    HStack(spacing: 6) {
                        Text(Self.preview(row))
                            .font(.rowDetail)
                            .foregroundStyle(row.last?.delivery == .failed ? Color.bellRed : .secondary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if row.unread > 0 {
                            FilledBadge(count: row.unread, color: row.muted ? Color.secondary : Color(nsColor: .systemRed))
                        }
                    }
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 52)
            .contentShape(Rectangle())
            .background(picked ? BellLayout.selectionFill : .clear,
                        in: RoundedRectangle(cornerRadius: BellLayout.rowRadius + 2, style: .continuous))
        }
        .buttonStyle(BellButtonStyle(radius: BellLayout.rowRadius + 2))
        .modifier(ListRowFocus(focused: listFocused && keyboardID == row.id, radius: BellLayout.rowRadius + 2))
        .id(row.id)
        .accessibilityLabel(row.name)
        .accessibilityValue([row.online ? PresenceAvatar.label(row.presence) : "不在线", row.pinned ? "已置顶" : nil, row.muted ? "免打扰" : nil,
                             row.unread > 0 ? "\(row.unread) 条未读" : nil,
                             Self.preview(row)].compactMap { $0 }.joined(separator: "，"))
        .contextMenu {
            if let conversation = chat.conversation(row.id) {
                ConversationMenu(chat: chat, conversation: conversation) { deleting = conversation }
            }
        }
    }

    private static func preview(_ row: Row) -> String {
        guard let last = row.last else { return row.online ? PresenceAvatar.label(row.presence) : "" }
        if last.delivery == .failed { return "没有送达：" + last.content.preview }
        if last.delivery == .queued { return "等对方上线：" + last.content.preview }
        if last.content.kind == .interaction, last.content.action == ChatInteraction.poke {
            return last.direction == .outgoing ? "你戳了戳对方" : "戳了戳你"
        }
        if last.content.kind == .revoked { return last.direction == .outgoing ? "你撤回了一条消息" : "对方撤回了一条消息" }
        return (last.direction == .outgoing ? "我：" : "") + last.content.preview
    }

    // MARK: - The conversation

    /// The conversation picked: one with history, or a colleague on the network not yet
    /// talked with.
    private var open: (conversation: Conversation, peer: PeerEndpoint?)? {
        guard let conversationID else { return nil }
        if let conversation = chat.conversation(conversationID) {
            return (conversation, chat.peer(for: conversation))
        }
        guard let peer = chat.messenger.peers.first(where: { chat.conversation(with: $0).id == conversationID })
        else { return nil }
        return (chat.conversation(with: peer), peer)
    }

    @ViewBuilder private func detail(back: (() -> Void)?) -> some View {
        if let open {
            ConversationView(chat: chat, stickers: stickers, conversation: open.conversation, peer: open.peer,
                             draft: Binding(get: { drafts[open.conversation.id] ?? ChatDraft() },
                                            set: { drafts[open.conversation.id] = $0 }),
                             back: back, delete: { deleting = open.conversation }, pasteRequest: pasteRequest)
                .id(open.conversation.id)
        } else {
            ContentUnavailableView {
                Label("选一位同事", systemImage: ToolPage.messages.symbol)
            } description: {
                Text("左边是聊过的同事，和现在在线的同事")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// A colleague's emoji tile, with a dot while they are on the network: green when free,
/// purple in a meeting, grey when away.
struct PresenceAvatar: View {
    let emoji: String?
    var size: CGFloat = 32
    let online: Bool
    var presence: PeerPresence?

    /// What the dot means, in words.
    static func label(_ presence: PeerPresence?) -> String {
        switch presence {
        case .meeting?: "开会中"
        case .away?: "暂时离开"
        case .busy?: "忙碌"
        default: "在线"
        }
    }

    private var color: Color {
        switch presence {
        case .meeting?: .purple
        case .away?: .gray
        case .busy?: .orange
        default: .greenLamp
        }
    }

    var body: some View {
        PeerAvatar(emoji: emoji, size: size)
            .overlay(alignment: .bottomTrailing) {
                if online {
                    Circle()
                        .fill(color)
                        .frame(width: size * 0.28, height: size * 0.28)
                        .overlay(Circle().strokeBorder(BellLayout.contentFill, lineWidth: 2))
                        .offset(x: 1, y: 1)
                        .accessibilityHidden(true)
                }
            }
    }
}

/// When a message was written or came, the way a chat says it.
enum ChatTime {
    /// 14:05 today, 昨天 yesterday, else 12月4日.
    static func short(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return time(date, calendar: calendar) }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "昨天"
        }
        return day(date, now: now, calendar: calendar)
    }

    /// A line between messages far apart: 14:05, 昨天 14:05, 12月4日 14:05.
    static func divider(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let time = time(date, calendar: calendar)
        if calendar.isDate(date, inSameDayAs: now) { return time }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "昨天 " + time
        }
        return day(date, now: now, calendar: calendar) + " " + time
    }

    private static func time(_ date: Date, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }

    private static func day(_ date: Date, now: Date, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = calendar.isDate(date, equalTo: now, toGranularity: .year) ? "M月d日" : "yyyy年M月d日"
        return formatter.string(from: date)
    }
}
