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

struct IntakeTests {
    private func intake(_ registry: [PeerKindName: Registration], identity: PeerIdentity = identity(),
                        limits: PeerLimits = PeerLimits(), maxAttachment: Int = 1 << 20) -> Intake {
        Intake(registry: registry, store: PeerBlobStore(root: scratchFolder("intake")), identity: identity,
               maxAttachment: maxAttachment, capabilities: PeerCapabilities(level: 2, kinds: Array(registry.keys), maxAttachment: maxAttachment),
               tally: Tally(limits: limits))
    }

    private func exchange(_ envelope: PeerEnvelope, with intake: Intake) async throws -> PeerReply {
        let (sender, receiver) = PeerPipe.pair()
        async let served: Void = PeerDialogue.receive(over: receiver, with: intake)
        do {
            let reply = try await PeerDialogue.send(envelope, over: sender)
            await served
            return reply
        } catch {
            await served
            throw error
        }
    }

    private func shout(from device: String = UUID().uuidString, attachments: [PeerAttachment]? = nil) throws -> PeerEnvelope {
        try PeerEnvelope.make(Shout(text: "hi"), header: PeerHeader(kind: Shout.kind, sender: "a", senderID: device,
                                                                   attachments: attachments))
    }

    @Test func aRegisteredKindReachesItsHandler() async throws {
        let inbox = Inbox<Shout>()
        let registry = [Shout.kind: Registration(Shout.self, maxAttachments: 0) { inbox.add($0) }]
        #expect(try await exchange(shout(), with: intake(registry)) == .ok)
        #expect(inbox.all.map(\.payload) == [Shout(text: "hi")])
    }

    @Test func aBlockedDeviceIsTurnedDown() async throws {
        let me = identity()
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
        _ = try await exchange(shout(from: device), with: limited)
        _ = try await exchange(shout(from: device), with: limited)
        await #expect(throws: PeerError.refused("今天发得太多了，对方暂时不收", code: .limited)) {
            try await exchange(shout(from: device), with: limited)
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
    private func messenger() -> Messenger {
        Messenger(.init(serviceType: "_peerkit-test._tcp", identity: identity(), attachments: scratchFolder("attachments")))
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
