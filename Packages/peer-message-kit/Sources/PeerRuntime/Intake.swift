import Foundation
import PeerTransport
import PeerWire

/// How much one sender may send in a day before the rest is turned down. Nobody pairs on
/// the network, so these keep one copy from filling another's disk or inbox.
public struct PeerLimits: Sendable, Equatable {
    public var messagesPerDay: Int
    public var bytesPerDay: Int64

    public init(messagesPerDay: Int = 500, bytesPerDay: Int64 = 1 << 30) {
        self.messagesPerDay = messagesPerDay
        self.bytesPerDay = bytesPerDay
    }
}

/// A message of kind `P` that arrived, with its attachments already held.
public struct PeerIncoming<P: PeerPayload>: Sendable {
    public let header: PeerHeader
    public let payload: P
    let blobs: PeerBlobStore

    public var attachments: [PeerAttachment] { header.attachments ?? [] }

    /// Where an attachment's file is kept.
    public func file(for attachment: PeerAttachment) -> URL? { blobs.url(for: attachment.sha256) }
}

/// One kind a messenger takes: how to check it before attachments come, and what to do
/// with it once they have.
struct Registration: Sendable {
    let level: Int
    let maxAttachments: Int
    let check: @Sendable (PeerEnvelope) throws -> Void
    let handle: @Sendable (PeerEnvelope, PeerBlobStore) async throws -> Void

    init<P: PeerPayload>(_ type: P.Type, maxAttachments: Int,
                         handler: @escaping @Sendable (PeerIncoming<P>) async throws -> Void) {
        level = P.level
        self.maxAttachments = maxAttachments
        check = { _ = try $0.payload(P.self) }
        handle = { envelope, blobs in
            try await handler(PeerIncoming(header: envelope.header, payload: envelope.payload(P.self), blobs: blobs))
        }
    }
}

/// The keys devices advertise now, by device id: written on the main actor as browsing
/// finds devices, read off it as messages come.
final class AdvertisedKeys: @unchecked Sendable {
    private let lock = NSLock()
    private var keys: [String: AdvertisedKey] = [:]

    func update(_ peers: [PeerEndpoint]) {
        let found = Dictionary(peers.map { ($0.deviceID, $0.advertisedKey) }, uniquingKeysWith: { first, _ in first })
        lock.withLock { keys = found }
    }

    func key(of deviceID: String) -> AdvertisedKey { lock.withLock { keys[deviceID] ?? .none } }
}

/// The receiving side of a messenger, off the main actor: it turns down what it should
/// before any attachment is fetched, then hands the message to its kind.
struct Intake: PeerReceiving {
    let registry: [PeerKindName: Registration]
    let store: PeerBlobStore
    let identity: PeerIdentity
    let maxAttachment: Int
    let capabilities: PeerCapabilities
    let tally: Tally
    let advertised: AdvertisedKeys
    let seen: SeenMessages
    /// The host the message came from, when known: the day's limits count it too, so
    /// making up device ids does not make up new days.
    var source: String?

    /// What today's limits count this message against.
    private func senders(_ header: PeerHeader) -> [String] {
        [header.senderID ?? header.sender] + (source.map { ["host \($0)"] } ?? [])
    }

    var blobs: PeerBlobStoring? { maxAttachment > 0 ? store : nil }

    func knows(_ kind: PeerKindName) -> Bool { kind == .hello || registry[kind] != nil }

    func admit(_ envelope: PeerEnvelope) async throws -> PeerReply? {
        let header = envelope.header
        if header.kind == .hello { return nil }
        guard let registration = registry[header.kind] else { throw PeerError.unsupportedKind }
        guard let device = header.senderID else {
            throw PeerError.refused("对方的版本太旧，请对方更新到最新版", code: .unverified)
        }
        guard header.to == identity.deviceID else {
            throw PeerError.refused("这条消息不是发给这台设备的", code: .unverified)
        }
        if identity.blocked.contains(device) {
            throw PeerError.refused("对方不接收你的消息", code: .blocked)
        }
        let key = try envelope.verifiedKey()
        // The device id is public, so the first key is only taken when it is the one the
        // device advertises; a device that does not advertise one keeps the old rule.
        if identity.knownKey(of: device) == nil {
            switch advertised.key(of: device) {
            case .conflicting:
                throw PeerError.refused("局域网里不止一台设备自称是对方，先不收", code: .unverified)
            case .key(let advertisedKey) where advertisedKey != key:
                throw PeerError.refused("这台设备的身份和它在局域网里广播的不一致", code: .unverified)
            default:
                break
            }
        }
        guard identity.trust(key, for: device) else {
            throw PeerError.refused("这台设备的身份和对方之前记下的不一致", code: .unverified)
        }
        // Past what is remembered, a replayed message could not be told from a new one.
        guard Date().timeIntervalSince(header.sentAt) < seen.retention else {
            throw PeerError.refused("这条消息太旧了，没有收下", code: .invalid)
        }
        if seen.contains(header) { return .ok }
        let attachments = header.attachments ?? []
        guard attachments.count <= registration.maxAttachments else { throw PeerError.invalid }
        if let large = attachments.first(where: { $0.size > maxAttachment }) {
            throw PeerError.refused("附件 \(Self.megabytes(large.size)) 太大，对方最多收 \(Self.megabytes(maxAttachment))",
                                    code: .tooLarge)
        }
        try registration.check(envelope)
        let bytes = attachments.reduce(Int64(0)) { $0 + Int64($1.size) }
        guard senders(header).allSatisfy({ tally.allows($0, bytes: bytes) }) else {
            throw PeerError.refused("今天发得太多了，对方暂时不收", code: .limited)
        }
        return nil
    }

