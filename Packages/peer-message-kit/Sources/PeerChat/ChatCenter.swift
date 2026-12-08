import Foundation
import Observation
import PeerRuntime
import PeerTransport
import PeerWire

/// Chat with colleagues on the messenger: one conversation per colleague, what was sent
/// and what came, kept on disk until deleted.
@MainActor
@Observable
public final class ChatCenter {
    /// Latest activity first.
    public private(set) var conversations: [Conversation] = []

    /// How far each picture on its way has got, 0 to 1, by message id.
    public private(set) var progress: [String: Double] = [:]

    @ObservationIgnored public let messenger: Messenger
    /// A message arrived and was kept.
    @ObservationIgnored public var onReceive: ((Conversation, ChatMessage) -> Void)?
    /// Something went wrong that the app may want to log.
    @ObservationIgnored public var log: (String) -> Void = { _ in }
    /// Attachments kept for other reasons, such as stickers, so tidying leaves them.
    @ObservationIgnored public var otherAttachmentsInUse: () -> Set<String> = { [] }

    @ObservationIgnored private let store: ConversationStore

    /// Registers the chat kinds on `messenger`, so make it before the messenger starts.
    public init(messenger: Messenger, root: URL) {
        self.messenger = messenger
        store = ConversationStore(root: root)
        messenger.register(ChatText.self) { [weak self] incoming in
            let content = ChatContent.text(incoming.payload.text)
            try await Self.deliver(to: self) { try $0.receive(incoming.header, content) }
        }
        messenger.register(ChatMedia.self, maxAttachments: 1) { [weak self] incoming in
            guard let attachment = incoming.attachments.first,
                  let kind = ChatContent.Kind(rawValue: attachment.role), kind != .text,
                  let file = incoming.file(for: attachment) else { throw PeerError.invalid }
            do {
                try ChatImages.check(file, as: attachment)
            } catch {
                throw PeerError.refused("图片没有通过检查：\(error.localizedDescription)", code: .invalid)
            }
            let content = kind == .sticker ? ChatContent.sticker(attachment) : .image(attachment)
            try await Self.deliver(to: self) { try $0.receive(incoming.header, content) }
        }
    }

    /// Reads what was kept. A message still going out when the app quit did not get
    /// through: it says so, and can be sent again.
    public func load() {
        conversations = Self.ordered(store.load().map { conversation in
            guard conversation.messages.contains(where: { $0.delivery == .sending }) else { return conversation }
            var settled = conversation
            settled.messages = conversation.messages.map { message in
                guard message.delivery == .sending else { return message }
                var interrupted = message
                interrupted.delivery = .failed
                interrupted.failure = "发送被中断"
                return interrupted
            }
            try? store.save(settled)
            return settled
        })
    }

    public var unreadCount: Int { conversations.reduce(0) { $0 + $1.unreadCount } }

    public func conversation(_ id: String) -> Conversation? { conversations.first { $0.id == id } }

    /// The conversation with `peer`: by their device, else one from before device ids under
    /// their name and avatar, else a new empty one that is kept once a message goes.
    public func conversation(with peer: PeerEndpoint) -> Conversation {
        let id = Conversation.id(senderID: peer.deviceID, sender: peer.name, avatar: peer.avatar)
        let legacy = Conversation.id(senderID: nil, sender: peer.name, avatar: peer.avatar)
        return conversation(id) ?? conversation(legacy) ?? Conversation(id: id, name: peer.name, avatar: peer.avatar)
    }

    /// A conversation from before device ids, moved under the device now known, so one
    /// colleague has one conversation.
    private func settleLegacy(deviceID: String?, name: String, avatar: String?) {
        guard let deviceID else { return }
        let id = Conversation.id(senderID: deviceID, sender: name, avatar: avatar)
        let legacy = Conversation.id(senderID: nil, sender: name, avatar: avatar)
        guard id != legacy, conversation(id) == nil, let old = conversation(legacy) else { return }
        let moved = Conversation(id: id, name: old.name, avatar: old.avatar, messages: old.messages,
                                 showsImages: old.showsImages)
        do {
            try store.save(moved)
            try store.delete(legacy)
        } catch {
            log("moving a conversation to its device failed: \(error.localizedDescription)")
            return
        }
        conversations = Self.ordered(conversations.filter { $0.id != legacy } + [moved])
    }

