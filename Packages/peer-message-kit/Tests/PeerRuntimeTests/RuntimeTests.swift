import Foundation
import Network
import PeerTransport
import PeerWire
import Testing
@testable import PeerRuntime

struct Shout: PeerPayload, Equatable {
    static let kind: PeerKindName = "shout"
    let text: String
}

struct Snapshot: PeerPayload {
    static let kind: PeerKindName = "snapshot"
    static let level = 2
}

func scratchFolder(_ name: String) -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
}

func identity() -> PeerIdentity {
    PeerIdentity(prefix: "test", defaults: UserDefaults(suiteName: "peerkit-\(UUID().uuidString)")!)
}

final class Inbox<P: PeerPayload>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [PeerIncoming<P>] = []
    var all: [PeerIncoming<P>] { lock.withLock { items } }
    func add(_ item: PeerIncoming<P>) { lock.withLock { items.append(item) } }
}

struct IdentityTests {
    @Test func aNameStartsRandomAndTheDeviceIsKept() {
        let me = identity()
        let name = me.displayName
        #expect(PeerProfile.adjectives.contains { name.hasPrefix($0) })
        #expect(me.displayName == name)
        #expect(me.deviceID == me.deviceID && UUID(uuidString: me.deviceID) != nil)
        #expect(me.isEnabled)
        #expect(me.key(.displayName) == "test.displayName")
    }

    @Test func blockingIsByDevice() {
        let me = identity()
        me.setBlocked("D1", true)
        me.setBlocked("D2", true)
        me.setBlocked("D1", false)
        #expect(me.blocked == ["D2"])
    }
}

struct BlobStoreTests {
    @Test func filesAreNamedByTheirDigestAndKeptOnce() throws {
        let store = PeerBlobStore(root: scratchFolder("blobs"))
        let sha = try store.put(Data("hello".utf8))
        #expect(sha == "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824")
        #expect(store.url(for: sha)?.path.hasSuffix("/2c/\(sha)") == true)
        #expect(try store.put(Data("hello".utf8)) == sha)
        #expect(store.size() == 5)
        #expect(store.url(for: "../../etc/passwd") == nil)
    }

    @Test func collectingKeepsOnlyWhatIsStillUsed() throws {
        let store = PeerBlobStore(root: scratchFolder("blobs"))
        let kept = try store.put(Data("kept".utf8))
        let dropped = try store.put(Data("dropped".utf8))
        let scratch = try store.scratchFile()
        // Just written: left alone, as it may be on its way into a conversation.
        #expect(store.collect(keeping: [kept]) == 0)
        #expect(store.collect(keeping: [kept], before: .distantFuture) == 7)
        #expect(store.contains(kept) && !store.contains(dropped))
        #expect(!FileManager.default.fileExists(atPath: scratch.path))
    }
}

extension BlobStoreTests {
    @Test func aFileCopiedInIsNewSoTidyingLeavesIt() throws {
        let store = PeerBlobStore(root: scratchFolder("blobs"))
        let old = scratchFolder("old-file")
        try Data("old".utf8).write(to: old)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_600_000_000)],
                                              ofItemAtPath: old.path)
        let sha = try store.put(contentsOf: old)
        #expect(store.collect(keeping: []) == 0 && store.contains(sha))
    }
}

struct IntakeTests {
    private let me = identity()

    private func intake(_ registry: [PeerKindName: Registration], identity: PeerIdentity? = nil,
                        limits: PeerLimits = PeerLimits(), maxAttachment: Int = 1 << 20,
                        advertised: AdvertisedKeys = AdvertisedKeys(),
                        store: PeerBlobStore = PeerBlobStore(root: scratchFolder("intake")),
                        seen: SeenMessages = SeenMessages(file: nil, retention: 3600)) -> Intake {
        Intake(registry: registry, store: store, identity: identity ?? me,
               maxAttachment: maxAttachment, capabilities: PeerCapabilities(level: 2, kinds: Array(registry.keys), maxAttachment: maxAttachment),
               tally: Tally(limits: limits), advertised: advertised, seen: seen)
    }

