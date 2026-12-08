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

        public init(serviceType: String, identity: PeerIdentity, attachments: URL, compatibility: [String: String] = [:], maxAttachment: Int = 20 << 20, limits: PeerLimits = PeerLimits()) {
            self.serviceType = serviceType
            self.identity = identity
            self.attachments = attachments
            self.compatibility = compatibility
            self.maxAttachment = maxAttachment
            self.limits = limits
        }
    }

    /// The protocol level this package speaks: `hello` and attachments.
    public static let level = 2
    /// Connections served at once.
    static let inboundLimit = 8
    /// Waits before each further try of a `.retry` message.
    static let retryDelays: [Duration] = [.seconds(1), .seconds(3)]

    public private(set) var status: Status = .off
    /// The others on the network, without this copy.
    public private(set) var peers: [PeerEndpoint] = []

    @ObservationIgnored public let configuration: Configuration
    @ObservationIgnored public let blobs: PeerBlobStore
    /// The app's own TXT entries, read whenever the network side (re)starts.
    @ObservationIgnored public var extras: () -> [String: String] = { [:] }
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

    private struct Advertised: Equatable {
        let enabled: Bool
        let name: String
        let avatar: String
        let extras: [String: String]
    }

    public init(_ configuration: Configuration) {
        self.configuration = configuration
        blobs = PeerBlobStore(root: configuration.attachments)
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

    /// Starts, stops or re-advertises to match the settings and `extras`.
    public func apply() {
        let identity = configuration.identity
        let wanted = Advertised(enabled: identity.isEnabled, name: identity.displayName, avatar: identity.avatar,
                                extras: extras())
        guard wanted != applied else { return }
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
                            tally: Tally(limits: configuration.limits))
        let gate = Gate(limit: Self.inboundLimit)
        let listener: PeerListener
        do {
            let advert = PeerAdvert(name: advertised.name, deviceID: deviceID, avatar: advertised.avatar,
                                    level: Self.level, extras: advertised.extras)
            listener = try PeerListener(type: configuration.serviceType, advert: advert, handler: { connection in
                guard gate.enter() else {
                    // Read what was sent first: closing on unread data resets the line,
                    // and the sender would see a broken connection rather than why.
                    _ = try? await connection.readFrame()
                    let busy = PeerReply(PeerError.refused("对方正忙，请稍后再试", code: .unavailable))
                    if let data = try? busy.encoded() { try? await connection.writeFrame(data) }
                    return
                }
                await PeerDialogue.receive(over: connection, with: intake)
                gate.leave()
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
        listener?.stop()
        browser?.stop()
        listener = nil
        browser = nil
        port = nil
        ownEndpoint = nil
        peers = []
        capabilityCache = [:]
    }

    private func found(_ endpoints: [PeerEndpoint], own deviceID: String) {
        guard browser != nil else { return }
        let others = endpoints.filter { $0.deviceID != deviceID }
        // A colleague who left may come back on another version.
        let present = Set(others.map(\.deviceID))
        capabilityCache = capabilityCache.filter { present.contains($0.key) }
        peers = others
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
        guard P.level <= peer.level else { throw PeerError.outdatedReceiver }
        if peer.level >= 2, let taken = try? await capabilities(of: peer) {
            guard taken.kinds.contains(P.kind) else { throw PeerError.outdatedReceiver }
            if let large = attachments.first(where: { $0.size > taken.maxAttachment }) {
                throw PeerError.refused("附件 \(Intake.megabytes(large.size)) 太大，对方最多收 \(Intake.megabytes(taken.maxAttachment))",
                                        code: .tooLarge)
            }
        }
        var files: [String: URL] = [:]
        for attachment in attachments {
            guard let file = blobs.url(for: attachment.sha256) else { throw PeerError.invalid }
            files[attachment.sha256] = file
        }
        let identity = configuration.identity
        let header = PeerHeader(kind: P.kind, sender: identity.displayName, avatar: identity.avatar,
                                senderID: identity.deviceID, id: id, sentAt: sentAt, attachments: attachments)
        let envelope = try PeerEnvelope.make(payload, header: header, compatibility: configuration.compatibility)
        let delays = P.delivery == .retry ? Self.retryDelays : []
        _ = try await Self.deliver(envelope, files: files, to: peer.endpoint, delays: delays, progress: progress)
        return header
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
