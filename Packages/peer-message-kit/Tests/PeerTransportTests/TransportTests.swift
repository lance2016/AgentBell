import Foundation
import Network
import PeerWire
import Testing
@testable import PeerTransport

struct Ping: PeerPayload {
    static let kind: PeerKindName = "ping"
    let text: String
}

final class Collector: PeerReceiving, @unchecked Sendable {
    let blobs: PeerBlobStoring? = nil
    var refusal: PeerError?
    private let lock = NSLock()
    private var texts: [String] = []
    var all: [String] { lock.withLock { texts } }

    func knows(_ kind: PeerKindName) -> Bool { kind == Ping.kind }
    func admit(_ envelope: PeerEnvelope) async throws -> PeerReply? {
        if let refusal { throw refusal }
        return nil
    }
    func keep(_ envelope: PeerEnvelope) async throws -> PeerReply {
        let ping = try envelope.payload(Ping.self)
        lock.withLock { texts.append(ping.text) }
        return .ok
    }
}

struct TransportTests {
    private static let type = "_peerkit-test._tcp"

    private func local(_ port: UInt16) -> NWEndpoint {
        .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
    }

    private func ping(_ text: String) throws -> PeerEnvelope {
        try PeerEnvelope.make(Ping(text: text), header: PeerHeader(kind: Ping.kind, sender: "a"))
    }

    private func send(_ envelope: PeerEnvelope, to port: UInt16, idle: TimeInterval = 10) async throws -> PeerReply {
        let connection = PeerConnection(to: local(port), idleTimeout: idle)
        defer { connection.cancel() }
        return try await PeerDialogue.send(envelope, over: connection)
    }

    @Test func aMessageIsHandedOverAndAcknowledged() async throws {
        let collector = Collector()
        let listener = try PeerListener(type: Self.type, advert: nil) { await PeerDialogue.receive(over: $0, with: collector) }
        defer { listener.stop() }
        let port = try await listener.start()
        #expect(try await send(ping("one"), to: port) == .ok)
        #expect(try await send(ping("two"), to: port) == .ok)
        #expect(collector.all == ["one", "two"])
    }

    @Test func theReceiversRefusalComesBack() async throws {
        let collector = Collector()
        collector.refusal = .refused("磁盘满了", code: .notSaved)
        let listener = try PeerListener(type: Self.type, advert: nil) { await PeerDialogue.receive(over: $0, with: collector) }
        defer { listener.stop() }
        let port = try await listener.start()
        await #expect(throws: PeerError.refused("磁盘满了", code: .notSaved)) { try await send(ping("x"), to: port) }
    }

    @Test func nobodyListeningIsUnreachable() async throws {
        // Take a free port, then close it.
        let listener = try PeerListener(type: Self.type, advert: nil) { _ in }
        let port = try await listener.start()
        listener.stop()
        try await Task.sleep(for: .milliseconds(100))
        do {
            _ = try await send(ping("x"), to: port, idle: 3)
            Issue.record("sending to a closed port succeeded")
        } catch let error as PeerError {
            #expect(error.isTransient)
        }
    }

    @Test func aPeerThatSaysNothingTimesOut() async throws {
        let listener = try PeerListener(type: Self.type, advert: nil) { _ in
            try? await Task.sleep(for: .seconds(5))
        }
        defer { listener.stop() }
        let port = try await listener.start()
        let started = Date()
        await #expect(throws: PeerError.timeout) { try await send(ping("x"), to: port, idle: 0.5) }
        #expect(Date().timeIntervalSince(started) < 3)
    }