    /// The colleague behind a conversation while they are on the network.
    public func peer(for conversation: Conversation) -> PeerEndpoint? {
        messenger.peers.first {
            Conversation.id(senderID: $0.deviceID, sender: $0.name, avatar: $0.avatar) == conversation.id
        } ?? messenger.peers.first {
            Conversation.id(senderID: nil, sender: $0.name, avatar: $0.avatar) == conversation.id
        }
    }

    // MARK: - Sending

    /// Puts the text in the conversation at once, then sends it; the message says how
    /// that went.
    public func send(text: String, to peer: PeerEndpoint) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        send(.text(trimmed), to: peer)
    }

    /// Keeps a picture and sends it: made smaller when large unless `original`, its
    /// metadata dropped. Throws, before anything goes, when it is not a picture or too large.
    public func send(image data: Data, original: Bool = false, to peer: PeerEndpoint) async throws {
        let prepared = try await Task.detached(priority: .userInitiated) {
            try ChatImages.prepare(data, original: original)
        }.value
        send(.image(try keep(prepared, role: .image)), to: peer)
    }

    /// Sends a sticker from the shelf; its file is already kept.
    public func send(sticker: Sticker, to peer: PeerEndpoint) {
        send(.sticker(sticker.attachment), to: peer)
    }

    /// Keeps a prepared picture among the attachments and describes it.
    public func keep(_ prepared: ChatImages.Prepared, role: ChatContent.Kind) throws -> PeerAttachment {
        let sha256 = try messenger.blobs.put(prepared.data)
        return PeerAttachment(sha256: sha256, size: prepared.data.count, mime: prepared.mime, role: role.rawValue,
                              width: prepared.width, height: prepared.height)
    }

    /// Where an attachment's file is, while it is kept.
    public func file(for attachment: PeerAttachment) -> URL? { messenger.blobs.url(for: attachment.sha256) }

    /// Sends again a message that did not get through, under the same id.
    public func retry(_ messageID: String, in conversationID: String) {
        guard let conversation = conversation(conversationID), let peer = peer(for: conversation),
              let message = conversation.messages.first(where: { $0.id == messageID }),
              message.direction == .outgoing, message.delivery == .failed else { return }
        update(messageID, in: conversationID) {
            $0.delivery = .sending
            $0.failure = nil
        }
        transmit(message, to: peer, conversationID: conversationID)
    }

    func send(_ content: ChatContent, to peer: PeerEndpoint) {
        settleLegacy(deviceID: peer.deviceID, name: peer.name, avatar: peer.avatar)
        var conversation = conversation(with: peer)
        conversation.name = peer.name
        conversation.avatar = peer.avatar
        let message = ChatMessage(direction: .outgoing, content: content, delivery: .sending, read: true)
        conversation.messages.append(message)
        put(conversation)
        transmit(message, to: peer, conversationID: conversation.id)
    }

    private func transmit(_ message: ChatMessage, to peer: PeerEndpoint, conversationID: String) {
        let messenger = messenger
        Task {
            do {
                switch message.content.kind {
                case .text:
                    try await messenger.send(ChatText(text: message.content.text ?? ""), to: peer, id: message.id)
                case .image, .sticker:
                    guard let attachment = message.content.attachment else { throw PeerError.invalid }
                    try await messenger.send(ChatMedia(), to: peer, attachments: [attachment], id: message.id) {
                        [weak self] sent, total in
                        let share = total > 0 ? Double(sent) / Double(total) : 0
                        Task { @MainActor in self?.progress[message.id] = share }
                    }
                }
                progress[message.id] = nil
                update(message.id, in: conversationID) {
                    $0.delivery = .sent
                    $0.failure = nil
                }
            } catch {
                progress[message.id] = nil
                log("chat send failed: \(error.localizedDescription)")
                update(message.id, in: conversationID) {
                    $0.delivery = .failed
                    $0.failure = error.localizedDescription
                }
            }
        }
    }

    // MARK: - Receiving

    /// Hops to the chat on the main actor; gone, it says the app is quitting.
    static func deliver(to center: ChatCenter?, _ body: @MainActor @Sendable (ChatCenter) throws -> Void) async throws {
        try await MainActor.run {
            guard let center else { throw PeerError.refused("对方正在退出", code: .unavailable) }
            try body(center)
        }
    }

    /// Keeps it in its sender's conversation; the same message twice is kept once.
    /// `notify` off keeps it quiet, as for texts moved in from an older inbox.
    func receive(_ header: PeerHeader, _ content: ChatContent, at date: Date = Date(), read: Bool = false,
                 notify: Bool = true) throws {
        settleLegacy(deviceID: header.senderID, name: header.sender, avatar: header.avatar)
        let id = Conversation.id(senderID: header.senderID, sender: header.sender, avatar: header.avatar)
        var conversation = conversation(id) ?? Conversation(id: id, name: header.sender, avatar: header.avatar)
        guard !conversation.messages.contains(where: { $0.id == header.id }) else { return }
        conversation.name = header.sender
        conversation.avatar = header.avatar
        let message = ChatMessage(id: header.id, direction: .incoming, content: content, at: date,
                                  delivery: .received, read: read)
        conversation.messages.append(message)
        do {
            try store.save(conversation)
        } catch {
            log("saving a conversation failed: \(error.localizedDescription)")
            throw PeerError.refused("对方的电脑没能保存这条消息", code: .notSaved)
        }
        replace(conversation)
        if !read && notify { onReceive?(conversation, message) }
    }

    /// A text that arrived before chat had its own place, such as in an older inbox. It
    /// keeps its read state and does not ring again.
    public func adopt(_ header: PeerHeader, text: String, receivedAt: Date, read: Bool) throws {
        try receive(header, .text(text), at: receivedAt, read: read, notify: false)
    }

    // MARK: - Reading and tidying

    public func markRead(_ conversationID: String) {
        guard var conversation = conversation(conversationID), conversation.unreadCount > 0 else { return }
        conversation.messages = conversation.messages.map { message in
            var read = message
            read.read = true
            return read
        }
        put(conversation)
    }

    /// Pictures from this colleague show without asking from now on.
    public func showImages(in conversationID: String) {
        guard var conversation = conversation(conversationID), !conversation.showsImages else { return }
        conversation.showsImages = true
        put(conversation)
    }

    public func delete(_ conversationID: String) {
        do {
            try store.delete(conversationID)
        } catch {
            log("deleting a conversation failed: \(error.localizedDescription)")
            return
        }
        conversations.removeAll { $0.id == conversationID }
        tidyAttachments()
    }

    /// Drops attachments nothing shows any more.
    public func tidyAttachments() {
        let keeping = attachmentsInUse.union(otherAttachmentsInUse())
        let blobs = messenger.blobs
        Task.detached(priority: .utility) { blobs.collect(keeping: keeping) }
    }

    public func deleteMessage(_ messageID: String, in conversationID: String) {
        guard var conversation = conversation(conversationID) else { return }
        let attachment = conversation.messages.first { $0.id == messageID }?.content.attachment
        conversation.messages.removeAll { $0.id == messageID }
        put(conversation)
        if attachment != nil { tidyAttachments() }
    }

    /// The digests of every attachment a conversation still shows.
    public var attachmentsInUse: Set<String> {
        Set(conversations.flatMap { $0.messages.compactMap(\.content.attachment?.sha256) })
    }

    // MARK: - Keeping

    private func update(_ messageID: String, in conversationID: String, _ change: (inout ChatMessage) -> Void) {
        guard var conversation = conversation(conversationID),
              let index = conversation.messages.firstIndex(where: { $0.id == messageID }) else { return }
        change(&conversation.messages[index])
        put(conversation)
    }

    /// Saves it and shows it; a save that fails is logged, and the list still shows it.
    private func put(_ conversation: Conversation) {
        do {
            try store.save(conversation)
        } catch {
            log("saving a conversation failed: \(error.localizedDescription)")
        }
        replace(conversation)
    }

    private func replace(_ conversation: Conversation) {
        conversations = Self.ordered(conversations.filter { $0.id != conversation.id } + [conversation])
    }

    static func ordered(_ conversations: [Conversation]) -> [Conversation] {
        conversations.sorted { $0.lastActivity > $1.lastActivity }
    }
}