    /// A hostile copy sending attachments its kind turns down (an image that is not one)
    /// neither fills the disk nor escapes the day's limit.
    @Test func anAttachmentItsKindTurnsDownIsDroppedButCounted() async throws {
        let store = PeerBlobStore(root: scratchFolder("intake"))
        let registry = [Shout.kind: Registration(Shout.self, maxAttachments: 1) { _ in throw PeerError.invalid }]
        let taking = intake(registry, identity: me, limits: PeerLimits(bytesPerDay: 30), store: store)
        let outgoing = PeerBlobStore(root: scratchFolder("outgoing"))
        let bytes = Data("twenty bytes of junk".utf8)
        let sha = try outgoing.put(bytes)
        let attachment = PeerAttachment(sha256: sha, size: bytes.count, mime: "image/png", role: "image")
        let files = [sha: try #require(outgoing.url(for: sha))]
        let device = UUID().uuidString
        let signer = PeerSigner()
        await #expect(throws: (any Error).self) {
            try await exchange(shout(from: device, attachments: [attachment], signer: signer), files: files, with: taking)
        }
        #expect(!store.contains(sha))
        await #expect(throws: PeerError.refused("今天发得太多了，对方暂时不收", code: .limited)) {
            try await exchange(shout(from: device, attachments: [attachment], signer: signer), files: files, with: taking)
        }
    }

    @Test func aFirstKeyMustBeTheOneTheDeviceAdvertises() async throws {
        let registry = [Shout.kind: Registration(Shout.self, maxAttachments: 0) { _ in }]
        let advertised = AdvertisedKeys()
        let taking = intake(registry, identity: me, advertised: advertised)
        let colleague = UUID().uuidString
        let real = PeerSigner()
        let endpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: 1)
        advertised.update([PeerEndpoint(name: "b", deviceID: colleague, advertisedKey: .key(real.publicKey), endpoint: endpoint)])
        // Someone using the colleague's id with their own key is turned down, and nothing is kept.
        await #expect(throws: PeerError.refused("这台设备的身份和它在局域网里广播的不一致", code: .unverified)) {
            try await exchange(shout(from: colleague), with: taking)
        }
        #expect(me.knownKey(of: colleague) == nil)
        #expect(try await exchange(shout(from: colleague, signer: real), with: taking) == .ok)
        #expect(me.knownKey(of: colleague) == real.publicKey)
        // Two keys advertised under one id: neither is taken first.
        let contested = UUID().uuidString
        advertised.update([PeerEndpoint(name: "c", deviceID: contested, advertisedKey: .conflicting, endpoint: endpoint)])
        await #expect(throws: PeerError.refused("局域网里不止一台设备自称是对方，先不收", code: .unverified)) {
            try await exchange(shout(from: contested), with: taking)
        }
        #expect(me.knownKey(of: contested) == nil)
        // Not advertised (away, or a copy from before keys were advertised): the first key is kept.
        let away = UUID().uuidString
        #expect(try await exchange(shout(from: away), with: taking) == .ok)
        #expect(me.knownKey(of: away) != nil)
    }

    private func exchange(_ envelope: PeerEnvelope, files: [String: URL] = [:], with intake: Intake) async throws -> PeerReply {
        let (sender, receiver) = PeerPipe.pair()
        async let served: Void = PeerDialogue.receive(over: receiver, with: intake)
        do {
            let reply = try await PeerDialogue.send(envelope, files: files, over: sender)
            await served
            return reply
        } catch {
            await served
            throw error
        }
    }

    private func shout(from device: String = UUID().uuidString, attachments: [PeerAttachment]? = nil,
                       signer: PeerSigner = PeerSigner(), id: String = UUID().uuidString,
                       sentAt: Date = Date()) throws -> PeerEnvelope {
        try PeerEnvelope.make(Shout(text: "hi"), header: PeerHeader(kind: Shout.kind, sender: "a", senderID: device,
                                                                   key: signer.publicKey, to: me.deviceID, id: id,
                                                                   sentAt: sentAt, attachments: attachments),
                              signer: signer)
    }

    /// A message caught on the network and sent again is not taken again: a report marked
    /// handled, or a chat message deleted, stays that way. Its sender hears it was kept,
    /// as a retry after a lost answer should.
    @Test func aMessageSeenBeforeIsNotTakenAgain() async throws {
        let handled = Inbox<Shout>()
        let registry = [Shout.kind: Registration(Shout.self, maxAttachments: 0) { handled.add($0) }]
        let file = scratchFolder("seen").appendingPathComponent("Seen.json")
        let taking = intake(registry, identity: me, seen: SeenMessages(file: file, retention: 3600))
        let device = UUID().uuidString
        let signer = PeerSigner()
        let envelope = try shout(from: device, signer: signer)
        #expect(try await exchange(envelope, with: taking) == .ok)
        #expect(try await exchange(envelope, with: taking) == .ok)
        #expect(handled.all.count == 1)
        // Remembered across launches.
        let relaunched = intake(registry, identity: me, seen: SeenMessages(file: file, retention: 3600))
        #expect(try await exchange(envelope, with: relaunched) == .ok)
        #expect(handled.all.count == 1)
        // Older than what is remembered: turned down, since its id may be forgotten.
        await #expect(throws: PeerError.refused("这条消息太旧了，没有收下", code: .invalid)) {
            try await exchange(shout(from: device, signer: signer, sentAt: Date().addingTimeInterval(-7200)), with: taking)
        }
        #expect(handled.all.count == 1)
    }

    /// A message its kind turned down is not remembered, so trying it again can work.
    @Test func aMessageTurnedDownIsNotRemembered() async throws {
        let seen = SeenMessages(file: nil, retention: 3600)
        let registry = [Shout.kind: Registration(Shout.self, maxAttachments: 0) { _ in throw PeerError.invalid }]
        let envelope = try shout()
        await #expect(throws: (any Error).self) { try await exchange(envelope, with: intake(registry, seen: seen)) }
        #expect(!seen.contains(envelope.header))
    }

    @Test func onlySignedMessagesFromADevicesFirstKeyAreTaken() async throws {
        let registry = [Shout.kind: Registration(Shout.self, maxAttachments: 0) { _ in }]
        let taking = intake(registry, identity: me)
        let unsigned = try PeerEnvelope.make(Shout(text: "hi"), header: PeerHeader(kind: Shout.kind, sender: "a",
                                                                                     senderID: UUID().uuidString,
                                                                                     to: me.deviceID))
        await #expect(throws: PeerError.refused("消息没有签名或签名不对", code: .unverified)) {
            try await exchange(unsigned, with: taking)
        }
        let anonymous = try PeerEnvelope.make(Shout(text: "hi"), header: PeerHeader(kind: Shout.kind, sender: "a"))
        await #expect(throws: PeerError.refused("对方的版本太旧，请对方更新到最新版", code: .unverified)) {
            try await exchange(anonymous, with: taking)
        }
        // The first key a device signs with is kept; someone else using its id is turned down.
        let device = UUID().uuidString
        let theirs = PeerSigner()
        #expect(try await exchange(shout(from: device, signer: theirs), with: taking) == .ok)
        #expect(try await exchange(shout(from: device, signer: theirs), with: taking) == .ok)
        #expect(me.knownKey(of: device) == theirs.publicKey)
        await #expect(throws: PeerError.refused("这台设备的身份和对方之前记下的不一致", code: .unverified)) {
            try await exchange(shout(from: device), with: taking)
        }
        me.forgetKey(of: device)
        #expect(try await exchange(shout(from: device), with: taking) == .ok)
        // Signed for another device: caught and played here, it is turned down.
        let elsewhere = PeerSigner()
        let other = try PeerEnvelope.make(Shout(text: "hi"), header: PeerHeader(
            kind: Shout.kind, sender: "a", senderID: UUID().uuidString, key: elsewhere.publicKey,
            to: UUID().uuidString), signer: elsewhere)
        await #expect(throws: PeerError.refused("这条消息不是发给这台设备的", code: .unverified)) {
            try await exchange(other, with: taking)
        }
        // A device id written another way is not another device.
        let lower = try PeerEnvelope.make(Shout(text: "hi"), header: PeerHeader(
            kind: Shout.kind, sender: "a", senderID: device.lowercased(), key: elsewhere.publicKey,
            to: me.deviceID), signer: elsewhere)
        await #expect(throws: PeerError.refused(PeerError.invalid.localizedDescription, code: .invalid)) {
            try await exchange(lower, with: taking)
        }
    }

    @Test func aRegisteredKindReachesItsHandler() async throws {
        let inbox = Inbox<Shout>()
        let registry = [Shout.kind: Registration(Shout.self, maxAttachments: 0) { inbox.add($0) }]
        #expect(try await exchange(shout(), with: intake(registry)) == .ok)
        #expect(inbox.all.map(\.payload) == [Shout(text: "hi")])
    }

    @Test func aBlockedDeviceIsTurnedDown() async throws {
        me.setBlocked("0B6F3C52-6C1E-4E57-9A43-6D1B2A7F5E10", true)
        let registry = [Shout.kind: Registration(Shout.self, maxAttachments: 0) { _ in }]
        await #expect(throws: PeerError.refused("对方不接收你的消息", code: .blocked)) {
            try await exchange(shout(from: "0B6F3C52-6C1E-4E57-9A43-6D1B2A7F5E10"), with: intake(registry, identity: me))
        }
    }

    @Test func aSenderOverTodaysLimitIsTurnedDown() async throws {
        let registry = [Shout.kind: Registration(Shout.self, maxAttachments: 0) { _ in }]
        let limited = intake(registry, limits: PeerLimits(messagesPerDay: 2))
        let device = UUID().uuidString
        let signer = PeerSigner()
        _ = try await exchange(shout(from: device, signer: signer), with: limited)
        _ = try await exchange(shout(from: device, signer: signer), with: limited)
        await #expect(throws: PeerError.refused("今天发得太多了，对方暂时不收", code: .limited)) {
            try await exchange(shout(from: device, signer: signer), with: limited)
        }
        // Someone else still gets through.
        #expect(try await exchange(shout(), with: limited) == .ok)
    }

    @Test func attachmentsOverTheLimitOrCountAreTurnedDownBeforeTheyCome() async throws {
        let registry = [Shout.kind: Registration(Shout.self, maxAttachments: 1) { _ in }]
        let large = PeerAttachment(sha256: String(repeating: "a", count: 64), size: 2 << 20, mime: "image/png", role: "image")
        await #expect(throws: PeerError.refused("附件 2.1 MB 太大，对方最多收 1 MB", code: .tooLarge)) {
            try await exchange(shout(attachments: [large]), with: intake(registry))
        }
        let small = PeerAttachment(sha256: String(repeating: "b", count: 64), size: 10, mime: "image/png", role: "image")
        await #expect(throws: PeerError.refused(PeerError.invalid.localizedDescription, code: .invalid)) {
            try await exchange(shout(attachments: [small, PeerAttachment(sha256: String(repeating: "c", count: 64), size: 10,
                                                                         mime: "image/png", role: "image")]),
                               with: intake(registry))
        }
    }

    @Test func helloIsAnsweredWithTheKindsTaken() async throws {
        struct Hello: PeerPayload { static let kind = PeerKindName.hello }
        let registry = [Shout.kind: Registration(Shout.self, maxAttachments: 0) { _ in }]
        let reply = try await exchange(PeerEnvelope.make(Hello(), header: PeerHeader(kind: .hello, sender: "a")),
                                       with: intake(registry))
        #expect(reply.capabilities?.kinds == [Shout.kind])
    }

    /// One host cannot take every place, however many connections it opens.
    @Test func eachHostGetsOnlyAFewPlacesAtOnce() {
        let gate = Gate(limit: 3, perHost: 2)
        #expect(gate.enter(host: "10.0.0.9") == .entered)
        #expect(gate.enter(host: "10.0.0.9") == .entered)
        #expect(gate.enter(host: "10.0.0.9") == .hostFull)
        #expect(gate.enter(host: "10.0.0.8") == .entered)
        #expect(gate.enter(host: "10.0.0.7") == .full)
        gate.leave(host: "10.0.0.9")
        #expect(gate.enter(host: "10.0.0.9") == .entered)
    }

    /// A copy that makes up a new device id for each message still shares its host's day.
    @Test func newDeviceIdsFromOneHostShareItsDay() async throws {
        let registry = [Shout.kind: Registration(Shout.self, maxAttachments: 0) { _ in }]
        var taking = intake(registry, identity: me, limits: PeerLimits(messagesPerDay: 2))
        taking.source = "10.0.0.9"
        #expect(try await exchange(shout(), with: taking) == .ok)
        #expect(try await exchange(shout(), with: taking) == .ok)
        await #expect(throws: PeerError.refused("今天发得太多了，对方暂时不收", code: .limited)) {
            try await exchange(shout(), with: taking)
        }
        taking.source = "10.0.0.8"
        #expect(try await exchange(shout(), with: taking) == .ok)
    }

    @Test func aDayStartsTheCountAgain() {
        let tally = Tally(limits: PeerLimits(messagesPerDay: 1))
        let now = Date()
        #expect(tally.admit("a", bytes: 0, now: now))
        #expect(!tally.admit("a", bytes: 0, now: now))
        #expect(tally.admit("a", bytes: 0, now: now.addingTimeInterval(86_400)))
    }
}

