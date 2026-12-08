import Foundation
import Network
import PeerRuntime
import PeerTransport
import PeerWire
import Testing
@testable import PeerChat

func folder(_ name: String) -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
}

@MainActor
func messenger() -> Messenger {
    let identity = PeerIdentity(prefix: "chat", defaults: UserDefaults(suiteName: "peerchat-\(UUID().uuidString)")!)
    return Messenger(.init(serviceType: "_peerkit-test._tcp", identity: identity, attachments: folder("attachments"),
                           outbox: folder("outbox")))
}

/// Started, and listing `peer` through Bonjour.
@MainActor
func seeing(_ peer: PeerEndpoint, from messenger: Messenger) async throws {
    messenger.start()
    for _ in 0..<250 where messenger.peer(peer.deviceID) == nil {
        try await Task.sleep(for: .milliseconds(20))
    }
    _ = try #require(messenger.peer(peer.deviceID))
}

@MainActor
func ready(_ messenger: Messenger) async throws -> PeerEndpoint {
    messenger.start()
    for _ in 0..<100 {
        if messenger.status == .ready, let me = messenger.me { return me }
        try await Task.sleep(for: .milliseconds(20))
    }
    throw PeerError.timeout
}

@MainActor
func settle(seconds: Double = 3, _ condition: () -> Bool) async throws {
    for _ in 0..<Int(seconds * 50) where !condition() {
        try await Task.sleep(for: .milliseconds(20))
    }
}

struct ConversationTests {
    @Test func aConversationIsNamedByDeviceElseByNameAndAvatar() {
        let device = "0b6f3c52-6c1e-4e57-9a43-6d1b2a7f5e10"
        #expect(Conversation.id(senderID: device, sender: "a", avatar: nil) == device.uppercased())
        let legacy = Conversation.id(senderID: nil, sender: "认真的水獭", avatar: "🦦")
        #expect(legacy.hasPrefix("legacy-") && Conversation.isValidID(legacy))
        #expect(legacy != Conversation.id(senderID: nil, sender: "认真的水獭", avatar: "🐙"))
        #expect(!Conversation.isValidID("../x"))
        #expect(!Conversation.isValidID("legacy-../../../x"))
    }

    @Test func picturesShowFromSomeoneWrittenToOrChosen() {
        var conversation = Conversation(id: UUID().uuidString, name: "a", avatar: nil)
        #expect(!conversation.trusted)
        conversation.messages.append(ChatMessage(direction: .outgoing, content: .text("hi"), delivery: .sent, read: true))
        #expect(conversation.trusted)
        #expect(Conversation(id: "x", name: "a", avatar: nil, showsImages: true).trusted)
    }

    @Test func previewsAreOneLine() {
        #expect(ChatContent.text("第一行\n第二行").preview == "第一行")
        let attachment = PeerAttachment(sha256: String(repeating: "a", count: 64), size: 1, mime: "image/png", role: "image")
        #expect(ChatContent.image(attachment).preview == "[图片]")
        #expect(ChatContent.sticker(attachment).preview == "[表情]")
    }

    @Test func conversationsAreKeptOneFileEach() throws {
        let store = ConversationStore(root: folder("conversations"))
        let conversation = Conversation(id: UUID().uuidString, name: "张三", avatar: "🦊",
                                        messages: [ChatMessage(direction: .incoming, content: .text("hi"),
                                                               at: Date(timeIntervalSince1970: 1_800_000_000),
                                                               delivery: .received, read: false)])
        try store.save(conversation)
        #expect(store.load() == [conversation])
        // Written compact.
        let written = try String(contentsOf: store.root.appendingPathComponent(conversation.id.lowercased() + ".json"),
                                 encoding: .utf8)
        #expect(!written.contains("\n"))
        try store.delete(conversation.id)
        #expect(store.load().isEmpty)
        #expect(throws: PeerError.invalid) { try store.delete("../x") }
    }

