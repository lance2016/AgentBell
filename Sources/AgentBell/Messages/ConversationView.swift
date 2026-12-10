import AppKit
import BellCore
import BellUI
import PeerChat
import PeerTransport
import PeerWire
import SwiftUI
import UniformTypeIdentifiers

/// One conversation: who it is with and whether they can be reached, what was said, and
/// a field to write in. ↩ sends and ⇧↩ starts a new line, or the other way round with
/// ⌘↩ as Settings › 消息 says. Pictures come from the button,
/// from ⌘V or by dragging them in, and wait above the field until sent.
struct ConversationView: View {
    let chat: ChatCenter
    let stickers: StickerShelf
    let conversation: Conversation
    /// The colleague while they are on the network; nil, nothing can go.
    let peer: PeerEndpoint?
    @Binding var draft: String
    /// Back to the list, when the two take turns.
    let back: (() -> Void)?
    let delete: () -> Void
    /// Bumped when ⌘V holds a picture for this conversation.
    let pasteRequest: Int

    @FocusState private var writing: Bool
    /// Key while its window is in front: only then is a new message seen.
    @Environment(\.controlActiveState) private var activeState
    /// Pictures picked and not sent yet.
    @State private var pending: [PendingPicture] = []
    /// Other files picked and not sent yet.
    @State private var pendingFiles: [URL] = []
    /// Send them as they are, not made smaller; starts as Settings › 消息 says.
    @State private var original = ChatPrefs.sendsOriginalByDefault
    @AppStorage(ChatPrefs.sendKey) private var sendKey = ChatSendKey.default
    @State private var failure: String?
    @State private var choosingSticker = false
    /// The message the next text answers.
    @State private var replying: ChatMessage?
    @Environment(\.presentTaskOpenPanel) private var presentOpenPanel

    /// How many of the latest messages show at first, and how many more each time.
    static let page = 200
    @State private var shown = ConversationView.page

    /// Messages further apart than this get a line with the time between them.
    static let gap: TimeInterval = 5 * 60
    /// Past this many characters the count shows, before the limit stops the send.
    static let countFrom = ChatText.maxText - 200

