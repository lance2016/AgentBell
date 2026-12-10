import Foundation
import Network
import Observation
import PeerTransport
import PeerWire

/// What an app holds to talk to its copies on the local network. It advertises this
/// copy, lists the others, sends any registered kind with its attachments, and hands
/// what arrives to the kind's handler. Nothing received is acted on here: handlers decide.
@MainActor
@Observable
public final class Messenger {
    public enum Status: Equatable, Sendable {
        case off
        case starting
        case ready
        case failed(String)
    }

    public struct Configuration: Sendable {
        /// Also listed in the app's `NSBonjourServices`.
        public var serviceType: String
        public var identity: PeerIdentity
        /// Where attachments are kept.
        public var attachments: URL
        /// Fields every message carries for older copies that require them.
        public var compatibility: [String: String]
        /// The largest attachment taken; 0 takes none.
        public var maxAttachment: Int
        public var limits: PeerLimits
        /// Where messages wait for a colleague who is away; nil keeps none, and `post`
        /// cannot be used.
        public var outbox: URL?
        /// How long a message waits before it is given up.
        public var outboxLifetime: Duration
        /// Where the ids of messages kept lately are remembered, so one sent again is not
        /// taken twice; nil remembers them only while running.
        public var seen: URL?

        public init(serviceType: String, identity: PeerIdentity, attachments: URL, compatibility: [String: String] = [:],
                    maxAttachment: Int = 20 << 20, limits: PeerLimits = PeerLimits(), outbox: URL? = nil,
                    outboxLifetime: Duration = .seconds(7 * 86_400), seen: URL? = nil) {
            self.serviceType = serviceType
            self.identity = identity
            self.attachments = attachments
            self.compatibility = compatibility
            self.maxAttachment = maxAttachment
            self.limits = limits
            self.outbox = outbox
            self.outboxLifetime = outboxLifetime
            self.seen = seen
        }
    }

    /// The protocol level this package speaks: `hello` and attachments.
    public static let level = 2
    /// Connections served at once.
    static let inboundLimit = 8
    /// Of those, from one host: half, so a colleague sending a few pictures at once still
    /// gets through, and one host never holds them all.
    static let inboundPerHost = 4
    /// Waits before each further try of a `.retry` message.
    static let retryDelays: [Duration] = [.seconds(1), .seconds(3)]
    /// How often waiting messages are tried again while their receiver stays listed but
    /// could not be reached.
    static let outboxInterval: Duration = .seconds(60)

    public private(set) var status: Status = .off
    /// The others on the network, without this copy.
    public private(set) var peers: [PeerEndpoint] = []
    @ObservationIgnored private let advertisedKeys = AdvertisedKeys()
    /// Longer than a message may wait in a sender's outbox, so a late one still counts as new.
    @ObservationIgnored private lazy var seenMessages = SeenMessages(
        file: configuration.seen,
        retention: TimeInterval(configuration.outboxLifetime.components.seconds) + 86_400)
    /// Messages waiting for their receiver, oldest first.
    public private(set) var queued: [PeerQueued] = []

    @ObservationIgnored public let configuration: Configuration
    @ObservationIgnored public let blobs: PeerBlobStore
    /// The app's own TXT entries, read whenever the network side (re)starts.
    @ObservationIgnored public var extras: () -> [String: String] = { [:] }
    /// What the person is doing, read by `apply`; nil for plain online.
    @ObservationIgnored public var presence: () -> PeerPresence? = { nil }
    /// Something went wrong that the app may want to log.
    @ObservationIgnored public var log: (String) -> Void = { _ in }

    @ObservationIgnored private var registry: [PeerKindName: Registration] = [:]
    @ObservationIgnored private var listener: PeerListener?
    @ObservationIgnored private var browser: PeerBrowser?
    @ObservationIgnored private var port: UInt16?
    /// This copy as Bonjour lists it, for a message to itself.
    @ObservationIgnored private var ownEndpoint: NWEndpoint?
    @ObservationIgnored private var applied: Advertised?
    @ObservationIgnored private var capabilityCache: [String: PeerCapabilities] = [:]
    @ObservationIgnored private var observer: NSObjectProtocol?
    @ObservationIgnored private let outbox: PeerOutbox?
    @ObservationIgnored private var settled: [PeerKindName: (_ id: String, _ error: Error?) -> Void] = [:]
    /// Waiting messages being tried now, and the devices being worked through.
    @ObservationIgnored private var inFlight: Set<String> = []
    @ObservationIgnored private var flushing: Set<String> = []
    @ObservationIgnored private var outboxTimer: Task<Void, Never>?

