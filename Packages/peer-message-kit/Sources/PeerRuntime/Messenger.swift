import Foundation
import Network
import Observation
import PeerTransport
import PeerWire

/// What an app holds to talk to its colleagues on the local network. It advertises this
/// copy, lists the others, sends any registered kind with its attachments, and hands
/// what arrives to the kind's handler. Nothing received is acted on here: handlers decide.
///
/// Underneath is the Rust core in `Packages/peer-core` (`CoreNode`): mDNS discovery, sealed and signed
/// exchanges, trust on first use and the outbox, the same on macOS, Windows and Linux.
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
        /// Kept for the app's settings; the core always advertises `_dazi._tcp`.
        public var serviceType: String
        public var identity: PeerIdentity
        /// Where attachments are kept.
        public var attachments: URL
        /// Fields every message carried for older copies; the core has no older copies.
        public var compatibility: [String: String]
        /// The largest attachment taken; 0 takes none.
        public var maxAttachment: Int
        /// What one sender may send in a day, counted by the core.
        public var limits: PeerLimits
        /// The core's folder: its keys, whom it trusts, the messages it kept and those
        /// waiting for a colleague who is away. Nil keeps it in a temporary folder.
        public var outbox: URL?
        /// How long a message waits before it is given up.
        public var outboxLifetime: Duration
        /// Unused: the core remembers what it kept in its own folder.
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

    /// The protocol level every copy on the core speaks: `hello` and attachments.
    public static let level = 2
    /// Connections served at once.
    static let inboundLimit = 8
    /// Of those, from one host.
    static let inboundPerHost = 4
    /// The TXT key for what the person is doing.
    static let presenceKey = PeerAdvert.presenceKey
    /// TXT keys the core writes itself, or this messenger does.
    static let reservedKeys: Set<String> = ["id", "name", "pv", "avatar", presenceKey]

    public private(set) var status: Status = .off
    /// The others on the network, without this copy.
    public private(set) var peers: [PeerEndpoint] = []
    /// Messages waiting for their receiver, oldest first.
    public private(set) var queued: [PeerQueued] = []

    @ObservationIgnored public let configuration: Configuration
    @ObservationIgnored public let blobs: PeerBlobStore
    /// The app's own TXT entries, read whenever the profile is applied.
    @ObservationIgnored public var extras: () -> [String: String] = { [:] }
    /// What the person is doing, read by `apply`; nil for plain online.
    @ObservationIgnored public var presence: () -> PeerPresence? = { nil }
    /// Something went wrong that the app may want to log.
    @ObservationIgnored public var log: (String) -> Void = { _ in }

    @ObservationIgnored private var registry: [PeerKindName: CoreRegistration] = [:]
    @ObservationIgnored private let bridge: CoreBridge
    @ObservationIgnored private var core: CoreNode?
    @ObservationIgnored private var port: UInt16?
    @ObservationIgnored private var applied: Advertised?
    @ObservationIgnored private var observer: NSObjectProtocol?
    @ObservationIgnored private var settled: [PeerKindName: (_ id: String, _ error: Error?) -> Void] = [:]
    /// Bumped on each start and stop, so a start that finishes late knows it is stale.
    @ObservationIgnored private var generation = 0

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
        bridge = CoreBridge(identity: configuration.identity, blobs: blobs)
        bridge.listen { [weak self] json in
            Task { @MainActor in self?.handle(CoreNode.object(json) ?? [:]) }
        }
        refreshQueued()
    }

    public var identity: PeerIdentity { configuration.identity }

    // MARK: - Kinds

    /// Takes `P` from now on. Register every kind before `start`. `maxAttachments` is how
    /// many attachments one message of it may carry.
    public func register<P: PeerPayload>(_ type: P.Type, maxAttachments: Int = 0,
                                         handler: @escaping @Sendable (PeerIncoming<P>) async throws -> Void) {
        precondition(port == nil, "register \(P.kind) before start")
        registry[P.kind] = CoreRegistration(type, maxAttachments: maxAttachments, handler: handler)
    }

    /// What this copy takes.
    public var capabilities: PeerCapabilities {
        PeerCapabilities(level: Self.level, kinds: registry.keys.sorted { $0.rawValue < $1.rawValue },
                         maxAttachment: configuration.maxAttachment)
    }

    // MARK: - Starting

    /// Starts, and from then on follows the identity's settings.
    public func start() {
        apply()
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.apply() }
        }
    }

    /// Starts, stops or re-advertises to match the settings, `presence` and `extras`.
    public func apply() {
        let identity = configuration.identity
        let wanted = Advertised(enabled: identity.isEnabled, name: identity.displayName, avatar: identity.avatar,
                                presence: presence(), extras: extras())
        guard wanted != applied else { return }
        let wasOn = applied?.enabled == true
        applied = wanted
        guard wanted.enabled else {
            stopNetwork()
            status = .off
            return
        }
        if wasOn, let core {
            do {
                try core.call(["op": "setProfile"].merging(profile(wanted)) { $1 })
            } catch {
                log("peer profile not applied: \(error.localizedDescription)")
            }
            return
        }
        startNetwork(wanted)
    }

    private func startNetwork(_ wanted: Advertised) {
        status = .starting
        generation += 1
        let started = generation
        bridge.registry = registry
        let core: CoreNode
        do {
            core = try openCore()
            try core.call(["op": "setKinds", "kinds": registry.keys.map(\.rawValue).sorted()])
            try core.call(["op": "setProfile"].merging(profile(wanted)) { $1 })
        } catch {
            failed(error.localizedDescription)
            return
        }
        Task {
            do {
                let answer = try await core.send(CoreNode.text(["op": "start"])) as? [String: Any]
                guard started == generation else { return }
                port = (answer?["port"] as? Int).flatMap(UInt16.init(exactly:))
                status = .ready
                refreshPeers()
            } catch {
                guard started == generation else { return }
                failed(error.localizedDescription)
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

    private func stopNetwork() {
        generation += 1
        if let core, status != .off {
            Task.detached { _ = try? core.call(["op": "stop"]) }
            // A stopped core cannot start again: the next start opens a new one.
            self.core = nil
        }
        port = nil
        peers = []
    }

    /// The core for this messenger, opened the first time it is needed: before `start`,
    /// it already sends into the outbox.
    private func openCore() throws -> CoreNode {
        if let core { return core }
        let identity = configuration.identity
        let root = configuration.outbox ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("peer-core-\(identity.deviceID)", isDirectory: true)
        let config: [String: Any] = [
            "root": root.path,
            "blobs": configuration.attachments.path,
            "deviceId": identity.deviceID,
            "maxAttachment": configuration.maxAttachment,
            "outboxLifetime": Double(configuration.outboxLifetime.components.seconds),
            "kinds": registry.keys.map(\.rawValue).sorted(),
            "profile": profile(Advertised(enabled: true, name: identity.displayName, avatar: identity.avatar,
                                          presence: nil, extras: [:])),
            "limits": ["messagesPerDay": configuration.limits.messagesPerDay,
                       "bytesPerDay": configuration.limits.bytesPerDay],
        ]
        let core = try CoreNode(config: config, bridge: bridge)
        self.core = core
        return core
    }

    private func profile(_ advertised: Advertised) -> [String: Any] {
        var extras = advertised.extras.filter { !Self.reservedKeys.contains($0.key) }
        extras[Self.presenceKey] = advertised.presence?.rawValue
        return ["name": advertised.name, "avatar": advertised.avatar, "extras": extras]
    }

    private func failed(_ reason: String) {
        log("peer network failed: \(reason)")
        status = .failed(reason)
    }

    // MARK: - What the core reports

    private func handle(_ event: [String: Any]) {
        switch event["event"] as? String {
        case "peers":
            guard port != nil else { return }
            peers = (event["peers"] as? [[String: Any]] ?? []).compactMap(Self.endpoint)
                .filter { $0.deviceID != identity.deviceID }
        case "settled":
            guard let id = event["id"] as? String, let kind = event["kind"] as? String else { return }
            settle(id: id, kind: PeerKindName(rawValue: kind), error: event["error"] as? String)
        case "problem":
            log("peer core: \(event["message"] as? String ?? "")")
        default:
            break
        }
    }

    /// Tells the kind how a waiting message ended, once: the core reports it as an event,
    /// and `flushAll` as its answer.
    private func settle(id: String, kind: PeerKindName, error: String?) {
        guard isQueued(id) else { return }
        queued.removeAll { $0.id == id }
        if let error { log("a waiting \(kind) was given up: \(error)") }
        settled[kind]?(id, error.map { PeerError.refused($0) })
    }

    private func refreshPeers() {
        guard let core, let list = (try? core.call(["op": "peers"])) as? [[String: Any]] else { return }
        peers = list.compactMap(Self.endpoint).filter { $0.deviceID != identity.deviceID }
    }

    private func refreshQueued() {
        guard let list = (try? openCore().call(["op": "queued"])) as? [[String: Any]] else { return }
        queued = list.compactMap { item in
            guard let id = item["id"] as? String, let to = item["to"] as? String, let kind = item["kind"] as? String
            else { return nil }
            let attachments = (item["attachments"] as? [[String: Any]] ?? []).compactMap(CoreBridge.attachment)
            let queuedAt = (item["queuedAt"] as? String).flatMap(ISO8601DateFormatter().date(from:)) ?? Date()
            return PeerQueued(id: id, deviceID: to, kind: PeerKindName(rawValue: kind), level: Self.level,
                              attachments: attachments, queuedAt: queuedAt, envelope: Data())
        }
    }

    static func endpoint(_ fields: [String: Any]) -> PeerEndpoint? {
        guard let id = fields["id"] as? String, let name = fields["name"] as? String else { return nil }
        var extras = fields["properties"] as? [String: String] ?? [:]
        let presence = extras.removeValue(forKey: presenceKey).flatMap(PeerPresence.init(rawValue:))
        // The core connects by device id; the endpoint only says where it was seen.
        let address = (fields["addresses"] as? [String])?.first.flatMap(hostPort)
            ?? .hostPort(host: "127.0.0.1", port: 9)
        return PeerEndpoint(name: name, deviceID: id, avatar: (fields["avatar"] as? String).flatMap(PeerProfile.avatar),
                            level: level, presence: presence, extras: extras, endpoint: address)
    }

    /// `host:port`, for the core to try when it has not seen the device itself.
    static func address(of peer: PeerEndpoint) -> String? {
        guard case .hostPort(let host, let port) = peer.endpoint else { return nil }
        return "\(host):\(port.rawValue)"
    }

    private static func hostPort(_ text: String) -> NWEndpoint? {
        guard let colon = text.lastIndex(of: ":"),
              let port = NWEndpoint.Port(String(text[text.index(after: colon)...]))
        else { return nil }
        return .hostPort(host: NWEndpoint.Host(String(text[..<colon])), port: port)
    }

    // MARK: - Finding

    public func peer(_ deviceID: String) -> PeerEndpoint? { peers.first { $0.deviceID == deviceID } }

    /// The device last showed another key than the one kept for it: its messages are
    /// turned down until the user trusts it again. Someone else took its id first, or the
    /// colleague set their computer up again.
    public func keyChanged(_ deviceID: String) -> Bool {
        (try? core?.call(["op": "keyChanged", "id": deviceID])) as? Bool ?? false
    }

    /// Forgets the kept key, so the device's next key is taken.
    public func trustAgain(_ deviceID: String) {
        _ = try? openCore().call(["op": "trustAgain", "id": deviceID])
        identity.forgetKey(of: deviceID)
        log("trusting \(deviceID) again: its kept key is forgotten")
    }

    /// This copy, for a message to itself, once it takes messages.
    public var me: PeerEndpoint? {
        guard let port, let local = NWEndpoint.Port(rawValue: port) else { return nil }
        let identity = configuration.identity
        return PeerEndpoint(name: identity.displayName, deviceID: identity.deviceID, avatar: identity.avatar,
                            level: Self.level, endpoint: .hostPort(host: "127.0.0.1", port: local))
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
        guard P.level <= peer.level else { throw PeerError.outdatedReceiver }
        _ = try files(for: attachments)
        var request = try sendRequest(payload, to: peer.deviceID, attachments: attachments, id: id,
                                      delivery: P.delivery == .once ? "once" : "retry")
        request["address"] = Self.address(of: peer)
        try await sending(request, id: id, attachments: attachments, progress: progress)
        return header(P.kind, to: peer.deviceID, attachments: attachments, id: id, sentAt: sentAt)
    }

    private func sendRequest<P: PeerPayload>(_ payload: P, to deviceID: String, attachments: [PeerAttachment],
                                             id: String, delivery: String) throws -> [String: Any] {
        guard let body = try JSONSerialization.jsonObject(with: PeerJSON.encoder.encode(payload)) as? [String: Any]
        else { throw PeerError.invalid }
        return ["op": "send", "to": deviceID, "id": id, "kind": P.kind.rawValue, "body": body,
                "attachments": attachments.map(CoreBridge.fields), "delivery": delivery]
    }

    /// Hands the request to the core, telling `progress` how far the attachments got:
    /// nothing sent yet, then as the core reports.
    private func sending(_ request: [String: Any], id: String, attachments: [PeerAttachment],
                         progress: (@Sendable (Int64, Int64) -> Void)?) async throws -> Any? {
        let core = try openCore()
        if let progress {
            progress(0, Int64(attachments.reduce(0) { $0 + $1.size }))
            bridge.watch(id, progress)
        }
        defer { bridge.unwatch(id) }
        return try await core.send(CoreNode.text(request))
    }

    /// The header as the receiver reads it.
    private func header(_ kind: PeerKindName, to deviceID: String, attachments: [PeerAttachment], id: String,
                        sentAt: Date) -> PeerHeader {
        let identity = configuration.identity
        return PeerHeader(kind: kind, sender: identity.displayName, avatar: identity.avatar,
                          senderID: identity.deviceID, to: deviceID, id: id, sentAt: sentAt, attachments: attachments)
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
        guard PeerHeader.isDeviceID(deviceID) else { throw PeerError.invalid }
        _ = try files(for: attachments)
        var request = try sendRequest(payload, to: deviceID, attachments: attachments, id: id, delivery: "queue")
        request["address"] = peer(deviceID).flatMap(Self.address)
        let answer = try await sending(request, id: id, attachments: attachments, progress: progress) as? [String: Any]
        refreshQueued()
        return answer?["sent"] as? String == "delivered" ? .delivered : .queued
    }

    /// Hears how a waiting message of `kind` ended: nil once the receiver kept it, else
    /// why it was given up.
    public func onSettled(_ kind: PeerKindName, _ handler: @escaping (_ id: String, _ error: Error?) -> Void) {
        settled[kind] = handler
    }

    public func isQueued(_ id: String) -> Bool { queued.contains { $0.id == id } }

    /// Being tried right now, so it may already have reached the receiver.
    public func isSending(_ id: String) -> Bool {
        (try? core?.call(["op": "isSending", "id": id])) as? Bool ?? false
    }

    /// Stops waiting to send it, such as when the user deleted it.
    public func cancelQueued(_ id: String) {
        _ = try? openCore().call(["op": "cancel", "id": id])
        refreshQueued()
    }

    /// The attachments waiting messages still need, so tidying leaves them.
    public var queuedAttachments: Set<String> { Set(queued.flatMap { $0.attachments.map(\.sha256) }) }

    /// Gives up what waited too long, then tries what waits for whoever is online. The
    /// core does this every minute and when a colleague appears; this is for now.
    func flushAll() {
        guard let list = (try? openCore().call(["op": "flush"])) as? [[String: Any]] else { return }
        for item in list {
            guard let id = item["id"] as? String, let kind = item["kind"] as? String else { continue }
            settle(id: id, kind: PeerKindName(rawValue: kind), error: item["error"] as? String)
        }
        refreshQueued()
    }

    /// What `peer` takes, from its card.
    public func capabilities(of peer: PeerEndpoint) async throws -> PeerCapabilities {
        guard peer.level >= 2 else { return .legacy }
        var fields: [String: Any] = ["op": "capabilities", "id": peer.deviceID]
        fields["address"] = Self.address(of: peer)
        let request = CoreNode.text(fields)
        let answer = try await openCore().send(request) as? [String: Any]
        let kinds = (answer?["kinds"] as? [String] ?? []).map(PeerKindName.init(rawValue:))
        return PeerCapabilities(level: Self.level, kinds: kinds, maxAttachment: answer?["maxAttachment"] as? Int ?? 0)
    }
}