    private var trimmed: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var tooLong: Bool { draft.count > ChatText.maxText }
    /// To a colleague away, it waits for them; only a conversation from before device ids
    /// needs them on the network.
    private var reachable: Bool { chat.canSend(in: conversation) }
    private var keyChanged: Bool { conversation.deviceID.map(chat.messenger.keyChanged) ?? false }
    private var canSend: Bool {
        reachable && (!trimmed.isEmpty || !pending.isEmpty || !pendingFiles.isEmpty) && !tooLong
    }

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
        .onChange(of: conversation.messages.count) { _, _ in markReadIfSeen() }
        .onChange(of: activeState) { _, _ in markReadIfSeen() }
        .onChange(of: pasteRequest) { _, _ in add(ChatPaste.images(.general)) }
        .onChange(of: choosingSticker) { _, open in if !open { writing = true } }
        .dropDestination(for: URL.self) { urls, _ in
            let dropped = ChatPaste.split(urls)
            add(dropped.images)
            addFiles(dropped.files)
            return !urls.isEmpty
        }
        .webLinksOnly()
    }

    /// A message arriving while the window is away stays unread, as its notification says.
    private func markReadIfSeen() {
        if activeState == .key && NSApp.isActive { chat.markRead(conversation.id) }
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
            PresenceAvatar(emoji: conversation.avatar, size: 28, online: peer != nil, presence: peer?.presence)
            VStack(alignment: .leading, spacing: 1) {
                Text(conversation.name)
                    .font(.rowTitle)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Text(keyChanged ? "对方的设备身份变了，收不到对方的消息"
                     : peer.map { PresenceAvatar.label($0.presence) } ?? "不在线，消息会等对方上线后送达")
                    .font(.rowMeta)
                    .foregroundStyle(keyChanged ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
            }
            Spacer(minLength: 8)
            Button(action: poke) {
                Image(systemName: "hand.point.up.left")
                    .font(.system(size: 14))
                    .frame(width: BellLayout.controlHeight, height: BellLayout.controlHeight)
            }
            .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
            .disabled(peer == nil)
            .accessibilityLabel("戳一戳")
            .help(peer == nil ? "对方在线时才能戳" : "戳一戳 \(conversation.name)，对方的桌面角色会动一下")
            if !conversation.messages.isEmpty || keyChanged {
                Menu {
                    ConversationMenu(chat: chat, conversation: conversation, delete: delete)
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
                        Text(reachable ? "还没有聊过，写点什么吧" : "还没有聊过")
                            .font(.rowDetail)
                            .foregroundStyle(.secondary)
                            .padding(.top, 40)
                    }
                    if conversation.messages.count > shown {
                        Button("显示更早的消息（还有 \(conversation.messages.count - shown) 条）") { shown += Self.page }
                            .buttonStyle(.link)
                            .font(.rowDetail)
                            .padding(.bottom, 8)
                    }
                    ForEach(Array(conversation.messages.enumerated().suffix(shown)), id: \.element.id) { index, message in
                        if let divider = divider(before: index) {
                            Text(divider)
                                .font(.rowTime)
                                .foregroundStyle(.tertiary)
                                .padding(.top, index == 0 ? 0 : 12)
                                .padding(.bottom, 4)
                        }
                        MessageBubble(message: message, chat: chat, stickers: stickers, colleague: conversation.name,
                                      canRetry: reachable,
                                      folded: message.direction == .incoming && !conversation.trusted,
                                      reveal: { chat.showImages(in: conversation.id) },
                                      retry: { chat.retry(message.id, in: conversation.id) },
                                      reply: reachable ? { reply(to: message) } : nil,
                                      revoke: { revoke(message) },
                                      delete: { chat.deleteMessage(message.id, in: conversation.id) })
                            .id(message.id)
                        if message.id == lastSeen {
                            Text("已读")
                                .font(.rowTime)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .trailing)
                        }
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

    /// The user's last message the colleague read, shown only while nothing of theirs
    /// came after it.
    private var lastSeen: String? {
        guard let seen = conversation.lastSeen, conversation.messages.last(where: { $0.direction == .outgoing })?.id == seen.id
        else { return nil }
        return seen.id
    }

    private func divider(before index: Int) -> String? {
        let message = conversation.messages[index]
        guard index > 0 else { return ChatTime.divider(message.at) }
        let previous = conversation.messages[index - 1]
        return message.at.timeIntervalSince(previous.at) > Self.gap ? ChatTime.divider(message.at) : nil
    }

    // MARK: - Composer

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let replying { replyStrip(replying) }
            if !pending.isEmpty { tray }
            if !pendingFiles.isEmpty { fileTray }
            HStack(alignment: .bottom, spacing: 8) {
                Button(action: pickPictures) {
                    Image(systemName: "photo")
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(BellButtonStyle(radius: 16))
                .disabled(pending.count >= ChatPaste.maxAtOnce)
                .accessibilityLabel("添加图片")
                .help("添加图片，也可以直接拖进来或按 ⌘V 粘贴")
                Button(action: pickFiles) {
                    Image(systemName: "paperclip")
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(BellButtonStyle(radius: 16))
                .disabled(pendingFiles.count >= ChatPaste.maxAtOnce)
                .accessibilityLabel("添加文件")
                .help("发送文件，也可以直接拖进来；单个最多 \(ByteCountFormatter.string(fromByteCount: Int64(ChatFiles.maxBytes), countStyle: .file))")
                Button { choosingSticker = true } label: {
                    Image(systemName: "face.smiling")
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(BellButtonStyle(radius: 16))
                .accessibilityLabel("表情")
                .help("表情")
                .popover(isPresented: $choosingSticker, arrowEdge: .top) {
                    ExpressionPicker(shelf: stickers, chat: chat, insert: { draft += $0 }) { sticker in
                        choosingSticker = false
                        guard reachable else {
                            failure = "\(conversation.name) 现在不在局域网里，上线后才能发"
                            return
                        }
                        failure = nil
                        chat.send(sticker: sticker, in: conversation)
                    }
                }
                TextField(!reachable ? "对方上线后才能发" : peer == nil ? "发给 \(conversation.name)，对方上线后送达"
                              : "发给 \(conversation.name)", text: $draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.body)
                    .lineLimit(1...6)
                    .focused($writing)
                    .onKeyPress(keys: [.return], phases: .down) { press in handleReturn(press.modifiers) }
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
                .help(reachable ? sendKey.sendHelp : "\(conversation.name) 现在不在局域网里")
            }
            if let failure {
                InlineError(failure).padding(.leading, 72)
            } else if draft.count > Self.countFrom {
                Text("\(draft.count) / \(ChatText.maxText)")
                    .font(.rowTime)
                    .foregroundStyle(tooLong ? Color.bellRed : .secondary)
                    .padding(.leading, 84)
            }
        }
        .padding(.horizontal, BellLayout.inset)
        .padding(.top, 8)
        .padding(.bottom, 12)
        .overlay(alignment: .top) { CardDivider() }
    }

    /// The pictures waiting to go, each with a way to take it back, and whether they go
    /// as they are.
    private var tray: some View {
        HStack(alignment: .center, spacing: 8) {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(pending) { picture in
                        Image(nsImage: picture.preview)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 56, height: 56)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(alignment: .topTrailing) {
                                Button { pending.removeAll { $0.id == picture.id } } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .symbolRenderingMode(.palette)
                                        .foregroundStyle(.white, .black.opacity(0.55))
                                        .font(.system(size: 16))
                                }
                                .buttonStyle(.plain)
                                .offset(x: 4, y: -4)
                                .accessibilityLabel("不发这张")
                            }
                            .padding(.top, 4)
                    }
                }
                .padding(.trailing, 4)
            }
            .scrollIndicators(.never)
            Toggle("原图", isOn: $original)
                .toggleStyle(.checkbox)
                .font(.rowDetail)
                .fixedSize()
                .help("勾选后按原样发，不缩小；位置等信息照样去掉")
        }
        .padding(.leading, 72)
    }

    /// The files waiting to go, by name, each with a way to take it back.
    private var fileTray: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(pendingFiles, id: \.self) { url in
                    HStack(spacing: 6) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                            .resizable()
                            .frame(width: 18, height: 18)
                            .accessibilityHidden(true)
                        Text(url.lastPathComponent)
                            .font(.rowDetail)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: 180, alignment: .leading)
                        Button { pendingFiles.removeAll { $0 == url } } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("不发 \(url.lastPathComponent)")
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(BellLayout.insetFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
        }
        .scrollIndicators(.never)
        .padding(.leading, 72)
    }

    /// Which message the next text answers, with a way to drop it.
    private func replyStrip(_ message: ChatMessage) -> some View {
        HStack(spacing: 8) {
            Rectangle()
                .fill(Color.bellAccent)
                .frame(width: 2, height: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("回复\(message.direction == .outgoing ? "自己" : " " + conversation.name)")
                    .font(.rowMeta)
                    .foregroundStyle(.secondary)
                Text(message.content.preview)
                    .font(.rowDetail)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Button { replying = nil } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(BellButtonStyle(radius: 12))
            .accessibilityLabel("不回复这条")
            .help("不回复这条")
        }
        .padding(.leading, 72)
    }

    private func reply(to message: ChatMessage) {
        replying = message
        writing = true
    }

    private func poke() {
        failure = nil
        Task {
            do {
                try await chat.interact(ChatInteraction.poke, fallback: "戳了戳你", in: conversation)
            } catch {
                failure = "没能戳到：\(error.localizedDescription)"
            }
        }
    }

    /// Takes it back; why it could not be shows under the field.
    private func revoke(_ message: ChatMessage) {
        failure = nil
        if replying?.id == message.id { replying = nil }
        Task {
            do {
                try await chat.revoke(message.id, in: conversation.id)
            } catch {
                failure = "没能撤回：\(error.localizedDescription)"
            }
        }
    }

    private func pickPictures() {
        let picker = NSOpenPanel()
        picker.title = "选择图片"
        picker.prompt = "添加"
        picker.allowedContentTypes = [.image]
        picker.allowsMultipleSelection = true
        presentOpenPanel(picker) { urls in add(ChatPaste.images(urls)) }
    }

    private func pickFiles() {
        let picker = NSOpenPanel()
        picker.title = "选择文件"
        picker.prompt = "添加"
        picker.canChooseDirectories = false
        picker.allowsMultipleSelection = true
        presentOpenPanel(picker) { urls in addFiles(urls) }
    }

    private func addFiles(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        failure = nil
        let room = ChatPaste.maxAtOnce - pendingFiles.count
        pendingFiles += urls.filter { !pendingFiles.contains($0) }.prefix(max(room, 0))
        if urls.count > room { failure = "一次最多发 \(ChatPaste.maxAtOnce) 个文件" }
        writing = true
    }

    private func add(_ pictures: [Data]) {
        guard !pictures.isEmpty else { return }
        failure = nil
        let room = ChatPaste.maxAtOnce - pending.count
        pending += pictures.prefix(max(room, 0)).compactMap(PendingPicture.init)
        if pictures.count > room { failure = "一次最多发 \(ChatPaste.maxAtOnce) 张" }
        writing = true
    }

    /// Return in the field sends or starts a line, as Settings › 消息 says. While an input
    /// method is composing, Return picks its candidate and is left alone.
    private func handleReturn(_ modifiers: EventModifiers) -> KeyPress.Result {
        let editor = NSApp.keyWindow?.firstResponder as? NSTextView
        guard editor?.hasMarkedText() != true, let action = sendKey.action(for: modifiers) else { return .ignored }
        switch action {
        case .send: send()
        // At the cursor, which the binding alone cannot reach.
        case .newline: editor?.insertNewlineIgnoringFieldEditor(nil)
        }
        return .handled
    }

    private func send() {
        guard canSend else { return }
        let conversation = conversation
        failure = nil
        let pictures = pending
        let files = pendingFiles
        let keepOriginal = original
        pending = []
        pendingFiles = []
        original = ChatPrefs.sendsOriginalByDefault
        if !trimmed.isEmpty {
            chat.send(text: draft, in: conversation, replyingTo: replying)
            draft = ""
        }
        replying = nil
        guard !pictures.isEmpty || !files.isEmpty else { return }
        Task {
            for picture in pictures {
                do {
                    try await chat.send(image: picture.data, original: keepOriginal, in: conversation)
                } catch {
                    failure = "有图片没发出去：\(error.localizedDescription)"
                }
            }
            for file in files {
                do {
                    try await chat.send(file: file, in: conversation)
                } catch {
                    failure = "\(file.lastPathComponent) 没发出去：\(error.localizedDescription)"
                }
            }
        }
    }
}