/// Two messengers on this Mac, over loopback.
@MainActor
struct MessengerTests {
    private func messenger(identity: PeerIdentity = identity(), outbox: URL? = scratchFolder("outbox"),
                           lifetime: Duration = .seconds(3600), limits: PeerLimits = PeerLimits()) -> Messenger {
        Messenger(.init(serviceType: "_peerkit-test._tcp", identity: identity, attachments: scratchFolder("attachments"),
                        limits: limits, outbox: outbox, outboxLifetime: lifetime))
    }

    /// Until `messenger` lists `deviceID` through Bonjour.
    private func sees(_ messenger: Messenger, _ deviceID: String) async throws {
        for _ in 0..<250 where messenger.peer(deviceID) == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        _ = try #require(messenger.peer(deviceID))
    }

    private func ready(_ messenger: Messenger) async throws -> PeerEndpoint {
        messenger.start()
        for _ in 0..<100 {
            if messenger.status == .ready, let me = messenger.me { return me }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw PeerError.timeout
    }

    @Test func aKindGoesToItsHandlerWithItsAttachment() async throws {
        let receiver = messenger()
        let inbox = Inbox<Shout>()
        receiver.register(Shout.self, maxAttachments: 1) { inbox.add($0) }
        let target = try await ready(receiver)
        defer { receiver.stop() }

        let sender = messenger()
        let picture = Data((0..<300_000).map { UInt8($0 % 7) })
        let sha = try sender.blobs.put(picture)
        let attachment = PeerAttachment(sha256: sha, size: picture.count, mime: "image/png", role: "image")
        let header = try await sender.send(Shout(text: "看图"), to: target, attachments: [attachment])

        let got = try #require(inbox.all.first)
        #expect(got.header.id == header.id && got.payload == Shout(text: "看图"))
        #expect(try got.file(for: attachment).map { try Data(contentsOf: $0) } == picture)
        #expect(header.senderID == sender.identity.deviceID)
    }

    @Test func sendingAPictureTellsHowFarItGot() async throws {
        let receiver = messenger()
        receiver.register(Shout.self, maxAttachments: 1) { _ in }
        let target = try await ready(receiver)
        defer { receiver.stop() }

        let sender = messenger()
        let picture = Data((0..<2_000_000).map { UInt8($0 % 7) })
        let attachment = PeerAttachment(sha256: try sender.blobs.put(picture), size: picture.count, mime: "image/png",
                                        role: "image")
        let steps = Steps()
        try await sender.send(Shout(text: "看图"), to: target, attachments: [attachment]) { sent, total in
            steps.add(sent, total)
        }

        let seen = steps.all
        #expect(seen.first?.sent == 0)
        #expect(seen.count > 2)
        #expect(seen.last.map { $0.sent == $0.total && $0.total == Int64(picture.count) } == true)
        #expect(zip(seen, seen.dropFirst()).allSatisfy { $0.sent < $1.sent })
    }

    @Test func aSenderOverTodaysLimitIsTurnedDown() async throws {
        let receiver = messenger(limits: PeerLimits(messagesPerDay: 1))
        let inbox = Inbox<Shout>()
        receiver.register(Shout.self) { inbox.add($0) }
        let target = try await ready(receiver)
        defer { receiver.stop() }

        let sender = messenger()
        try await sender.send(Shout(text: "一"), to: target)
        await #expect {
            try await sender.send(Shout(text: "二"), to: target)
        } throws: { error in
            guard case PeerError.refused(_, let code) = error else { return false }
            return code == .limited
        }
        #expect(inbox.all.map(\.payload.text) == ["一"])
    }

