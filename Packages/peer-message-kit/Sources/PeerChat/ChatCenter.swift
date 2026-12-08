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
    /// Whether colleagues are told how far their messages were read.
    @ObservationIgnored public var sendsReadReceipts: () -> Bool = { true }
    /// Whether interactions such as pokes are taken; turned down with `interactionsOff`.
    @ObservationIgnored public var takesInteractions: () -> Bool = { true }
    /// An interaction arrived and was kept, after `onReceive`.
    @ObservationIgnored public var onInteraction: ((Conversation, ChatMessage) -> Void)?
    /// When interactions came from each colleague in the last minute.
    @ObservationIgnored private var interactionTimes: [String: [Date]] = [:]

    @ObservationIgnored private let store: ConversationStore

    /// Registers the chat kinds on `messenger`, so make it before the messenger starts.
    /// The messenger needs an outbox, so messages wait for colleagues who are away.
    public init(messenger: Messenger, root: URL) {
        precondition(messenger.configuration.outbox != nil, "chat needs a messenger with an outbox")
        self.messenger = messenger
        store = ConversationStore(root: root)
        for kind in [ChatText.kind, ChatMedia.kind] {
            messenger.onSettled(kind) { [weak self] id, error in self?.settled(id, error) }
        }
        messenger.onSettled(ChatRevoke.kind) { [weak self] _, error in
            if let error { self?.log("taking a message back failed: \(error.localizedDescription)") }
        }
        messenger.register(ChatText.self) { [weak self] incoming in
            let content = ChatContent.text(incoming.payload.text, replyTo: incoming.payload.replyTo)
            try await Self.deliver(to: self) { try $0.receive(incoming.header, content) }
        }
        messenger.register(ChatRevoke.self) { [weak self] incoming in
            try await Self.deliver(to: self) { $0.revoked(incoming.payload.target, by: incoming.header) }
        }
        messenger.register(ChatInteraction.self) { [weak self] incoming in
            try await Self.deliver(to: self) { try $0.interacted(incoming.header, incoming.payload) }
        }
        messenger.register(ChatRead.self) { [weak self] incoming in
            try await Self.deliver(to: self) { $0.seen(upTo: incoming.payload.upTo, by: incoming.header) }
        }
        messenger.register(ChatMedia.self, maxAttachments: 1) { [weak self] incoming in
            guard let attachment = incoming.attachments.first,
                  let kind = ChatContent.Kind(rawValue: attachment.role), ChatContent.Kind.media.contains(kind),
                  let file = incoming.file(for: attachment) else { throw PeerError.invalid }
            let content: ChatContent
            if kind == .file {
                guard let name = incoming.payload.name, attachment.size <= ChatFiles.maxBytes else { throw PeerError.invalid }
                content = .file(attachment, name: name)
            } else {
                do {
                    try ChatImages.check(file, as: attachment)
                } catch {
                    throw PeerError.refused("图片没有通过检查：\(error.localizedDescription)", code: .invalid)
                }
                content = kind == .sticker ? .sticker(attachment) : .image(attachment)
            }
            try await Self.deliver(to: self) { try $0.receive(incoming.header, content) }
        }
    }

    /// Reads what was kept. A message going out when the app quit still waits when the
    /// outbox has it; otherwise it did not get through, says so, and can be sent again.
    public func load() {
        let messenger = messenger
        conversations = Self.ordered(store.load().map { conversation in
            var settled = conversation
            settled.messages = conversation.messages.map { message in
                guard message.delivery == .sending || message.delivery == .queued else { return message }
                var settled = message
                if messenger.isQueued(message.id) {
                    settled.delivery = .queued
                } else {
                    settled.delivery = .failed
                    settled.failure = "发送被中断"
                }
                return settled
            }
            guard settled != conversation else { return conversation }
            try? store.save(settled)
            return settled
        })
    }

    /// Muted conversations left out.
    public var unreadCount: Int { conversations.filter { !$0.muted }.reduce(0) { $0 + $1.unreadCount } }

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
                                 showsImages: old.showsImages, muted: old.muted, pinned: old.pinned,
                                 seenUpTo: old.seenUpTo)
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

    /// Whether a message can go into `conversation` now: its colleague is on the network,
    /// or it can wait for their device.
    public func canSend(in conversation: Conversation) -> Bool {
        conversation.deviceID != nil || peer(for: conversation) != nil
    }

    /// Puts the text in the conversation at once, then sends it, or waits for the
    /// colleague to come back; the message says how that went. `replyingTo` is a message
    /// of the same conversation it answers.
    public func send(text: String, in conversation: Conversation, replyingTo original: ChatMessage? = nil) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let quote = original.flatMap { $0.content.kind == .revoked ? nil : $0.quote }
        send(.text(trimmed, replyTo: quote), in: conversation)
    }

    public func send(text: String, to peer: PeerEndpoint) {
        send(text: text, in: conversation(with: peer))
    }

    /// Keeps a picture and sends it: made smaller when large unless `original`, its
    /// metadata dropped. Throws, before anything goes, when it is not a picture or too large.
    public func send(image data: Data, original: Bool = false, in conversation: Conversation) async throws {
        let prepared = try await Task.detached(priority: .userInitiated) {
            try ChatImages.prepare(data, original: original)
        }.value
        send(.image(try keep(prepared, role: .image)), in: conversation)
    }

    public func send(image data: Data, original: Bool = false, to peer: PeerEndpoint) async throws {
        try await send(image: data, original: original, in: conversation(with: peer))
    }

    /// Keeps a copy of the file and sends it as it is. Throws, before anything goes, for a
    /// folder, an empty file or one too large.
    public func send(file url: URL, in conversation: Conversation) async throws {
        let blobs = messenger.blobs
        let kept = try await Task.detached(priority: .userInitiated) { try ChatFiles.keep(url, in: blobs) }.value
        send(.file(kept.attachment, name: kept.name), in: conversation)
    }

    /// Sends a sticker from the shelf; its file is already kept.
    public func send(sticker: Sticker, in conversation: Conversation) {
        send(.sticker(sticker.attachment), in: conversation)
    }

    public func send(sticker: Sticker, to peer: PeerEndpoint) {
        send(sticker: sticker, in: conversation(with: peer))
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
        guard let conversation = conversation(conversationID), canSend(in: conversation),
              let message = conversation.messages.first(where: { $0.id == messageID }),
              message.direction == .outgoing, message.delivery == .failed else { return }
        update(messageID, in: conversationID) {
            $0.delivery = .sending
            $0.failure = nil
        }
        transmit(message, in: conversation)
    }

    func send(_ content: ChatContent, in target: Conversation) {
        let peer = peer(for: target)
        if let peer { settleLegacy(deviceID: peer.deviceID, name: peer.name, avatar: peer.avatar) }
        var conversation = peer.map(conversation(with:)) ?? conversation(target.id) ?? target
        if let peer {
            conversation.name = peer.name
            conversation.avatar = peer.avatar
        }
        let message = ChatMessage(direction: .outgoing, content: content, delivery: .sending, read: true)
        conversation.messages.append(message)
        put(conversation)
        transmit(message, in: conversation)
    }

    /// To the colleague's device, waiting for it while it is away; a conversation from
    /// before device ids only while they are on the network.
    private func transmit(_ message: ChatMessage, in conversation: Conversation) {
        let messenger = messenger
        let conversationID = conversation.id
        let deviceID = conversation.deviceID
        let peer = peer(for: conversation)
        let onProgress: @Sendable (Int64, Int64) -> Void = { [weak self] sent, total in
            let share = total > 0 ? Double(sent) / Double(total) : 0
            Task { @MainActor in self?.progress[message.id] = share }
        }
        Task {
            do {
                let payload = message.content.kind == .text ? nil : message.content.attachment
                if message.content.kind != .text, payload == nil { throw PeerError.invalid }
                let attachments = payload.map { [$0] } ?? []
                let outcome: PeerPostOutcome
                switch (deviceID, peer) {
                case (let deviceID?, _):
                    outcome = if message.content.kind == .text {
                        try await messenger.post(ChatText(text: message.content.text ?? "", replyTo: message.content.replyTo),
                                                 to: deviceID, id: message.id)
                    } else {
                        try await messenger.post(ChatMedia(name: message.content.fileName), to: deviceID,
                                                 attachments: attachments, id: message.id,
                                                 progress: onProgress)
                    }
                case (nil, let peer?):
                    if message.content.kind == .text {
                        try await messenger.send(ChatText(text: message.content.text ?? "", replyTo: message.content.replyTo),
                                                 to: peer, id: message.id)
                    } else {
                        try await messenger.send(ChatMedia(name: message.content.fileName), to: peer,
                                                 attachments: attachments, id: message.id,
                                                 progress: onProgress)
                    }
                    outcome = .delivered
                case (nil, nil):
                    throw PeerError.unreachable("对方不在局域网里")
                }
                progress[message.id] = nil
                update(message.id, in: conversationID) {
                    $0.delivery = outcome == .delivered ? .sent : .queued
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

    /// How long until the user may interact with this colleague again; nil now.
    public func interactionWait(in conversationID: String, now: Date = Date()) -> TimeInterval? {
        guard let last = conversation(conversationID)?.messages
            .last(where: { $0.direction == .outgoing && $0.content.kind == .interaction }) else { return nil }
        let wait = ChatInteraction.cooldown - now.timeIntervalSince(last.at)
        return wait > 0 ? wait : nil
    }

    /// Sends a gesture to the colleague while they are on the network, and notes it in the
    /// conversation once they took it. Throws when they are away, it is too soon, or they
    /// turned it down.
    public func interact(_ action: String, fallback: String, in target: Conversation) async throws {
        let interaction = ChatInteraction(action: action, fallback: fallback)
        try interaction.validate()
        guard let peer = peer(for: target) else { throw PeerError.unreachable("对方不在局域网里") }
        if let wait = interactionWait(in: target.id) {
            throw PeerError.refused("\(Int(wait.rounded(.up))) 秒后才能再来一次", code: .limited)
        }
        let header = try await messenger.send(interaction, to: peer)
        var conversation = conversation(target.id) ?? conversation(with: peer)
        conversation.messages.append(ChatMessage(id: header.id, direction: .outgoing,
                                                 content: .interaction(action, fallback: fallback), delivery: .sent,
                                                 read: true))
        put(conversation)
    }

    /// A gesture from a colleague: turned down while the user takes none, or when they
    /// sent many in a minute; else kept like a message, then handed to the app.
    func interacted(_ header: PeerHeader, _ interaction: ChatInteraction, now: Date = Date()) throws {
        guard takesInteractions() else { throw PeerError.refused("对方关闭了戳一戳", code: .interactionsOff) }
        let conversationID = Conversation.id(senderID: header.senderID, sender: header.sender, avatar: header.avatar)
        // The same one twice, such as caught and played again: kept once, rung once.
        if conversation(conversationID)?.messages.contains(where: { $0.id == header.id }) == true { return }
        let sender = header.senderID ?? header.sender
        let recent = (interactionTimes[sender] ?? []).filter { now.timeIntervalSince($0) < 60 }
        guard recent.count < ChatInteraction.perMinute else {
            interactionTimes[sender] = recent
            throw PeerError.refused("戳得太频繁了，过一会儿再试", code: .limited)
        }
        interactionTimes[sender] = recent + [now]
        // Rung through `onInteraction` alone.
        try receive(header, .interaction(interaction.action, fallback: interaction.fallback), at: now, notify: false)
        let id = Conversation.id(senderID: header.senderID, sender: header.sender, avatar: header.avatar)
        guard let conversation = conversation(id), let message = conversation.messages.last(where: { $0.id == header.id })
        else { return }
        onInteraction?(conversation, message)
    }

    /// Takes back a message of one's own within `ChatRevoke.window`: the colleague's copy
    /// drops what it said, now or once they are back, and so does this one. Throws when
    /// it is too late or the colleague turned it down.
    public func revoke(_ messageID: String, in conversationID: String) async throws {
        guard let conversation = conversation(conversationID),
              let message = conversation.messages.first(where: { $0.id == messageID }), message.canRevoke() else {
            throw PeerError.refused("超过 \(Int(ChatRevoke.window / 60)) 分钟的消息不能撤回", code: .invalid)
        }
        // Still waiting and not on its way: it simply never goes.
        if messenger.isQueued(messageID) && !messenger.isSending(messageID) {
            messenger.cancelQueued(messageID)
            drop(messageID, in: conversationID)
            return
        }
        let revoke = ChatRevoke(target: messageID)
        if let deviceID = conversation.deviceID {
            try await messenger.post(revoke, to: deviceID)
        } else if let peer = peer(for: conversation) {
            try await messenger.send(revoke, to: peer)
        } else {
            throw PeerError.unreachable("对方不在局域网里")
        }
        // Once the take-back is on its way: still waiting, the message need not go at all.
        // One already on its way is dropped by the colleague when it lands after it.
        messenger.cancelQueued(messageID)
        drop(messageID, in: conversationID)
    }

    /// A colleague took back one of their messages; only the one who sent it can. One not
    /// here yet is noted as taken back, so it is dropped when it lands later.
    func revoked(_ messageID: String, by header: PeerHeader) {
        let id = Conversation.id(senderID: header.senderID, sender: header.sender, avatar: header.avatar)
        var conversation = conversation(id) ?? Conversation(id: id, name: header.sender, avatar: header.avatar)
        if let message = conversation.messages.first(where: { $0.id == messageID }) {
            if message.direction == .incoming { drop(messageID, in: id) }
            return
        }
        conversation.messages.append(ChatMessage(id: messageID, direction: .incoming, content: .revoked, at: Date(),
                                                 delivery: .received, read: true))
        put(conversation)
    }

    /// Forgets what a message said, here and in the replies quoting it.
    private func drop(_ messageID: String, in conversationID: String) {
        guard var conversation = conversation(conversationID) else { return }
        conversation.messages = conversation.messages.map { message in
            var changed = message
            if message.id == messageID {
                changed.content = .revoked
                changed.read = true
                changed.failure = nil
                if message.direction == .outgoing { changed.delivery = .sent }
            } else if message.content.replyTo?.id == messageID, let text = message.content.text {
                changed.content = .text(text, replyTo: ChatQuote(id: messageID, preview: ChatContent.revoked.preview))
            }
            return changed
        }
        put(conversation)
        tidyAttachments()
    }

    /// A waiting message went, or was given up.
    private func settled(_ messageID: String, _ error: Error?) {
        guard let conversation = conversations.first(where: { $0.messages.contains { $0.id == messageID } }) else { return }
        if let error { log("a waiting chat message was given up: \(error.localizedDescription)") }
        update(messageID, in: conversation.id) {
            $0.delivery = error == nil ? .sent : .failed
            $0.failure = error?.localizedDescription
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

    /// Marks it read, and tells the colleague so when they are on the network and the
    /// user lets it.
    public func markRead(_ conversationID: String) {
        guard var conversation = conversation(conversationID), conversation.unreadCount > 0 else { return }
        conversation.messages = conversation.messages.map { message in
            var read = message
            read.read = true
            return read
        }
        put(conversation)
        guard sendsReadReceipts(), let last = conversation.messages.last(where: { $0.direction == .incoming }),
              let peer = peer(for: conversation) else { return }
        let messenger = messenger
        let log = log
        Task {
            do {
                try await messenger.send(ChatRead(upTo: last.id), to: peer)
            } catch let failure as PeerError where failure.isFromOlderReceiver {
                return
            } catch {
                log("telling a colleague what was read failed: \(error.localizedDescription)")
            }
        }
    }

    /// The colleague read the user's messages up to `messageID`.
    func seen(upTo messageID: String, by header: PeerHeader) {
        let id = Conversation.id(senderID: header.senderID, sender: header.sender, avatar: header.avatar)
        guard var conversation = conversation(id),
              let index = conversation.messages.firstIndex(where: { $0.id == messageID }) else { return }
        // Never back: a late receipt for an older message changes nothing.
        if let current = conversation.seenUpTo,
           let known = conversation.messages.firstIndex(where: { $0.id == current }), known >= index { return }
        conversation.seenUpTo = messageID
        put(conversation)
    }

    public func setMuted(_ conversationID: String, _ muted: Bool) {
        guard var conversation = conversation(conversationID), conversation.muted != muted else { return }
        conversation.muted = muted
        put(conversation)
    }

    public func setPinned(_ conversationID: String, _ pinned: Bool) {
        guard var conversation = conversation(conversationID), conversation.pinned != pinned else { return }
        conversation.pinned = pinned
        put(conversation)
    }

    /// Pictures from this colleague show without asking from now on.
    public func showImages(in conversationID: String) {
        guard var conversation = conversation(conversationID), !conversation.showsImages else { return }
        conversation.showsImages = true
        put(conversation)
    }

    public func delete(_ conversationID: String) {
        for message in conversation(conversationID)?.messages ?? [] { messenger.cancelQueued(message.id) }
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
        let keeping = attachmentsInUse.union(otherAttachmentsInUse()).union(messenger.queuedAttachments)
        let blobs = messenger.blobs
        Task.detached(priority: .utility) { blobs.collect(keeping: keeping) }
    }

    public func deleteMessage(_ messageID: String, in conversationID: String) {
        guard var conversation = conversation(conversationID) else { return }
        let attachment = conversation.messages.first { $0.id == messageID }?.content.attachment
        messenger.cancelQueued(messageID)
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

    /// Pinned first, then latest activity first.
    static func ordered(_ conversations: [Conversation]) -> [Conversation] {
        conversations.sorted { ($0.pinned ? 1 : 0, $0.lastActivity) > ($1.pinned ? 1 : 0, $1.lastActivity) }
    }
}
