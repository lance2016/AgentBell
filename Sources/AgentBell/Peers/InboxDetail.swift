import AppKit
import BellCore
import PeerTransport
import PeerWire
import SwiftUI

/// What a colleague sent, on the 审查 page. A report can be read or copied, then hung on
/// a task, marked handled, or deleted; once on a task it leaves the inbox and the task
/// keeps it. A message is read and answered.
struct InboxDetail: View {
    let item: InboxItem
    let store: SessionStore
    let openTask: (UUID) -> Void
    let back: () -> Void

    @State private var draft: MessageDraft?

    private var message: PeerMessage { item.message }
    private var isMessage: Bool { message.kind == .message }

    /// Where the sender's repository is on this Mac: the one of the same folder name.
    private var localRepository: String? {
        guard let name = message.repository else { return nil }
        return ReviewPreference.projects(in: store).first { ($0 as NSString).lastPathComponent == name }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                Divider()
                if isMessage {
                    Text(Self.attributed(message.text ?? ""))
                        .font(.body)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    MarkdownReport(message.report)
                }
            }
            .workspaceColumn(maxWidth: BellLayout.reportWidth)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .top, spacing: 0) {
            WorkspaceToolbar(columnWidth: BellLayout.reportWidth) {
                ReportBackButton(action: back)
                Text(isMessage ? "同事发来的消息" : "同事发来的报告").font(.rowTitle)
            } trailing: {
                if isMessage {
                    let sender = store.peers.sender(of: message)
                    Button("回复", systemImage: "arrowshape.turn.up.left") { draft = MessageDraft(to: sender?.deviceID) }
                        .disabled(sender == nil)
                        .help(sender == nil ? "\(message.sender) 现在不在局域网里" : "回复 \(message.sender)")
                    CopyReportButton(report: message.text ?? "", prefixed: false)
                } else {
                    CopyReportButton(report: message.report)
                }
                HandledButton(handled: item.isHandled) { store.peers.setHandled(item.id, $0) }
                if !isMessage {
                    ReviewTaskMenu(report: message.report, head: item.header?.head, branch: item.header?.sourceBranch,
                                   repository: localRepository, repositoryName: message.repository,
                                   tasks: store.tasks, attached: attached, openTask: openTask, suggestsMatch: true)
                        .fixedSize()
                }
                Button("删除", systemImage: "trash", role: .destructive) {
                    store.peers.delete(item.id)
                    back()
                }
                .help("从收件箱删除，几秒内可以撤销。不会通知对方")
            }
        }
        .sheet(item: $draft) { draft in
            MessageComposer(peers: store.peers, to: draft.to) { self.draft = nil }
        }
        .onAppear { store.peers.opened(item.id) }
    }

    @ViewBuilder private var header: some View {
        if isMessage {
            HStack(spacing: 12) {
                PeerAvatar(emoji: message.avatar, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(message.sender).font(.title3.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    Text(item.receivedAt.formatted(date: .abbreviated, time: .shortened) + (item.isHandled ? " · 已处理" : ""))
                        .foregroundStyle(.secondary)
                }
            }
        } else {
            reportHeader
        }
    }

    private var reportHeader: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(InboxRow.headline(item)).font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            if let header = item.header, header.mergeRequestTitle != nil {
                Text(header.range).foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                Text(InboxRow.people(item))
                Text("·")
                Text(item.receivedAt.formatted(date: .abbreviated, time: .shortened))
                if let name = message.repository {
                    Text("·")
                    Text(name)
                }
                if message.kind == .test {
                    Text("·")
                    Text("测试消息")
                }
                if item.isHandled {
                    Text("·")
                    Text("已处理")
                }
                if let link = item.header?.mergeRequest, let url = URL(string: link) {
                    Text("·")
                    Link("打开 MR", destination: url)
                }
            }
            .foregroundStyle(.secondary)
        }
    }

    /// Links and inline Markdown work; line breaks stay as typed.
    private static func attributed(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }

    private func attached(_ id: UUID) {
        store.peers.remove(item.id)
        openTask(id)
    }
}

/// 同事发来: the reports waiting, newest first, then the handled ones folded away. Each
/// row copies in one click, so a report can go straight into a session of one's own.
struct InboxList: View {
    let peers: PeerExchange
    @Binding var query: String
    var searchFocusRequest = 0
    let open: (InboxItem) -> Void