    @Test func aMessageWaitsForAColleagueWhoIsAwayAndGoesWhenTheyAreBack() async throws {
        let theirIdentity = identity()
        let deviceID = theirIdentity.deviceID
        let outbox = scratchFolder("outbox")
        let sender = messenger(outbox: outbox)
        var settled: [String: String] = [:]
        sender.onSettled(Shout.kind) { id, error in settled[id] = error?.localizedDescription ?? "ok" }
        sender.start()
        defer { sender.stop() }
        let id = UUID().uuidString
        #expect(try await sender.post(Shout(text: "在吗"), to: deviceID, id: id) == .queued)
        #expect(sender.isQueued(id))
        // Kept on disk: a new copy of the app still has it.
        #expect(messenger(outbox: outbox).queued.map(\.id) == [id])

        let receiver = messenger(identity: theirIdentity)
        let inbox = Inbox<Shout>()
        receiver.register(Shout.self) { inbox.add($0) }
        _ = try await ready(receiver)
        defer { receiver.stop() }
        try await sees(sender, deviceID)
        for _ in 0..<250 where settled[id] == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(settled[id] == "ok")
        #expect(inbox.all.map(\.header.id) == [id])
        #expect(!sender.isQueued(id) && messenger(outbox: outbox).queued.isEmpty)

        // On the network now: it goes at once.
        #expect(try await sender.post(Shout(text: "收到"), to: deviceID) == .delivered)
        #expect(inbox.all.count == 2)
    }