    @Test func textIsCheckedOnTheWire() throws {
        #expect(throws: PeerError.invalid) { try ChatText(text: " \n").validate() }
        #expect(throws: PeerError.invalid) { try ChatText(text: String(repeating: "a", count: 2001)).validate() }
        #expect(ChatText.level == 1 && ChatMedia.level == 2)
    }
}

@MainActor
struct ChatCenterTests {
    @Test func aTextArrivesInTheSendersConversation() async throws {
        let theirs = messenger()
        let them = ChatCenter(messenger: theirs, root: folder("their-chat"))
        var rang: [String] = []
        them.onReceive = { _, message in rang.append(message.content.preview) }
        let target = try await ready(theirs)
        defer { theirs.stop() }

        let mine = messenger()
        let me = ChatCenter(messenger: mine, root: folder("my-chat"))
        try await seeing(target, from: mine)
        defer { mine.stop() }
        me.send(text: "  下午三点对一下接口？ ", to: target)
        let sent = try #require(me.conversations.first)
        #expect(sent.id == target.deviceID && sent.last?.delivery == .sending && sent.unreadCount == 0)
        try await settle { me.conversations.first?.last?.delivery == .sent }
        #expect(me.conversations.first?.last?.delivery == .sent)

        let received = try #require(them.conversations.first)
        #expect(received.id == mine.identity.deviceID)
        #expect(received.name == mine.identity.displayName)
        #expect(received.last?.content == .text("下午三点对一下接口？"))
        #expect(received.unreadCount == 1 && them.unreadCount == 1)
        #expect(rang == ["下午三点对一下接口？"])
        them.markRead(received.id)
        #expect(them.unreadCount == 0)
    }