    @Test func aRecordNamesItsDeviceLevelAndExtras() {
        let endpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: 1)
        let full = PeerBrowser.endpoint(name: "认真的水獭",
                                        txt: ["id": "D1", "avatar": "🦦", "pv": "2", "gitlab": "ab,cd"], at: endpoint)
        #expect(full?.deviceID == "D1" && full?.avatar == "🦦" && full?.level == 2)
        #expect(full?.extras == ["gitlab": "ab,cd"])
        // A copy from before levels says nothing: level 1. A bad avatar is dropped.
        let old = PeerBrowser.endpoint(name: "a", txt: ["id": "D2", "avatar": "x"], at: endpoint)
        #expect(old?.level == 1 && old?.avatar == nil)
        #expect(PeerBrowser.endpoint(name: "a", txt: ["avatar": "🦦"], at: endpoint) == nil)
        let advert = PeerAdvert(name: "a", deviceID: "D3", avatar: "🦦", level: 2, extras: ["gitlab": "ab"])
        #expect(advert.txt.dictionary == ["id": "D3", "avatar": "🦦", "pv": "2", "gitlab": "ab"])
        // Presence: its own key, and one that does not read is plain online.
        let busy = PeerAdvert(name: "a", deviceID: "D4", avatar: "🦦", level: 2, presence: .meeting)
        #expect(busy.txt.dictionary["st"] == "meeting")
        #expect(PeerBrowser.endpoint(name: "a", txt: ["id": "D4", "st": "meeting"], at: endpoint)?.presence == .meeting)
        #expect(PeerBrowser.endpoint(name: "a", txt: ["id": "D4", "st": "开会"], at: endpoint)?.presence == nil)
        #expect(PeerBrowser.endpoint(name: "a", txt: ["id": "D4", "st": "x"], at: endpoint)?.extras == [:])
    }

    @Test func theSigningKeyIsAdvertisedAndTwoKeysForOneDeviceConflict() {
        let endpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: 1)
        let key = PeerSigner().publicKey
        let advert = PeerAdvert(name: "a", deviceID: "D1", avatar: "🦦", level: 2, publicKey: key)
        #expect(advert.txt.dictionary["pk"] == key)
        #expect(PeerBrowser.endpoint(name: "a", txt: ["id": "D1", "pk": key], at: endpoint)?.advertisedKey == .key(key))
        // A copy from before keys were advertised, or one that is not a key, says nothing.
        #expect(PeerBrowser.endpoint(name: "a", txt: ["id": "D1"], at: endpoint)?.advertisedKey == AdvertisedKey.none)
        #expect(PeerBrowser.endpoint(name: "a", txt: ["id": "D1", "pk": "x"], at: endpoint)?.advertisedKey == AdvertisedKey.none)
        #expect(PeerBrowser.endpoint(name: "a", txt: ["id": "D1", "pk": "x"], at: endpoint)?.extras == [:])
        // One device on two interfaces is listed once; two keys under one id are a conflict.
        let one = PeerEndpoint(name: "a", deviceID: "D1", advertisedKey: .key(key), endpoint: endpoint)
        let other = PeerEndpoint(name: "a", deviceID: "D1", advertisedKey: .key(PeerSigner().publicKey), endpoint: endpoint)
        let old = PeerEndpoint(name: "a", deviceID: "D1", endpoint: endpoint)
        #expect(PeerBrowser.merged([one, one]).map(\.advertisedKey) == [.key(key)])
        #expect(PeerBrowser.merged([old, one]).map(\.advertisedKey) == [.key(key)])
        #expect(PeerBrowser.merged([one, other]).map(\.advertisedKey) == [.conflicting])
        #expect(PeerBrowser.merged([one, other, one]).map(\.advertisedKey) == [.conflicting])
    }

    @Test func namesSharedByTwoColleaguesAreToldApart() {
        let endpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: 1)
        let a = PeerEndpoint(name: "认真的水獭", deviceID: "3F7A-1", avatar: "🦦", endpoint: endpoint)
        let b = PeerEndpoint(name: "认真的水獭", deviceID: "9C2B-2", endpoint: endpoint)
        let c = PeerEndpoint(name: "李四", deviceID: "c", endpoint: endpoint)
        #expect(a.label(among: [a, b, c]) == "🦦 认真的水獭（#3F7A）")
        #expect(c.title(among: [a, b, c]) == "李四")
    }

    @Test func networkFailuresAreExplainedInPlainWords() {
        #expect(PeerError.reason(.posix(.ECONNREFUSED)).contains("没有开启接收"))
        #expect(PeerError.reason(.posix(.EHOSTUNREACH)).contains("合上了电脑"))
        #expect(PeerError.reason(.dns(PeerError.policyDenied)).contains("本地网络"))
        #expect(PeerError.reason(.dns(PeerError.noSuchRecord)).contains("离线"))
    }
}