    private struct Advertised: Equatable {
        let enabled: Bool
        let name: String
        let avatar: String
        let presence: PeerPresence?
        let extras: [String: String]
    }

    public init(_ configuration: Configuration) {
        self.configuration = configuration
        blobs = PeerBlobStore(root: configuration.attachments)
        outbox = configuration.outbox.map(PeerOutbox.init(root:))
        queued = outbox?.load() ?? []
    }

    public var identity: PeerIdentity { configuration.identity }

    // MARK: - Kinds

    /// Takes `P` from now on. Register every kind before `start`. `maxAttachments` is how
    /// many attachments one message of it may carry.
    public func register<P: PeerPayload>(_ type: P.Type, maxAttachments: Int = 0,
                                         handler: @escaping @Sendable (PeerIncoming<P>) async throws -> Void) {
        precondition(listener == nil, "register \(P.kind) before start")
        registry[P.kind] = Registration(type, maxAttachments: maxAttachments, handler: handler)
    }

    /// What this copy answers to `hello`.
    public var capabilities: PeerCapabilities {
        PeerCapabilities(level: Self.level, kinds: registry.keys.sorted { $0.rawValue < $1.rawValue },
                         maxAttachment: configuration.maxAttachment)
    }

    // MARK: - Starting

    /// Starts, and from then on follows the identity's settings.
    public func start() {
        apply()
        observer = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.apply() }
        }
    }

    /// Starts, stops or re-advertises to match the settings, `presence` and `extras`. Only
    /// a new name, avatar or switch restarts the network side; the rest is advertised in place.
    public func apply() {
        let identity = configuration.identity
        let wanted = Advertised(enabled: identity.isEnabled, name: identity.displayName, avatar: identity.avatar,
                                presence: presence(), extras: extras())
        guard wanted != applied else { return }
        if let applied, let listener, wanted.enabled, applied.enabled, wanted.name == applied.name,
           wanted.avatar == applied.avatar {
            self.applied = wanted
            listener.advertise(advert(wanted))
            return
        }
        stopNetwork()
        applied = wanted
        if wanted.enabled {
            startNetwork(wanted)
        } else {
            status = .off
        }
    }

    private func startNetwork(_ advertised: Advertised) {
        status = .starting
        let deviceID = configuration.identity.deviceID
        let intake = Intake(registry: registry, store: blobs, identity: configuration.identity,
                            maxAttachment: configuration.maxAttachment, capabilities: capabilities,
                            tally: Tally(limits: configuration.limits), advertised: advertisedKeys,
                            seen: seenMessages)
        let gate = Gate(limit: Self.inboundLimit, perHost: Self.inboundPerHost)
        let listener: PeerListener
        do {
            listener = try PeerListener(type: configuration.serviceType, advert: advert(advertised), handler: { connection in
                let host = connection.remoteHost
                switch gate.enter(host: host) {
                case .entered:
                    break
                case .hostFull:
                    // Not read from at all: the sender sees a broken connection, which a
                    // waiting message takes as "try again later".
                    return
                case .full:
                    // Read what was sent first: closing on unread data resets the line,
                    // and the sender would see a broken connection rather than why.
                    _ = try? await connection.readFrame()
                    let busy = PeerReply(PeerError.refused("对方正忙，请稍后再试", code: .unavailable))
                    if let data = try? busy.encoded() { try? await connection.writeFrame(data) }
                    return
                }
                var served = intake
                served.source = host
                await PeerDialogue.receive(over: connection, with: served)
                gate.leave(host: host)
            }, onFailure: { [weak self] reason in
                Task { @MainActor in self?.failed(reason) }
            })
        } catch {
            failed(error.localizedDescription)
            return
        }
        self.listener = listener
        Task {
            do {
                let port = try await listener.start()
                guard self.listener === listener else { return }
                self.port = port
                if status == .starting { status = .ready }
            } catch {
                guard self.listener === listener else { return }
                failed(error.localizedDescription)
            }
        }
        let browser = PeerBrowser(type: configuration.serviceType, onChange: { [weak self] found in
            Task { @MainActor in self?.found(found, own: deviceID) }
        }, onFailure: { [weak self] reason in
            Task { @MainActor in self?.failed(reason) }
        })
        browser.start()
        self.browser = browser
        outboxTimer = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: Self.outboxInterval) } catch { return }
                self?.flushAll()
            }
        }
    }

    /// Stops the network side; `start` or `apply` brings it back.
    public func stop() {
        stopNetwork()
        applied = nil
        status = .off
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }

    private func advert(_ advertised: Advertised) -> PeerAdvert {
        PeerAdvert(name: advertised.name, deviceID: configuration.identity.deviceID, avatar: advertised.avatar,
                   level: Self.level, presence: advertised.presence, publicKey: configuration.identity.signer.publicKey,
                   extras: advertised.extras)
    }

    private func stopNetwork() {
        outboxTimer?.cancel()
        outboxTimer = nil
        listener?.stop()
        browser?.stop()
        listener = nil
        browser = nil
        port = nil
        ownEndpoint = nil
        peers = []
        advertisedKeys.update([])
        capabilityCache = [:]
    }

    private func found(_ endpoints: [PeerEndpoint], own deviceID: String) {
        guard browser != nil else { return }
        let others = endpoints.filter { $0.deviceID != deviceID }
        // A colleague who left may come back on another version.
        let present = Set(others.map(\.deviceID))
        capabilityCache = capabilityCache.filter { present.contains($0.key) }
        peers = others
        advertisedKeys.update(others)
        flushAll()
        ownEndpoint = endpoints.first { $0.deviceID == deviceID }?.endpoint
        // Browsing waits while the network is down, as just after login; results again
        // mean it is back.
        if case .failed = status, port != nil, !endpoints.isEmpty { status = .ready }
    }

    private func failed(_ reason: String) {
        guard applied?.enabled == true else { return }
        log("peer network failed: \(reason)")
        status = .failed(reason)
    }

    // MARK: - Finding

    public func peer(_ deviceID: String) -> PeerEndpoint? { peers.first { $0.deviceID == deviceID } }

    /// The device now advertises a key other than the one kept for it: its messages are
    /// turned down until the user trusts it again. Someone else took its id first, or the
    /// colleague set their Mac up again.
    public func keyChanged(_ deviceID: String) -> Bool {
        guard let kept = identity.knownKey(of: deviceID), case .key(let advertised) = peer(deviceID)?.advertisedKey
        else { return false }
        return advertised != kept
    }

    /// Forgets the kept key, so the device's next message, signed with the key it
    /// advertises, is taken.
    public func trustAgain(_ deviceID: String) {
        identity.forgetKey(of: deviceID)
        log("trusting \(deviceID) again: its kept key is forgotten")
    }

    /// This copy, for a message to itself: through Bonjour once it lists itself, which
    /// also shows it can be found, else straight to its port.
    public var me: PeerEndpoint? {
        let endpoint: NWEndpoint
        if let ownEndpoint {
            endpoint = ownEndpoint
        } else if let port, let local = NWEndpoint.Port(rawValue: port) {
            endpoint = .hostPort(host: "127.0.0.1", port: local)
        } else {
            return nil
        }
        let identity = configuration.identity
        return PeerEndpoint(name: identity.displayName, deviceID: identity.deviceID, avatar: identity.avatar,
                            level: Self.level, endpoint: endpoint)
    }

    // MARK: - Sending

    /// Sends `payload` with `attachments`, which must already be in `blobs`, and returns
    /// the header it went with once the receiver kept it. A kind or level the receiver
    /// does not take is found before anything goes.
    @discardableResult
    public func send<P: PeerPayload>(_ payload: P, to peer: PeerEndpoint, attachments: [PeerAttachment] = [],
                                     id: String = UUID().uuidString, sentAt: Date = Date(),
                                     progress: (@Sendable (_ sent: Int64, _ total: Int64) -> Void)? = nil)
        async throws -> PeerHeader {
        try await check(P.kind, level: P.level, attachments: attachments, for: peer)
        let envelope = try envelope(payload, to: peer.deviceID, attachments: attachments, id: id, sentAt: sentAt)
        let delays = P.delivery == .retry ? Self.retryDelays : []
        _ = try await Self.deliver(envelope, files: files(for: attachments), to: peer.endpoint, delays: delays,
                                   progress: progress)
        return envelope.header
    }

    /// Signed by this device.
    private func envelope<P: PeerPayload>(_ payload: P, to deviceID: String, attachments: [PeerAttachment], id: String,
                                          sentAt: Date) throws -> PeerEnvelope {
        let identity = configuration.identity
        let signer = identity.signer
        let header = PeerHeader(kind: P.kind, sender: identity.displayName, avatar: identity.avatar,
                                senderID: identity.deviceID, key: signer.publicKey, to: deviceID, id: id, sentAt: sentAt,
                                attachments: attachments)
        return try PeerEnvelope.make(payload, header: header, compatibility: configuration.compatibility, signer: signer)
    }

    /// Throws, before anything goes, when `peer` does not take the kind or an attachment.
    private func check(_ kind: PeerKindName, level: Int, attachments: [PeerAttachment],
                       for peer: PeerEndpoint) async throws {
        guard level <= peer.level else { throw PeerError.outdatedReceiver }
        guard peer.level >= 2, let taken = try? await capabilities(of: peer) else { return }
        guard taken.kinds.contains(kind) else { throw PeerError.outdatedReceiver }
        if let large = attachments.first(where: { $0.size > taken.maxAttachment }) {
            throw PeerError.refused("附件 \(Intake.megabytes(large.size)) 太大，对方最多收 \(Intake.megabytes(taken.maxAttachment))",
                                    code: .tooLarge)
        }
    }

    private func files(for attachments: [PeerAttachment]) throws -> [String: URL] {
        var files: [String: URL] = [:]
        for attachment in attachments {
            guard let file = blobs.url(for: attachment.sha256) else { throw PeerError.invalid }
            files[attachment.sha256] = file
        }
        return files
    }

    // MARK: - Waiting for colleagues who are away

    /// Sends `payload` to the device now if it can, else keeps it on disk and sends it
    /// when the device is back, for up to `outboxLifetime`. Throws when the receiver
    /// turned it down; once queued, the kind's `onSettled` hears how it ended.
    @discardableResult
    public func post<P: PeerPayload>(_ payload: P, to deviceID: String, attachments: [PeerAttachment] = [],
                                     id: String = UUID().uuidString,
                                     progress: (@Sendable (_ sent: Int64, _ total: Int64) -> Void)? = nil)
        async throws -> PeerPostOutcome {
        guard let outbox else { preconditionFailure("post needs Configuration.outbox") }
        guard PeerHeader.isDeviceID(deviceID) else { throw PeerError.invalid }
        _ = try files(for: attachments)
        let envelope = try envelope(payload, to: deviceID, attachments: attachments, id: id, sentAt: Date())
        let waiting = PeerQueued(id: id, deviceID: deviceID, kind: P.kind, level: P.level, attachments: attachments,
                                 queuedAt: Date(), envelope: envelope.data)
        // Kept before it is tried: a crash on the way still sends it later, and the
        // receiver keeps a message once by its id.
        try outbox.save(waiting)
        queued = queued.filter { $0.id != id } + [waiting]
        guard let peer = peer(deviceID) else { return .queued }
        return try await attempt(waiting, to: peer, delays: Self.retryDelays, progress: progress)
    }

    /// Hears how a waiting message of `kind` ended: nil once the receiver kept it, else
    /// why it was given up.
    public func onSettled(_ kind: PeerKindName, _ handler: @escaping (_ id: String, _ error: Error?) -> Void) {
        settled[kind] = handler
    }

    public func isQueued(_ id: String) -> Bool { queued.contains { $0.id == id } }

    /// Being tried right now, so it may already have reached the receiver.
    public func isSending(_ id: String) -> Bool { inFlight.contains(id) }

    /// Stops waiting to send it, such as when the user deleted it.
    public func cancelQueued(_ id: String) {
        dequeue(id)
    }

    /// The attachments waiting messages still need, so tidying leaves them.
    public var queuedAttachments: Set<String> { Set(queued.flatMap { $0.attachments.map(\.sha256) }) }

    /// One try: kept, waiting still, or turned down (thrown, and no longer waiting).
    private func attempt(_ waiting: PeerQueued, to peer: PeerEndpoint, delays: [Duration],
                         progress: (@Sendable (Int64, Int64) -> Void)?) async throws -> PeerPostOutcome {
        inFlight.insert(waiting.id)
        defer { inFlight.remove(waiting.id) }
        do {
            try await check(waiting.kind, level: waiting.level, attachments: waiting.attachments, for: peer)
            _ = try await Self.deliver(PeerEnvelope.read(waiting.envelope) { _ in true },
                                       files: files(for: waiting.attachments), to: peer.endpoint, delays: delays,
                                       progress: progress)
            dequeue(waiting.id)
            return .delivered
        } catch let failure as PeerError where failure.isTransient {
            return .queued
        } catch {
            dequeue(waiting.id)
            throw error
        }
    }

    /// Gives up what waited too long, then works through each listed device's messages.
    func flushAll() {
        let now = Date()
        let lifetime = configuration.outboxLifetime
        for waiting in queued where now.timeIntervalSince(waiting.queuedAt) > Double(lifetime.components.seconds) {
            dequeue(waiting.id)
            settled[waiting.kind]?(waiting.id, PeerError.unreachable("对方很久都没有上线，已不再等待"))
        }
        for peer in peers where queued.contains(where: { $0.deviceID == peer.deviceID }) {
            flush(peer)
        }
    }

    /// In the order they were written; stops at the first that still cannot get through.
    private func flush(_ peer: PeerEndpoint) {
        guard !flushing.contains(peer.deviceID) else { return }
        flushing.insert(peer.deviceID)
        Task {
            defer { flushing.remove(peer.deviceID) }
            for waiting in queued where waiting.deviceID == peer.deviceID {
                guard isQueued(waiting.id), !inFlight.contains(waiting.id) else { continue }
                do {
                    guard try await attempt(waiting, to: peer, delays: [], progress: nil) == .delivered else { return }
                    settled[waiting.kind]?(waiting.id, nil)
                } catch {
                    log("a waiting \(waiting.kind) was turned down: \(error.localizedDescription)")
                    settled[waiting.kind]?(waiting.id, error)
                }
            }
        }
    }

    private func dequeue(_ id: String) {
        guard isQueued(id) else { return }
        outbox?.remove(id)
        queued.removeAll { $0.id == id }
    }

    /// What `peer` takes: from its record for an older copy, else by asking it once
    /// while it stays on the network.
    public func capabilities(of peer: PeerEndpoint) async throws -> PeerCapabilities {
        guard peer.level >= 2 else { return .legacy }
        if let known = capabilityCache[peer.deviceID] { return known }
        struct Hello: PeerPayload {
            static let kind = PeerKindName.hello
            static let level = 2
        }
        let identity = configuration.identity
        let header = PeerHeader(kind: .hello, sender: identity.displayName, avatar: identity.avatar,
                                senderID: identity.deviceID)
        let reply = try await Self.deliver(PeerEnvelope.make(Hello(), header: header), files: [:], to: peer.endpoint,
                                           delays: [], progress: nil)
        let taken = reply.capabilities ?? .legacy
        capabilityCache[peer.deviceID] = taken
        return taken
    }

    private nonisolated static func deliver(_ envelope: PeerEnvelope, files: [String: URL], to endpoint: NWEndpoint,
                                            delays: [Duration],
                                            progress: (@Sendable (Int64, Int64) -> Void)?) async throws -> PeerReply {
        var waits = delays[...]
        while true {
            let connection = PeerConnection(to: endpoint)
            do {
                let reply = try await PeerDialogue.send(envelope, files: files, over: connection, progress: progress)
                connection.cancel()
                return reply
            } catch let failure as PeerError where failure.isTransient && !waits.isEmpty {
                connection.cancel()
                try await Task.sleep(for: waits.removeFirst())
            } catch {
                connection.cancel()
                throw error
            }
        }
    }
}