    @Test func aMessageToSomeoneAwayWaitsForThem() async throws {
        let mine = messenger()
        let me = ChatCenter(messenger: mine, root: folder("my-chat"))
        let away = Conversation(id: UUID().uuidString, name: "李四", avatar: "🦊")
        #expect(me.canSend(in: away))
        me.send(text: "在吗", in: away)
        try await settle { me.conversations.first?.last?.delivery == .queued }
        let waiting = try #require(me.conversations.first?.last)
        #expect(waiting.delivery == .queued && mine.isQueued(waiting.id))
        // Deleted, it no longer waits.
        me.deleteMessage(waiting.id, in: away.id)
        #expect(!mine.isQueued(waiting.id))
        // Without a device, it can only go while they are on the network.
        #expect(!me.canSend(in: Conversation(id: Conversation.id(senderID: nil, sender: "王五", avatar: nil),
                                             name: "王五", avatar: nil)))
    }

    @Test func aMessageWaitingWhenTheAppQuitStillWaits() async throws {
        let root = folder("chat")
        let mine = messenger()
        let me = ChatCenter(messenger: mine, root: root)
        let away = Conversation(id: UUID().uuidString, name: "李四", avatar: nil)
        me.send(text: "在吗", in: away)
        try await settle { me.conversations.first?.last?.delivery == .queued }
        let again = ChatCenter(messenger: mine, root: root)
        again.load()
        #expect(again.conversations.first?.last?.delivery == .queued)
    }

    @Test func aReplyQuotesItsMessageAndATakenBackMessageIsDroppedOnBothSides() async throws {
        let theirs = messenger()
        let them = ChatCenter(messenger: theirs, root: folder("their-chat"))
        let target = try await ready(theirs)
        defer { theirs.stop() }
        let mine = messenger()
        let me = ChatCenter(messenger: mine, root: folder("my-chat"))
        try await seeing(target, from: mine)
        defer { mine.stop() }

        me.send(text: "接口文档在 wiki 上", to: target)
        try await settle { them.conversations.first?.messages.count == 1 }
        let original = try #require(them.conversations.first?.last)
        // They answer it; the reply carries a line of what it answers.
        let back = try await ready(mine)
        try await seeing(back, from: theirs)
        them.send(text: "收到", in: try #require(them.conversations.first), replyingTo: original)
        try await settle { me.conversations.first?.messages.count == 2 }
        #expect(me.conversations.first?.last?.content.replyTo == ChatQuote(id: original.id, preview: "接口文档在 wiki 上"))

        // Taken back: both sides forget what it said, the quote too.
        try await me.revoke(original.id, in: target.deviceID)
        #expect(me.conversations.first?.messages.first?.content == .revoked)
        try await settle { them.conversations.first?.messages.first?.content == .revoked }
        let theirSide = try #require(them.conversations.first)
        #expect(theirSide.messages.first?.content == .revoked && theirSide.unreadCount == 0)
        #expect(theirSide.messages.last?.content.replyTo?.preview == "撤回了一条消息")
        try await settle { me.conversations.first?.messages.last?.content.replyTo?.preview == "撤回了一条消息" }
    }

    @Test func readingTellsTheColleagueHowFarTheirMessagesWereRead() async throws {
        let theirs = messenger()
        let them = ChatCenter(messenger: theirs, root: folder("their-chat"))
        let target = try await ready(theirs)
        defer { theirs.stop() }
        let mine = messenger()
        let me = ChatCenter(messenger: mine, root: folder("my-chat"))
        try await seeing(target, from: mine)
        defer { mine.stop() }
        let back = try await ready(mine)
        try await seeing(back, from: theirs)

        me.send(text: "第一条", to: target)
        me.send(text: "第二条", to: target)
        try await settle { them.conversations.first?.messages.count == 2 }
        #expect(me.conversations.first?.lastSeen == nil)
        // Turned off, nothing is said.
        them.sendsReadReceipts = { false }
        them.markRead(try #require(them.conversations.first?.id))
        try await Task.sleep(for: .milliseconds(300))
        #expect(me.conversations.first?.seenUpTo == nil)

        me.send(text: "第三条", to: target)
        try await settle { them.conversations.first?.messages.count == 3 }
        them.sendsReadReceipts = { true }
        them.markRead(try #require(them.conversations.first?.id))
        try await settle { me.conversations.first?.lastSeen != nil }
        #expect(me.conversations.first?.lastSeen?.content == .text("第三条"))
    }

    @Test func mutedConversationsDoNotCountAndPinnedOnesComeFirst() throws {
        let center = ChatCenter(messenger: messenger(), root: folder("chat"))
        let quiet = PeerHeader(kind: ChatText.kind, sender: "群聊机器人", senderID: UUID().uuidString,
                               sentAt: Date(timeIntervalSince1970: 1_700_000_000))
        try center.receive(quiet, .text("hi"), at: Date(timeIntervalSince1970: 1_700_000_000))
        let friend = PeerHeader(kind: ChatText.kind, sender: "张三", senderID: UUID().uuidString)
        try center.receive(friend, .text("hi"))
        #expect(center.unreadCount == 2)
        let quietID = try #require(quiet.senderID)
        center.setMuted(quietID, true)
        #expect(center.unreadCount == 1)
        #expect(center.conversations.map(\.id) == [friend.senderID, quietID])
        center.setPinned(quietID, true)
        #expect(center.conversations.map(\.id) == [quietID, friend.senderID])
        // A file from before these settings reads with them off.
        let old = #"{"id":"\#(UUID().uuidString)","name":"a","messages":[],"showsImages":true}"#
        let decoded = try PeerJSON.decoder.decode(Conversation.self, from: Data(old.utf8))
        #expect(!decoded.muted && !decoded.pinned && decoded.showsImages && decoded.seenUpTo == nil)
    }

    @Test func aPokeReachesTheColleagueOnceInAWhile() async throws {
        let theirs = messenger()
        let them = ChatCenter(messenger: theirs, root: folder("their-chat"))
        var poked: [String] = []
        var rang = 0
        them.onReceive = { _, _ in rang += 1 }
        them.onInteraction = { _, message in poked.append(message.content.action ?? "") }
        let target = try await ready(theirs)
        defer { theirs.stop() }
        let mine = messenger()
        let me = ChatCenter(messenger: mine, root: folder("my-chat"))
        try await seeing(target, from: mine)
        defer { mine.stop() }

        let conversation = me.conversation(with: target)
        try await me.interact(ChatInteraction.poke, fallback: "戳了戳你", in: conversation)
        #expect(poked == ["poke"] && rang == 0)
        #expect(them.conversations.first?.last?.content == .interaction("poke", fallback: "戳了戳你"))
        #expect(me.conversations.first?.last?.content.kind == .interaction)
        // Not again at once.
        #expect(me.interactionWait(in: conversation.id) != nil)
        await #expect(throws: PeerError.self) {
            try await me.interact(ChatInteraction.poke, fallback: "戳了戳你", in: conversation)
        }
        // Turned off on their side, the sender hears why.
        them.takesInteractions = { false }
        let later = Date().addingTimeInterval(ChatInteraction.cooldown + 1)
        #expect(me.interactionWait(in: conversation.id, now: later) == nil)
        #expect(throws: PeerError.refused("对方关闭了戳一戳", code: .interactionsOff)) {
            try them.interacted(PeerHeader(kind: ChatInteraction.kind, sender: "a", senderID: UUID().uuidString),
                                ChatInteraction(action: "poke", fallback: "戳了戳你"))
        }
    }

    @Test func aColleagueWhoPokesTooOftenIsTurnedDown() throws {
        let center = ChatCenter(messenger: messenger(), root: folder("chat"))
        let device = UUID().uuidString
        let poke = ChatInteraction(action: "poke", fallback: "戳了戳你")
        let now = Date()
        for _ in 0..<ChatInteraction.perMinute {
            try center.interacted(PeerHeader(kind: ChatInteraction.kind, sender: "a", senderID: device), poke, now: now)
        }
        #expect(throws: PeerError.self) {
            try center.interacted(PeerHeader(kind: ChatInteraction.kind, sender: "a", senderID: device), poke, now: now)
        }
        try center.interacted(PeerHeader(kind: ChatInteraction.kind, sender: "a", senderID: device), poke,
                              now: now.addingTimeInterval(61))
        #expect(throws: PeerError.invalid) { try ChatInteraction(action: "戳", fallback: "x").validate() }
    }

    @Test func onlyRecentMessagesOfOnesOwnCanBeTakenBack() throws {
        let now = Date()
        let sent = ChatMessage(direction: .outgoing, content: .text("hi"), at: now, delivery: .sent, read: true)
        #expect(sent.canRevoke(now: now.addingTimeInterval(60)))
        #expect(!sent.canRevoke(now: now.addingTimeInterval(121)))
        #expect(!ChatMessage(direction: .incoming, content: .text("hi"), delivery: .received, read: true).canRevoke())
        #expect(!ChatMessage(direction: .outgoing, content: .text("hi"), delivery: .failed, read: true).canRevoke())
        // Someone else cannot take back a colleague's message.
        let center = ChatCenter(messenger: messenger(), root: folder("chat"))
        let header = PeerHeader(kind: ChatText.kind, sender: "张三", senderID: UUID().uuidString)
        try center.receive(header, .text("hi"))
        let theirs = try #require(header.senderID)
        center.revoked(header.id, by: PeerHeader(kind: ChatRevoke.kind, sender: "张三", senderID: UUID().uuidString))
        #expect(center.conversation(theirs)?.last?.content == .text("hi"))
        center.revoked(header.id, by: PeerHeader(kind: ChatRevoke.kind, sender: "张三", senderID: header.senderID))
        #expect(center.conversation(theirs)?.last?.content == .revoked)

        // A take-back that lands before its message: the message is dropped when it comes.
        let late = PeerHeader(kind: ChatText.kind, sender: "张三", senderID: header.senderID)
        center.revoked(late.id, by: PeerHeader(kind: ChatRevoke.kind, sender: "张三", senderID: header.senderID))
        try center.receive(late, .text("大文件"))
        #expect(center.conversation(theirs)?.messages.filter { $0.id == late.id }.map(\.content) == [.revoked])
        #expect(center.conversation(theirs)?.unreadCount == 0)
        #expect(throws: PeerError.invalid) { try ChatText(text: "hi", replyTo: ChatQuote(id: "x", preview: "a")).validate() }
    }

    @Test func theSameMessageTwiceIsKeptOnce() throws {
        let center = ChatCenter(messenger: messenger(), root: folder("chat"))
        let header = PeerHeader(kind: ChatText.kind, sender: "张三", avatar: "🦊", senderID: UUID().uuidString)
        try center.receive(header, .text("hi"))
        try center.receive(header, .text("hi"))
        #expect(center.conversations.first?.messages.count == 1)
    }

    @Test func aColleagueFromBeforeDeviceIdsKeepsOneConversation() throws {
        let center = ChatCenter(messenger: messenger(), root: folder("chat"))
        var rang = 0
        center.onReceive = { _, _ in rang += 1 }
        // Moved in from an old inbox, under name and avatar: it does not ring again.
        try center.adopt(PeerHeader(kind: ChatText.kind, sender: "张三", avatar: "🦊"), text: "旧消息",
                         receivedAt: Date(timeIntervalSince1970: 1_800_000_000), read: false)
        #expect(rang == 0 && center.conversations.first?.id.hasPrefix("legacy-") == true)
        // The same colleague, now known by device, is found in it and then moved under it.
        let device = UUID().uuidString
        let peer = PeerEndpoint(name: "张三", deviceID: device, avatar: "🦊", level: 2,
                                endpoint: .hostPort(host: "127.0.0.1", port: 9))
        #expect(center.conversation(with: peer).id.hasPrefix("legacy-"))
        try center.receive(PeerHeader(kind: ChatText.kind, sender: "张三", avatar: "🦊", senderID: device), .text("新消息"))
        #expect(center.conversations.count == 1)
        #expect(center.conversations.first?.id == device && center.conversations.first?.messages.count == 2)
        #expect(rang == 1)
    }

    @Test func aMessageGoingOutWhenTheAppQuitSaysItDidNotGetThrough() throws {
        let root = folder("chat")
        let store = ConversationStore(root: root)
        try store.save(Conversation(id: UUID().uuidString, name: "李四", avatar: nil, messages: [
            ChatMessage(direction: .outgoing, content: .text("在吗"), delivery: .sending, read: true),
        ]))
        let center = ChatCenter(messenger: messenger(), root: root)
        center.load()
        #expect(center.conversations.first?.last?.delivery == .failed)
        #expect(center.conversations.first?.last?.failure == "发送被中断")
        #expect(store.load().first?.last?.delivery == .failed)
    }

    @Test func olderTextsAreAdoptedAsReadOrNot() throws {
        let root = folder("chat")
        let center = ChatCenter(messenger: messenger(), root: root)
        let old = PeerHeader(kind: ChatText.kind, sender: "认真的水獭", avatar: "🦦")
        let when = Date(timeIntervalSince1970: 1_796_371_530)
        try center.adopt(old, text: "晚上聚餐", receivedAt: when, read: true)
        let conversation = try #require(center.conversations.first)
        #expect(conversation.id.hasPrefix("legacy-") && conversation.unreadCount == 0)
        #expect(conversation.last?.at == when)
        let reloaded = ChatCenter(messenger: messenger(), root: root)
        reloaded.load()
        #expect(reloaded.conversations == center.conversations)
    }
}
