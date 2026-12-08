import AppKit
import BellCore
import PeerChat
import PeerTransport
import SwiftUI

/// One conversation: who it is with and whether they can be reached, what was said, and
/// a field to write in. ↩ sends, ⌥↩ starts a new line.
struct ConversationView: View {
    let chat: ChatCenter
    let conversation: Conversation
    /// The colleague while they are on the network; nil, nothing can go.
    let peer: PeerEndpoint?
    @Binding var draft: String
    /// Back to the list, when the two take turns.
    let back: (() -> Void)?
    let delete: () -> Void

    @FocusState private var writing: Bool

    /// Messages further apart than this get a line with the time between them.
    static let gap: TimeInterval = 5 * 60
    /// Past this many characters the count shows, before the limit stops the send.
    static let countFrom = ChatText.maxText - 200

    private var trimmed: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var tooLong: Bool { draft.count > ChatText.maxText }
    private var canSend: Bool { peer != nil && !trimmed.isEmpty && !tooLong }

    var body: some View {
        VStack(spacing: 0) {
            header
            CardDivider()
            thread
            composer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            chat.markRead(conversation.id)
            writing = true
        }
        .onChange(of: conversation.messages.count) { _, _ in chat.markRead(conversation.id) }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 10) {
            if let back {
                Button(action: back) {
                    Image(systemName: "chevron.backward")
                        .frame(width: BellLayout.controlHeight, height: BellLayout.controlHeight)
                }
                .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
                .accessibilityLabel("返回同事列表")
                .help("返回同事列表（Esc）")
            }
            PresenceAvatar(emoji: conversation.avatar, size: 28, online: peer != nil)
            VStack(alignment: .leading, spacing: 1) {
                Text(conversation.name)
                    .font(.rowTitle)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Text(peer == nil ? "不在局域网里" : "在线")
                    .font(.rowMeta)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if !conversation.messages.isEmpty {
                Menu {
                    Button("删除聊天记录…", role: .destructive, action: delete)
                } label: {
                    Label("更多", systemImage: "ellipsis")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .labelStyle(.iconOnly)
                .fixedSize()
                .help("更多")
            }
        }
        .padding(.horizontal, BellLayout.inset)
        .frame(height: 52)
    }

    // MARK: - Thread

    private var thread: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 4) {
                    if conversation.messages.isEmpty {
                        Text(peer == nil ? "还没有聊过" : "还没有聊过，写点什么吧")
                            .font(.rowDetail)
                            .foregroundStyle(.secondary)
                            .padding(.top, 40)
                    }
                    ForEach(Array(conversation.messages.enumerated()), id: \.element.id) { index, message in
                        if let divider = divider(before: index) {
                            Text(divider)
                                .font(.rowTime)
                                .foregroundStyle(.tertiary)
                                .padding(.top, index == 0 ? 0 : 12)
                                .padding(.bottom, 4)
                        }
                        MessageBubble(message: message, canRetry: peer != nil,
                                      retry: { chat.retry(message.id, in: conversation.id) },
                                      delete: { chat.deleteMessage(message.id, in: conversation.id) })
                            .id(message.id)
                    }
                }
                .padding(.horizontal, BellLayout.inset)
                .padding(.vertical, 12)
            }
            .defaultScrollAnchor(.bottom)
            .onChange(of: conversation.messages.last?.id) { _, last in
                guard let last else { return }
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(last, anchor: .bottom) }
            }
        }
    }

    private func divider(before index: Int) -> String? {
        let message = conversation.messages[index]
        guard index > 0 else { return ChatTime.divider(message.at) }
        let previous = conversation.messages[index - 1]
        return message.at.timeIntervalSince(previous.at) > Self.gap ? ChatTime.divider(message.at) : nil
    }

    // MARK: - Composer

    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .bottom, spacing: 8) {
                TextField(peer == nil ? "对方上线后才能发" : "发给 \(conversation.name)", text: $draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.body)
                    .lineLimit(1...6)
                    .focused($writing)
                    .onSubmit(send)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(BellLayout.insetFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(writing ? BellLayout.focusRing : BellLayout.hairline, lineWidth: 1))
                    .accessibilityLabel("消息内容")
                Button(action: send) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(canSend ? Color.white : Color.secondary)
                        .frame(width: 32, height: 32)
                        .background(canSend ? Color.bellAccent : BellLayout.controlFill, in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .accessibilityLabel("发送")
                .help(peer == nil ? "\(conversation.name) 现在不在局域网里" : "发送（↩）")
            }
            if draft.count > Self.countFrom {
                Text("\(draft.count) / \(ChatText.maxText)")
                    .font(.rowTime)
                    .foregroundStyle(tooLong ? Color.bellRed : .secondary)
                    .padding(.leading, 12)
            }
        }
        .padding(.horizontal, BellLayout.inset)
        .padding(.top, 8)
        .padding(.bottom, 12)
        .overlay(alignment: .top) { CardDivider() }
    }

    private func send() {
        guard canSend, let peer else { return }
        chat.send(text: draft, to: peer)
        draft = ""
    }
}

/// One message: its words on a bubble, the user's own on the right in the accent's
/// tint, a colleague's on the left on the card surface.
struct MessageBubble: View {
    let message: ChatMessage
    let canRetry: Bool
    let retry: () -> Void
    let delete: () -> Void

    static let maxWidth: CGFloat = 480

    private var outgoing: Bool { message.direction == .outgoing }

    var body: some View {
        HStack(spacing: 0) {
            if outgoing { Spacer(minLength: 48) }
            // The status sits right beside the bubble, the pair capped as one.
            HStack(alignment: .center, spacing: 8) {
                if outgoing { status }
                Text(Self.attributed(message.content.text ?? ""))
                    .font(.body)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(outgoing ? BellLayout.selectionFill : BellLayout.cardFill,
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay {
                        if !outgoing {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(BellLayout.hairline.opacity(0.6), lineWidth: 0.5)
                        }
                    }
            }
            .frame(maxWidth: Self.maxWidth, alignment: outgoing ? .trailing : .leading)
            if !outgoing { Spacer(minLength: 48) }
        }
        .contextMenu {
            Button("拷贝") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(message.content.text ?? "", forType: .string)
            }
            if message.delivery == .failed && canRetry {
                Button("重新发送", action: retry)
            }
            Divider()
            Button("删除", role: .destructive, action: delete)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel((outgoing ? "我：" : "") + (message.content.text ?? ""))
        .accessibilityValue(message.delivery == .failed ? "没有送达" : message.delivery == .sending ? "正在发送" : "")
    }

    @ViewBuilder private var status: some View {
        switch message.delivery {
        case .sending:
            ProgressView().controlSize(.mini).accessibilityHidden(true)
        case .failed:
            Button(action: retry) {
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Color.bellRed)
            }
            .buttonStyle(.plain)
            .disabled(!canRetry)
            .help("没有送达：\(message.failure ?? "")" + (canRetry ? "。点一下重新发送" : ""))
            .accessibilityLabel("重新发送")
        case .sent, .received:
            EmptyView()
        }
    }

    /// Links and inline Markdown work; line breaks stay as typed.
    static func attributed(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }
}