/// A picture picked to send, with a small copy to show above the field.
struct PendingPicture: Identifiable {
    let id = UUID()
    let data: Data
    let preview: NSImage

    init?(_ data: Data) {
        guard let image = NSImage(data: data) else { return nil }
        self.data = data
        preview = image
    }
}

/// One message: its words on a bubble, the user's own on the right in the accent's
/// tint, a colleague's on the left on the card surface.
struct MessageBubble: View {
    let message: ChatMessage
    let chat: ChatCenter
    let stickers: StickerShelf
    /// Whom the conversation is with, for a line about what they did.
    let colleague: String
    let canRetry: Bool
    /// A colleague's picture that waits until the user asks to see it.
    let folded: Bool
    let reveal: () -> Void
    let retry: () -> Void
    /// Nil while nothing can be sent.
    let reply: (() -> Void)?
    let revoke: () -> Void
    let delete: () -> Void

    @Environment(\.presentToolSavePanel) private var presentSavePanel

    static let maxWidth: CGFloat = 480

    private var outgoing: Bool { message.direction == .outgoing }
    private var attachment: PeerAttachment? { message.content.attachment }

    /// A line in the middle for what is not a bubble: a gesture, or a message taken back.
    private var line: String? {
        switch message.content.kind {
        case .revoked: return outgoing ? "你撤回了一条消息" : "\(colleague) 撤回了一条消息"
        case .interaction:
            if message.content.action == ChatInteraction.poke {
                return outgoing ? "你戳了戳 \(colleague)" : "\(colleague) 戳了戳你"
            }
            return outgoing ? "你向 \(colleague) 发了一个互动" : "\(colleague) \(message.content.text ?? "")"
        default: return nil
        }
    }

