import Foundation
import Network
import PeerWire

/// How an app shows itself on the network: its Bonjour service type, which it also lists
/// in `NSBonjourServices`, and what goes in its TXT record.
public struct PeerAdvert: Sendable, Equatable {
    /// TXT keys this package writes; an app's own keys go in `extras`.
    public static let deviceKey = "id"
    public static let avatarKey = "avatar"
    /// The protocol level, absent from copies before `hello`, which are level 1.
    public static let levelKey = "pv"
    /// What the person is doing; absent for plain online.
    public static let presenceKey = "st"
    /// The device's signing key, so a first message can be checked against it.
    public static let publicKeyKey = "pk"
    static let ownKeys: Set<String> = [deviceKey, avatarKey, levelKey, presenceKey, publicKeyKey]

    public let name: String
    public let deviceID: String
    public let avatar: String
    public let level: Int
    public let presence: PeerPresence?
    /// Base64 of the device's signing key.
    public let publicKey: String?
    /// Up to an app, such as digests that recognise a colleague. Each key and value
    /// together stay under 255 bytes.
    public let extras: [String: String]

    public init(name: String, deviceID: String, avatar: String, level: Int, presence: PeerPresence? = nil,
                publicKey: String? = nil, extras: [String: String] = [:]) {
        precondition(Self.ownKeys.isDisjoint(with: extras.keys), "an extra TXT key reuses one of the package's")
        self.name = name
        self.deviceID = deviceID
        self.avatar = avatar
        self.level = level
        self.presence = presence
        self.publicKey = publicKey
        self.extras = extras
    }

    var txt: NWTXTRecord {
        var entries = extras
        entries[Self.deviceKey] = deviceID
        entries[Self.avatarKey] = avatar
        entries[Self.levelKey] = String(level)
        entries[Self.presenceKey] = presence?.rawValue
        entries[Self.publicKeyKey] = publicKey
        return NWTXTRecord(entries)
    }
}

/// The signing key a device advertises. Bonjour is not authenticated, so this only
/// narrows who can claim a device first: someone has to advertise it alone, and the
/// device itself, when it is on, shows up as a conflict.
public enum AdvertisedKey: Sendable, Equatable {
    /// Not advertised: a copy from before keys were advertised.
    case none
    case key(String)
    /// Two adverts under one device id carry different keys.
    case conflicting
}

/// A copy on the network with receiving on.
public struct PeerEndpoint: Sendable, Equatable, Identifiable {
    public let name: String
    public let deviceID: String
    /// Their avatar emoji, when they have one.
    public let avatar: String?
    /// Their protocol level: 1 when they do not say.
    public let level: Int
    /// Nil for plain online.
    public let presence: PeerPresence?
    public let advertisedKey: AdvertisedKey
    /// Their app's own TXT entries.
    public let extras: [String: String]
    public let endpoint: NWEndpoint
    public var id: String { deviceID }

    public init(name: String, deviceID: String, avatar: String? = nil, level: Int = 1, presence: PeerPresence? = nil,
                advertisedKey: AdvertisedKey = .none, extras: [String: String] = [:], endpoint: NWEndpoint) {
        self.name = name
        self.deviceID = deviceID
        self.avatar = avatar
        self.level = level
        self.presence = presence
        self.advertisedKey = advertisedKey
        self.extras = extras
        self.endpoint = endpoint
    }

    func withAdvertisedKey(_ key: AdvertisedKey) -> PeerEndpoint {
        PeerEndpoint(name: name, deviceID: deviceID, avatar: avatar, level: level, presence: presence,
                     advertisedKey: key, extras: extras, endpoint: endpoint)
    }

    /// The name, with the start of its device id after it when another colleague has
    /// the same name.
    public func title(among peers: [PeerEndpoint]) -> String {
        guard peers.contains(where: { $0.id != id && $0.name == name }) else { return name }
        return "\(name)（#\(deviceID.prefix(4))）"
    }

    /// The avatar, then the title.
    public func label(among peers: [PeerEndpoint]) -> String {
        [avatar, title(among: peers)].compactMap { $0 }.joined(separator: " ")
    }
}

/// Lists the copies advertising `type` on the local network, one per device.
public final class PeerBrowser: @unchecked Sendable {
    private let browser: NWBrowser
    private let queue = DispatchQueue(label: "PeerBrowser")

