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

@MainActor
struct CorePeerTests {
    @Test func aColleagueReadsAsTheCoreListsThem() throws {
        let full = try #require(Messenger.endpoint([
            "id": "D1", "name": "认真的水獭", "avatar": "🦦", "addresses": ["192.168.1.20:52000"],
            "properties": ["gitlab": "ab,cd", "st": "meeting"],
        ]))
        #expect(full.deviceID == "D1" && full.avatar == "🦦" && full.level == Messenger.level)
        #expect(full.presence == .meeting && full.extras == ["gitlab": "ab,cd"])
        #expect(Messenger.address(of: full) == "192.168.1.20:52000")
        // A bad avatar is dropped; a presence that does not read is plain online.
        let plain = try #require(Messenger.endpoint(["id": "D2", "name": "a", "avatar": "x", "properties": ["st": "开会"]]))
        #expect(plain.avatar == nil && plain.presence == nil && plain.extras == [:])
        #expect(Messenger.endpoint(["name": "a"]) == nil)
    }
}

/// Two messengers on this Mac, over loopback.
@MainActor
struct MessengerTests {
    private func messenger(identity: PeerIdentity = identity(), outbox: URL? = scratchFolder("outbox"),
                           lifetime: Duration = .seconds(3600), limits: PeerLimits = PeerLimits()) -> Messenger {
        Messenger(.init(identity: identity, attachments: scratchFolder("attachments"),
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