    var body: some View {
        if let line {
            Text(line)
                .font(.rowTime)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
                .contextMenu { Button("删除", role: .destructive, action: delete) }
        } else {
            bubble
        }
    }

    private var bubble: some View {
        HStack(spacing: 0) {
            if outgoing { Spacer(minLength: 48) }
            // The status sits right beside the bubble, the pair capped as one.
            HStack(alignment: .center, spacing: 8) {
                if outgoing { status }
                if let attachment, message.content.kind == .file {
                    ChatFileCard(name: message.content.fileName ?? "文件", attachment: attachment,
                                 kept: chat.file(for: attachment) != nil) { saveFile(attachment) }
                } else if let attachment {
                    ChatPicture(attachment: attachment, file: chat.file(for: attachment), folded: folded, reveal: reveal)
                } else if message.content.replyTo == nil, ChatEmoji.isBig(message.content.text ?? "") {
                    Text(message.content.text ?? "")
                        .font(.system(size: 44))
                        .fixedSize()
                } else {
                    textBubble
                }
            }
            .frame(maxWidth: Self.maxWidth, alignment: outgoing ? .trailing : .leading)
            if !outgoing { Spacer(minLength: 48) }
        }
        .contextMenu {
            if let attachment, message.content.kind == .file {
                Button("存储为…") { saveFile(attachment) }
            } else if let attachment {
                if !folded {
                    Button("拷贝图片") { ChatPictureFile.copyToPasteboard(attachment, at: chat.file(for: attachment)) }
                    Button("存储为…") { save(attachment) }
                    if stickers.contains(attachment.sha256) {
                        Button("已在表情里") {}.disabled(true)
                    } else {
                        Button("添加到表情") { addSticker(attachment) }
                    }
                }
            } else {
                Button("拷贝") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(message.content.text ?? "", forType: .string)
                }
            }
            if message.delivery == .failed && canRetry {
                Button("重新发送", action: retry)
            }
            if let reply {
                Button("回复", action: reply)
            }
            if message.canRevoke() {
                Button("撤回", action: revoke)
            }
            Divider()
            Button("删除", role: .destructive, action: delete)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel((outgoing ? "我：" : "") + (message.content.text ?? message.content.preview))
        .accessibilityValue(message.delivery == .failed ? "没有送达" : message.delivery == .sending ? "正在发送"
                            : message.delivery == .queued ? "等对方上线后送达" : "")
    }