    func keep(_ envelope: PeerEnvelope) async throws -> PeerReply {
        if envelope.header.kind == .hello { return PeerReply(error: nil, code: nil, capabilities: capabilities) }
        guard let registration = registry[envelope.header.kind] else { throw PeerError.unsupportedKind }
        // Counted once every attachment is here, kept or turned down by its kind: a try
        // that broke off on the way does not use up the day.
        let header = envelope.header
        defer {
            let bytes = (header.attachments ?? []).reduce(Int64(0)) { $0 + Int64($1.size) }
            for sender in senders(header) { tally.record(sender, bytes: bytes) }
        }
        try await registration.handle(envelope, store)
        seen.add(header)
        return .ok
    }

    static func megabytes(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}

/// What each sender sent today, in memory: a restart starts the count again.
final class Tally: @unchecked Sendable {
    private let limits: PeerLimits
    private let lock = NSLock()
    private var day = ""
    private var counts: [String: (messages: Int, bytes: Int64)] = [:]

    init(limits: PeerLimits) {
        self.limits = limits
    }

    /// Whether one more of `bytes` fits within today's limits, without counting it.
    func allows(_ sender: String, bytes: Int64, now: Date = Date()) -> Bool {
        lock.withLock {
            let sent = today(now)[sender] ?? (0, 0)
            return sent.messages < limits.messagesPerDay && sent.bytes + bytes <= limits.bytesPerDay
        }
    }

    func record(_ sender: String, bytes: Int64, now: Date = Date()) {
        lock.withLock {
            let sent = today(now)[sender] ?? (0, 0)
            counts[sender] = (sent.messages + 1, sent.bytes + bytes)
        }
    }

    /// Today's counts; a new day starts them again. Called under the lock.
    private func today(_ now: Date) -> [String: (messages: Int, bytes: Int64)] {
        let today = ISO8601DateFormatter.string(from: now, timeZone: .current, formatOptions: [.withFullDate])
        if today != day {
            day = today
            counts = [:]
        }
        return counts
    }

    /// Counts it and says whether it fits within today's limits.
    func admit(_ sender: String, bytes: Int64, now: Date = Date()) -> Bool {
        let today = ISO8601DateFormatter.string(from: now, timeZone: .current, formatOptions: [.withFullDate])
        return lock.withLock {
            if today != day {
                day = today
                counts = [:]
            }
            let sent = counts[sender] ?? (0, 0)
            guard sent.messages < limits.messagesPerDay, sent.bytes + bytes <= limits.bytesPerDay else { return false }
            counts[sender] = (sent.messages + 1, sent.bytes + bytes)
            return true
        }
    }
}

/// Connections being served at once, in all and from one host; more are turned away
/// until one ends, so one host cannot hold every place with slow connections.
final class Gate: @unchecked Sendable {
    enum Entry: Equatable {
        case entered
        /// Every place is taken.
        case full
        /// This host has all it may have.
        case hostFull
    }

    private let limit: Int
    private let perHost: Int
    private let lock = NSLock()
    private var open = 0
    private var byHost: [String: Int] = [:]

    init(limit: Int, perHost: Int) {
        self.limit = limit
        self.perHost = perHost
    }

    func enter(host: String?) -> Entry {
        lock.withLock {
            if let host, byHost[host, default: 0] >= perHost { return .hostFull }
            guard open < limit else { return .full }
            open += 1
            if let host { byHost[host, default: 0] += 1 }
            return .entered
        }
    }

    func leave(host: String?) {
        lock.withLock {
            open -= 1
            if let host { byHost[host] = byHost[host].flatMap { $0 > 1 ? $0 - 1 : nil } }
        }
    }
}
