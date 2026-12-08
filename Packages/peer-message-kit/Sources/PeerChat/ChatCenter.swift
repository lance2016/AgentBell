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

    @ObservationIgnored public let messenger: Messenger
    /// A message arrived and was kept.
    @ObservationIgnored public var onReceive: ((Conversation, ChatMessage) -> Void)?
    /// Something went wrong that the app may want to log.
    @ObservationIgnored public var log: (String) -> Void = { _ in }

    @ObservationIgnored private let store: ConversationStore

    /// Registers the chat kinds on `messenger`, so make it before the messenger starts.
    public init(messenger: Messenger, root: URL) {
        self.messenger = messenger
        store = ConversationStore(root: root)
        messenger.register(ChatText.self) { [weak self] incoming in
            let content = ChatContent.text(incoming.payload.text)
            try await Self.deliver(to: self) { try $0.receive(incoming.header, content) }
        }
    }

    public func load() {
        conversations = Self.ordered(store.load())
    }

    public var unreadCount: Int { conversations.reduce(0) { $0 + $1.unreadCount } }

    public func conversation(_ id: String) -> Conversation? { conversations.first { $0.id == id } }

    /// The conversation with `peer`, or a new empty one that is kept once a message goes.
    public func conversation(with peer: PeerEndpoint) -> Conversation {
        let id = Conversation.id(senderID: peer.deviceID, sender: peer.name, avatar: peer.avatar)
        return conversation(id) ?? Conversation(id: id, name: peer.name, avatar: peer.avatar)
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
                    try await messenger.send(ChatMedia(), to: peer, attachments: [attachment], id: message.id)
                }
                update(message.id, in: conversationID) {
                    $0.delivery = .sent
                    $0.failure = nil
                }
            } catch {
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
    func receive(_ header: PeerHeader, _ content: ChatContent, at date: Date = Date(), read: Bool = false) throws {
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
        if !read { onReceive?(conversation, message) }
    }

    /// A text that arrived before chat had its own place, such as in an older inbox.
    public func adopt(_ header: PeerHeader, text: String, receivedAt: Date, read: Bool) throws {
        try receive(header, .text(text), at: receivedAt, read: read)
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
    }

    public func deleteMessage(_ messageID: String, in conversationID: String) {
        guard var conversation = conversation(conversationID) else { return }
        conversation.messages.removeAll { $0.id == messageID }
        put(conversation)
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