    public init(type: String, onChange: @escaping @Sendable ([PeerEndpoint]) -> Void,
                onFailure: @escaping @Sendable (String) -> Void) {
        browser = NWBrowser(for: .bonjourWithTXTRecord(type: type, domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { results, _ in onChange(Self.peers(in: results)) }
        browser.stateUpdateHandler = { state in
            switch state {
            case .failed(let error), .waiting(let error): onFailure(PeerError.reason(error))
            default: break
            }
        }
    }

    public func start() {
        browser.start(queue: queue)
    }

    public func stop() {
        browser.cancel()
    }

    static func peers(in results: Set<NWBrowser.Result>) -> [PeerEndpoint] {
        merged(results.compactMap { result -> PeerEndpoint? in
            guard case .service(let name, _, _, _) = result.endpoint,
                  case .bonjour(let txt) = result.metadata else { return nil }
            return endpoint(name: name, txt: txt.dictionary, at: result.endpoint)
        })
    }

    /// A device on several interfaces is listed once; when its adverts carry different
    /// keys, its key is `.conflicting`.
    static func merged(_ endpoints: [PeerEndpoint]) -> [PeerEndpoint] {
        var byDevice: [String: PeerEndpoint] = [:]
        var order: [String] = []
        for found in endpoints {
            guard let kept = byDevice[found.deviceID] else {
                byDevice[found.deviceID] = found
                order.append(found.deviceID)
                continue
            }
            switch (kept.advertisedKey, found.advertisedKey) {
            case (.none, .key), (.key, .conflicting):
                byDevice[found.deviceID] = kept.withAdvertisedKey(found.advertisedKey)
            case (.key(let a), .key(let b)) where a != b:
                byDevice[found.deviceID] = kept.withAdvertisedKey(.conflicting)
            default:
                break
            }
        }
        return order.compactMap { byDevice[$0] }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Nil without a device id.
    static func endpoint(name: String, txt: [String: String], at endpoint: NWEndpoint) -> PeerEndpoint? {
        guard let raw = txt[PeerAdvert.deviceKey], !raw.isEmpty else { return nil }
        // One way of writing a device id, as headers carry it.
        let id = UUID(uuidString: raw)?.uuidString ?? raw
        let level = txt[PeerAdvert.levelKey].flatMap(Int.init).map { max(1, $0) } ?? 1
        let key = txt[PeerAdvert.publicKeyKey].flatMap { PeerSigner.isPublicKey($0) ? AdvertisedKey.key($0) : nil } ?? .none
        return PeerEndpoint(name: name, deviceID: id, avatar: txt[PeerAdvert.avatarKey].flatMap(PeerProfile.avatar),
                            level: level, presence: txt[PeerAdvert.presenceKey].flatMap(PeerPresence.init(rawValue:)),
                            advertisedKey: key, extras: txt.filter { !PeerAdvert.ownKeys.contains($0.key) }, endpoint: endpoint)
    }
}

/// Accepts connections and hands each to `handler`, which reads and writes its frames;
/// the connection closes once the handler returns.
public final class PeerListener: @unchecked Sendable {
    public typealias Handler = @Sendable (PeerConnection) async -> Void

    /// A connection where nothing moves for this long is closed.
    public static let idleTimeout: TimeInterval = 15

    private let listener: NWListener
    private let type: String
    private let queue = DispatchQueue(label: "PeerListener")
    private let handler: Handler
    /// It failed after it was ready, such as when the network went away.
    private let onFailure: @Sendable (String) -> Void

    /// Without `advert` it listens without advertising, as tests do.
    public init(type: String, advert: PeerAdvert?, handler: @escaping Handler,
                onFailure: @escaping @Sendable (String) -> Void = { _ in }) throws {
        listener = try NWListener(using: .tcp)
        self.type = type
        if let advert {
            listener.service = NWListener.Service(name: advert.name, type: type, domain: nil, txtRecord: advert.txt)
        }
        self.handler = handler
        self.onFailure = onFailure
    }

    /// Returns its port once it accepts connections.
    public func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<UInt16, Error>) in
            let once = ResumeOnce(continuation)
            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    once.resume(returning: self?.listener.port?.rawValue ?? 0)
                case .failed(let error), .waiting(let error):
                    if !once.resume(throwing: PeerError.unreachable(PeerError.reason(error))) {
                        self?.onFailure(PeerError.reason(error))
                    }
                case .cancelled:
                    once.resume(throwing: CancellationError())
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in self?.serve(connection) }
            listener.start(queue: queue)
        }
    }

    public func stop() {
        listener.cancel()
    }

    /// Advertises `advert` from now on, on the same port: a TXT change, such as presence,
    /// reaches the others without closing anything.
    public func advertise(_ advert: PeerAdvert) {
        listener.service = NWListener.Service(name: advert.name, type: type, domain: nil, txtRecord: advert.txt)
    }

    private func serve(_ connection: NWConnection) {
        let peer = PeerConnection(connection, idleTimeout: Self.idleTimeout, label: "peer receive")
        peer.start()
        let handler = handler
        Task {
            await handler(peer)
            peer.cancel()
        }
    }
}

/// A continuation that state handlers may try to resume more than once.
private final class ResumeOnce<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Error>?

    init(_ continuation: CheckedContinuation<Value, Error>) {
        self.continuation = continuation
    }

    /// Whether this call resumed it.
    @discardableResult
    func resume(returning value: Value) -> Bool {
        take()?.resume(returning: value) != nil
    }

    @discardableResult
    func resume(throwing error: Error) -> Bool {
        take()?.resume(throwing: error) != nil
    }

    private func take() -> CheckedContinuation<Value, Error>? {
        lock.withLock {
            defer { continuation = nil }
            return continuation
        }
    }
}