    private var textBubble: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let quote = message.content.replyTo {
                HStack(spacing: 6) {
                    Rectangle()
                        .fill(Color.secondary.opacity(0.5))
                        .frame(width: 2)
                        .accessibilityHidden(true)
                    Text(quote.preview)
                        .font(.rowDetail)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel("回复：\(quote.preview)")
            }
            // Not selectable: a selectable text takes the right click for the system's
            // menu, and 撤回 and 回复 would hide behind it. 拷贝 takes the whole text.
            Text(Self.attributed(message.content.text ?? ""))
                .font(.body)
                .fixedSize(horizontal: false, vertical: true)
        }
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

    private func addSticker(_ attachment: PeerAttachment) {
        Task {
            do {
                try await stickers.add(attachment)
            } catch {
                let alert = NSAlert()
                alert.messageText = "没能添加到表情"
                alert.informativeText = error.localizedDescription
                alert.runModal()
            }
        }
    }

    /// Saved where the user picks, marked as downloaded so the system checks it before
    /// it runs.
    private func saveFile(_ attachment: PeerAttachment) {
        guard let file = chat.file(for: attachment) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = message.content.fileName ?? "文件"
        presentSavePanel(panel) { url in
            do {
                try ChatFiles.export(file, to: url, from: AppBrand.displayName)
            } catch {
                let alert = NSAlert()
                alert.messageText = "没能存储文件"
                alert.informativeText = error.localizedDescription
                alert.runModal()
            }
        }
    }