    @State private var showsHandled = false
    @State private var confirmingClear = false
    @State private var draft: MessageDraft?

    var body: some View {
        let items = peers.inbox
        let shown = ReportSearch.filter(items, query: query, text: InboxRow.searchText)
        let groups = InboxGroups(shown)
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if !items.isEmpty {
                    ReportSearchField(prompt: "搜索 MR、发送人或提交人", text: $query, focusRequest: searchFocusRequest)
                } else {
                    Spacer(minLength: 0)
                }
                Button("写消息…", systemImage: "square.and.pencil") { draft = MessageDraft() }
                    .disabled(peers.status != .ready)
                    .help(peers.status == .ready ? "给局域网里的同事发一条消息" : ProfileCard.status(peers.status, found: 0))
            }
            .padding(.top, BellLayout.inset)
            .centeredColumn(maxWidth: BellLayout.readingWidth)
            ScrollView {
                VStack(spacing: BellLayout.sectionGap) {
                    if let deleted = peers.recentlyDeleted { undoBar(deleted) }
                    if items.isEmpty {
                        emptyInbox
                    } else if shown.isEmpty {
                        ContentUnavailableView("没有匹配的报告或消息", systemImage: "magnifyingglass")
                    } else {
                        if groups.counted.isEmpty {
                            Text("都处理完了").foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 12)
                        } else {
                            card {
                                WaitingHeader(title: "待处理 \(groups.counted.count)",
                                              note: "看过不会减少，点右边的 ✓ 标为已处理后才不计数")
                                CardDivider(leading: 12)
                                rows(groups.counted)
                            }
                        }
                        if !groups.tests.isEmpty {
                            card {
                                WaitingHeader(title: "测试消息 \(groups.tests.count)", note: "不计数")
                                CardDivider(leading: 12)
                                rows(groups.tests)
                            }
                        }
                        if !groups.handled.isEmpty {
                            card { handledSection(groups.handled) }
                        }
                    }
                }
                .workspaceColumn(maxWidth: BellLayout.readingWidth, top: 10)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(item: $draft) { draft in
            MessageComposer(peers: peers, to: draft.to) { self.draft = nil }
        }
        .confirmationDialog("清空已处理的报告和消息？", isPresented: $confirmingClear) {
            Button("清空", role: .destructive) { peers.deleteHandled() }
        } message: {
            Text("这些报告和消息会从收件箱删除，无法撤销。已挂到任务的报告不受影响。")
        }
        // The undo bar is easy to miss without seeing it.
        .onChange(of: peers.recentlyDeleted?.id, initial: true) { _, id in
            if id != nil { AccessibilityNotification.Announcement("已删除，几秒内可以撤销").post() }
        }
    }

    /// Says why nothing can come in when the exchange is off or failing, with the way to fix it.
    @ViewBuilder private var emptyInbox: some View {
        switch peers.status {
        case .ready, .starting:
            ContentUnavailableView(
                "同事发来的报告和消息会在这里", systemImage: "tray",
                description: Text("同事在审查报告里点「发给同事」，或者给你写消息，都会出现在这里。想先试试，可以在设置 › 同事互传给自己发一条测试消息"))
        case .off, .failed:
            ContentUnavailableView {
                Label(ProfileCard.status(peers.status, found: 0), systemImage: "tray")
            } description: {
                if case .failed(let reason) = peers.status {
                    Text("现在收不到同事发来的报告和消息：\(reason)")
                } else {
                    Text("打开后，同事发来的报告和消息会出现在这里")
                }
            } actions: {
                Button("打开同事互传设置…", action: peers.openSettings)
            }
        }
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) { content() }
            .modifier(SessionGroupSurface())
    }

    @ViewBuilder private func rows(_ items: [InboxItem]) -> some View {
        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
            if index > 0 { CardDivider(leading: 12) }
            row(item)
        }
    }

    private func row(_ item: InboxItem) -> some View {
        HStack(spacing: 4) {
            Button { open(item) } label: {
                InboxRow(item: item)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 12)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
            }
            .buttonStyle(BellButtonStyle())
            // The title in full, as the row cuts it short.
            .help(InboxRow.headline(item))
            if item.message.kind == .message {
                CopyReportButton(report: item.message.text ?? "", compact: true, prefixed: false)
            } else {
                CopyReportButton(report: item.message.report, compact: true)
            }
            HandledButton(handled: item.isHandled, compact: true) { peers.setHandled(item.id, $0) }
                .padding(.trailing, 8)
        }
        .contextMenu {
            Button(item.isHandled ? "移回待处理" : "标为已处理") { peers.setHandled(item.id, !item.isHandled) }
            Divider()
            Button("删除", role: .destructive) { peers.delete(item.id) }
        }
    }

    @ViewBuilder private func handledSection(_ items: [InboxItem]) -> some View {
        HStack(spacing: 8) {
            Button {
                showsHandled.toggle()
            } label: {
                Label("已处理 \(items.count)", systemImage: showsHandled ? "chevron.down" : "chevron.right")
                    .font(.groupName)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(showsHandled ? "收起" : "展开")
            Button("清空…") { confirmingClear = true }
                .buttonStyle(.borderless)
                .help("删除所有已处理的报告和消息")
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        if showsHandled {
            CardDivider(leading: 12)
            rows(items)
        }
    }

    private func undoBar(_ item: InboxItem) -> some View {
        HStack(spacing: 8) {
            Text("已删除「\(InboxRow.headline(item))」").lineLimit(1).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Button("撤销") { peers.undoDelete() }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .modifier(SessionGroupSurface())
    }
}

/// One item in 同事发来, behind its sender's avatar: for a report, which MR and whose it
/// is; for a message, its first line.
struct InboxRow: View {
    let item: InboxItem

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            PeerAvatar(emoji: item.message.avatar, size: 28)
                .opacity(item.isHandled ? 0.5 : 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(Self.headline(item)).fontWeight(.medium).lineLimit(1)
                Text(Self.people(item)).lineLimit(1).foregroundStyle(.secondary)
                Text(Self.detail(item)).font(.rowMeta).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// `!718 照片分享支持重试` for an MR, else the range, the report's or the message's first line.
    static func headline(_ item: InboxItem) -> String {
        guard let header = item.header, let number = header.mergeRequestNumber else { return item.title }
        return "!\(number) " + (header.mergeRequestTitle ?? header.range)
    }

    /// Who sent it, and whose MR it is when the report says.
    static func people(_ item: InboxItem) -> String {
        var parts = ["来自 \(item.message.sender)"]
        if let author = item.header?.mergeRequestAuthor { parts.append("提交人 \(author)") }
        return parts.joined(separator: " · ")
    }

    static func detail(_ item: InboxItem) -> String {
        var parts: [String] = []
        switch item.message.kind {
        case .test: parts.append("测试消息")
        case .message: parts.append("消息")
        case .review, .nudge: break
        }
        if let name = item.message.repository { parts.append(name) }
        if let header = item.header, header.mergeRequestTitle != nil { parts.append(header.range) }
        parts.append(item.receivedAt.formatted(date: .abbreviated, time: .shortened))
        return parts.joined(separator: " · ")
    }

    static func searchText(_ item: InboxItem) -> [String] {
        [headline(item), people(item), detail(item)]
    }
}

/// Copies the report and says 已复制 for a moment, then is a copy button again. Compact,
/// as on a row, it shows only its icon until it has copied.
struct CopyReportButton: View {
    let report: String
    var compact = false
    /// Off for a message: the words set for reports do not go before it.
    var prefixed = true
    @State private var copied = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            let prefix = prefixed ? UserDefaults.standard.string(forKey: PeerExchange.Key.copyPrefix) ?? "" : ""
            copied = NSPasteboard.general.setString(ReportCopy.text(report, prefix: prefix), forType: .string)
            if copied { AccessibilityNotification.Announcement("已复制").post() }
        } label: {
            let label = Label(copied ? "已复制" : "复制", systemImage: copied ? "checkmark" : "doc.on.doc")
            if compact && !copied { label.labelStyle(.iconOnly) } else { label.labelStyle(.titleAndIcon) }
        }
        .buttonStyle(.borderless)
        .help(prefixed ? "复制报告全文，贴进自己的会话里处理。设置 › 同事互传里可以在前面加一段固定的话" : "复制全文")
        .task(id: copied) {
            guard copied else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            copied = false
        }
    }
}

/// 同事发来 in three groups: what counts toward the red badge, test messages that never
/// count, and the handled ones.
struct InboxGroups {
    let counted: [InboxItem]
    let tests: [InboxItem]
    let handled: [InboxItem]

    init(_ items: [InboxItem]) {
        counted = items.filter(\.counts)
        tests = items.filter { !$0.isHandled && !$0.counts }
        handled = items.filter(\.isHandled)
    }
}

/// The top of a group that counts toward the red badge: how many, and what clears them.
struct WaitingHeader: View {
    let title: String
    let note: String

    var body: some View {
        HStack(spacing: 8) {
            Text(title).font(.groupName)
            Text(note).font(.rowMeta).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .accessibilityElement(children: .combine)
    }
}

/// 标为已处理 and back.
private struct HandledButton: View {
    let handled: Bool
    var compact = false
    let set: (Bool) -> Void

    var body: some View {
        Button { set(!handled) } label: {
            let label = Label(handled ? "移回待处理" : "标为已处理",
                              systemImage: handled ? "arrow.uturn.backward.circle" : "checkmark.circle")
            if compact { label.labelStyle(.iconOnly) } else { label.labelStyle(.titleAndIcon) }
        }
        .buttonStyle(.borderless)
        .help(handled ? "移回待处理" : "处理完了：收进「已处理」，不再计数")
    }
}

/// 发给同事: the colleagues on the network, the MR's author first; the report goes to the
/// one picked. The button says it is sending, then whom it reached; an alert says why not.
struct PeerSendMenu: View {
    let store: SessionStore
    let report: String?
    let repository: String?
    /// The saved review, to note whom it went to.
    let reviewID: String?
    /// Why it cannot be sent now, such as an unsaved draft: it is then off and says so.
    var unavailable: String? = nil

    @State private var sending: String?
    @State private var sentTo: String?

    var body: some View {
        let peers = store.peers
        Menu {
            if peers.status != .ready {
                Text(ProfileCard.status(peers.status, found: 0))
                Button("打开同事互传设置…", action: peers.openSettings)
            } else if peers.peers.isEmpty {
                Text("局域网里还没有找到同事")
            }
            let author = ReviewHeader(report ?? "")?.mergeRequestAuthor
            let authors = peers.peers.filter { $0.isPerson(author) }
            if authors.isEmpty {
                peerButtons(peers.peers)
            } else {
                Section("MR 提交人" + (author.map { " " + Self.name(of: $0) } ?? "")) { peerButtons(authors) }
                Section { peerButtons(peers.peers.filter { !$0.isPerson(author) }) }
            }
            if peers.status == .ready {
                Divider()
                Text("没看到对方？对方可能合上了电脑、退出了应用，或者关闭了接收")
            }
        } label: {
            if let sending {
                Label("正在发给 \(sending)…", systemImage: "paperplane")
            } else if let sentTo {
                Label("已发给 \(sentTo)", systemImage: "checkmark")
            } else {
                Label("发给同事", systemImage: "paperplane")
            }
        }
        .disabled(report == nil || sending != nil || unavailable != nil)
        .help(unavailable ?? "把报告直接发给局域网里装了 \(AppBrand.displayName) 的同事")
        .task(id: sentTo) {
            guard sentTo != nil else { return }
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            sentTo = nil
        }
    }

    /// 张三 from `张三（zhangsan）`.
    private static func name(of person: String) -> String {
        person.components(separatedBy: "（").first ?? person
    }

    private func peerButtons(_ list: [PeerEndpoint]) -> some View {
        ForEach(list) { peer in
            Button(peer.label(among: store.peers.peers)) { send(to: peer) }
        }
    }

    private func send(to peer: PeerEndpoint) {
        guard let report, sending == nil else { return }
        sending = peer.name
        sentTo = nil
        Task {
            do {
                try await store.peers.send(report: report, repository: repository, to: peer, reviewID: reviewID)
                sentTo = peer.name
            } catch {
                let alert = NSAlert()
                alert.messageText = "没能发给 \(peer.name)"
                alert.informativeText = "\(error.localizedDescription)\n\n可以先用「复制报告」发给对方。"
                alert.runModal()
            }
            sending = nil
        }
    }
}