    @Test func presenceReachesTheOthersWithoutARestart() async throws {
        let theirIdentity = identity()
        let them = messenger(identity: theirIdentity)
        _ = try await ready(them)
        defer { them.stop() }
        let watcher = messenger()
        watcher.start()
        defer { watcher.stop() }
        try await sees(watcher, theirIdentity.deviceID)
        #expect(watcher.peer(theirIdentity.deviceID)?.presence == nil)

        let port = them.me?.endpoint
        them.presence = { .meeting }
        them.apply()
        for _ in 0..<250 where watcher.peer(theirIdentity.deviceID)?.presence != .meeting {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(watcher.peer(theirIdentity.deviceID)?.presence == .meeting)
        #expect(them.status == .ready && them.me?.endpoint == port)
        #expect(PeerPresence(rawValue: "开会") == nil && PeerPresence(rawValue: "x y") == nil)
    }

    @Test func aMessageWaitingTooLongIsGivenUp() async throws {
        let sender = messenger(lifetime: .zero)
        var settled: [String: String] = [:]
        sender.onSettled(Shout.kind) { id, error in settled[id] = error?.localizedDescription }
        let id = UUID().uuidString
        #expect(try await sender.post(Shout(text: "在吗"), to: UUID().uuidString, id: id) == .queued)
        try await Task.sleep(for: .milliseconds(10))
        sender.flushAll()
        #expect(!sender.isQueued(id) && settled[id]?.contains("不再等待") == true)
    }

    @Test func aWaitingMessageCanBeCancelled() async throws {
        let picture = Data("picture".utf8)
        let sender = messenger()
        let sha = try sender.blobs.put(picture)
        let attachment = PeerAttachment(sha256: sha, size: picture.count, mime: "image/png", role: "image")
        let id = UUID().uuidString
        _ = try await sender.post(Shout(text: "图"), to: UUID().uuidString, attachments: [attachment], id: id)
        #expect(sender.queuedAttachments == [sha])
        sender.cancelQueued(id)
        #expect(sender.queued.isEmpty && sender.queuedAttachments.isEmpty)
    }

    @Test func aKindTheReceiverDoesNotTakeIsFoundBeforeSending() async throws {
        let receiver = messenger()
        receiver.register(Shout.self) { _ in }
        let target = try await ready(receiver)
        defer { receiver.stop() }
        let sender = messenger()
        #expect(try await sender.capabilities(of: target).kinds == [Shout.kind])
        await #expect(throws: PeerError.outdatedReceiver) { try await sender.send(Snapshot(), to: target) }
        // An older copy says nothing of its level.
        let older = PeerEndpoint(name: target.name, deviceID: target.deviceID, level: 1, endpoint: target.endpoint)
        await #expect(throws: PeerError.outdatedReceiver) { try await sender.send(Snapshot(), to: older) }
        #expect(try await sender.capabilities(of: older) == .legacy)
    }
}

/// Progress steps, as a send reports them from any thread.
private final class Steps: @unchecked Sendable {
    private let lock = NSLock()
    private var steps: [(sent: Int64, total: Int64)] = []

    func add(_ sent: Int64, _ total: Int64) { lock.withLock { steps.append((sent, total)) } }
    var all: [(sent: Int64, total: Int64)] { lock.withLock { steps } }
}