    private func save(_ attachment: PeerAttachment) {
        guard let file = chat.file(for: attachment) else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "图片." + ChatImages.fileExtension(attachment.mime)
        presentSavePanel(panel) { url in
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.copyItem(at: file, to: url)
        }
    }

    @ViewBuilder private var status: some View {
        switch message.delivery {
        case .sending:
            if let share = chat.progress[message.id] {
                ProgressView(value: share).progressViewStyle(.circular).controlSize(.mini).accessibilityHidden(true)
            } else {
                ProgressView().controlSize(.mini).accessibilityHidden(true)
            }
        case .failed:
            Button(action: retry) {
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Color.bellRed)
            }
            .buttonStyle(.plain)
            .disabled(!canRetry)
            .help("没有送达：\(message.failure ?? "")" + (canRetry ? "。点一下重新发送" : ""))
            .accessibilityLabel("重新发送")
        case .queued:
            Image(systemName: "clock")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .help("对方不在线，上线后自动送达")
                .accessibilityHidden(true)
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

/// What can be done with a whole conversation, the same in the list and in its header.
struct ConversationMenu: View {
    let chat: ChatCenter
    let conversation: Conversation
    let delete: () -> Void

    var body: some View {
        if let deviceID = conversation.deviceID, chat.messenger.keyChanged(deviceID) {
            // Only after checking with the colleague: someone else may have taken their id first.
            Button("重新信任这台设备") { chat.messenger.trustAgain(deviceID) }
                .help("先当面或在飞书上确认对方重装或换了电脑；之后收下对方现在广播的身份")
            Divider()
        }
        Button(conversation.pinned ? "取消置顶" : "置顶") { chat.setPinned(conversation.id, !conversation.pinned) }
        Button(conversation.muted ? "取消免打扰" : "消息免打扰") { chat.setMuted(conversation.id, !conversation.muted) }
        Divider()
        Button("删除聊天记录…", role: .destructive, action: delete)
    }
}

/// A file in a conversation: its icon, name and size. A click saves it.
struct ChatFileCard: View {
    let name: String
    let attachment: PeerAttachment
    /// Its bytes are on this Mac.
    let kept: Bool
    let save: () -> Void

    var body: some View {
        Button(action: save) {
            HStack(spacing: 10) {
                Image(nsImage: NSWorkspace.shared.icon(for: UTType(filenameExtension: (name as NSString).pathExtension) ?? .data))
                    .resizable()
                    .frame(width: 32, height: 32)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name)
                        .font(.rowTitle)
                        .lineLimit(2)
                        .truncationMode(.middle)
                    Text(ByteCountFormatter.string(fromByteCount: Int64(attachment.size), countStyle: .file))
                        .font(.rowMeta)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: 280, alignment: .leading)
            .background(BellLayout.cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(BellLayout.hairline.opacity(0.6), lineWidth: 0.5))
        }
        .buttonStyle(.plain)
        .disabled(!kept)
        .help(kept ? "存储为…" : "文件已经不在这台 Mac 上")
        .accessibilityLabel("文件 \(name)")
    }
}
