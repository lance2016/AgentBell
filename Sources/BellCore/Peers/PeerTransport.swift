import Foundation
import Network

/// AgentBell's Bonjour service, as listed in the app's `NSBonjourServices`.
public enum PeerBonjour {
    public static let type = "_agentbell._tcp"
    /// The TXT key that carries the device id, so a copy can leave itself out.
    static let deviceKey = "id"
    /// The user's avatar emoji.
    static let avatarKey = "avatar"
    /// Digests of the user's GitLab usernames (`PeerProfile.digest`), comma separated,
    /// so an MR's people can be found whatever display name they chose.
    static let gitlabKey = "gitlab"
}

/// A copy of AgentBell on the network with receiving on.
public struct PeerEndpoint: Sendable, Equatable, Identifiable {
    public let name: String
    public let deviceID: String
    /// Their avatar emoji, when they have one.
    public let avatar: String?
    /// Digests of their GitLab usernames, once their copy has asked GitLab.
    public let gitlabDigests: [String]
    public let endpoint: NWEndpoint
    public var id: String { deviceID }

    public init(name: String, deviceID: String, avatar: String? = nil, gitlabDigests: [String] = [],
                endpoint: NWEndpoint) {
        self.name = name
        self.deviceID = deviceID
        self.avatar = avatar
        self.gitlabDigests = gitlabDigests
        self.endpoint = endpoint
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

    /// Whether this colleague is a person written the way report headers write an MR's
    /// author, `name（username）` or `username`: by their GitLab username, else by their
    /// display name.
    public func isPerson(_ author: String?) -> Bool {
        guard let author else { return false }
        var names = [author]
        if author.hasSuffix("）"), let open = author.range(of: "（") {
            names = [String(author[..<open.lowerBound]), String(author[open.upperBound...].dropLast())]
        }
        let wanted = Set(names.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty })
        if wanted.contains(name.trimmingCharacters(in: .whitespaces).lowercased()) { return true }
        let digests = Set(wanted.map { PeerProfile.digest(gitLabUsername: $0) })
        return gitlabDigests.contains(where: digests.contains)
    }
}

// MARK: - Receiving

/// Accepts connections, reads one message from each, hands it to `handler` on the
/// listener's queue and answers with whether it was kept.
public final class PeerListener: @unchecked Sendable {
    public typealias Handler = @Sendable (PeerMessage) async throws -> Void

    /// A connection that sends nothing is closed after this long.
    static let readTimeout: TimeInterval = 15

    private let listener: NWListener
    private let queue = DispatchQueue(label: "AgentBell peer listener")
    private let handler: Handler
    /// It failed after it was ready, such as when the network went away.
    private let onFailure: @Sendable (String) -> Void

    /// Without `service` it listens without advertising, as the tests do.
    /// `gitlab` holds digests, never usernames.
    public init(service: (name: String, deviceID: String, avatar: String, gitlab: [String])?, handler: @escaping Handler,
                onFailure: @escaping @Sendable (String) -> Void = { _ in }) throws {
        listener = try NWListener(using: .tcp)
        if let service {
            listener.service = NWListener.Service(
                name: service.name, type: PeerBonjour.type, domain: nil,
                txtRecord: NWTXTRecord([PeerBonjour.deviceKey: service.deviceID, PeerBonjour.avatarKey: service.avatar,
                                        PeerBonjour.gitlabKey: service.gitlab.joined(separator: ",")]))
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

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + Self.readTimeout) { connection.cancel() }
        let handler = handler
        Task {
            let reply: PeerReply
            do {
                try await handler(PeerMessage.decode(await PeerWire.readFrame(from: connection)))
                reply = .ok
            } catch let failure as PeerError {
                reply = PeerReply(failure)
            } catch {
                reply = PeerReply(error: error.localizedDescription, code: nil)
            }
            if let data = try? reply.encoded() { try? await PeerWire.writeFrame(data, to: connection) }
            connection.cancel()
        }
    }
}

// MARK: - Sending

public enum PeerClient {
    /// Returns once the receiver has kept the message; throws why it did not.
    public static func send(_ message: PeerMessage, to endpoint: NWEndpoint,
                            timeout: TimeInterval = 10) async throws {
        let body = try message.encoded()
        let connection = NWConnection(to: endpoint, using: .tcp)
        let queue = DispatchQueue(label: "AgentBell peer send")
        let trouble = Trouble()
        // A refused or unresolvable peer waits for the network to change; stop there.
        connection.stateUpdateHandler = { state in
            if case .waiting(let error) = state {
                trouble.set(.unreachable(PeerError.reason(error)))
                connection.cancel()
            } else if case .failed(let error) = state {
                trouble.set(.unreachable(PeerError.reason(error)))
            }
        }
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + timeout) {
            trouble.set(.timeout)
            connection.cancel()
        }
        defer { connection.cancel() }
        let reply: PeerReply
        do {
            try await PeerWire.writeFrame(body, to: connection)
            reply = try PeerReply.decode(await PeerWire.readFrame(from: connection))
        } catch {
            throw trouble.value ?? error
        }
        if let error = reply.error { throw PeerError.refused(error, code: reply.refusal) }
    }

    /// The first thing that went wrong with the connection, which explains a later
    /// "cancelled" better than the cancel does.
    private final class Trouble: @unchecked Sendable {
        private let lock = NSLock()
        private var first: PeerError?

        var value: PeerError? { lock.withLock { first } }

        func set(_ error: PeerError) {
            lock.withLock { if first == nil { first = error } }
        }
    }
}

// MARK: - Finding others

/// Lists the copies of AgentBell advertising on the local network, one per device.
public final class PeerBrowser: @unchecked Sendable {
    private let browser: NWBrowser
    private let queue = DispatchQueue(label: "AgentBell peer browser")

    public init(onChange: @escaping @Sendable ([PeerEndpoint]) -> Void,
                onFailure: @escaping @Sendable (String) -> Void) {
        browser = NWBrowser(for: .bonjourWithTXTRecord(type: PeerBonjour.type, domain: nil), using: .tcp)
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

    /// A device on several interfaces is listed once.
    static func peers(in results: Set<NWBrowser.Result>) -> [PeerEndpoint] {
        var seen: Set<String> = []
        return results.compactMap { result -> PeerEndpoint? in
            guard case .service(let name, _, _, _) = result.endpoint,
                  case .bonjour(let txt) = result.metadata,
                  let id = txt[PeerBonjour.deviceKey], !id.isEmpty,
                  seen.insert(id).inserted else { return nil }
            let gitlab = (txt[PeerBonjour.gitlabKey] ?? "").split(separator: ",").map(String.init)
            return PeerEndpoint(name: name, deviceID: id, avatar: txt[PeerBonjour.avatarKey].flatMap(PeerProfile.avatar),
                                gitlabDigests: gitlab, endpoint: result.endpoint)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

// MARK: - Explaining failures

extension PeerError {
    /// What a network failure means for the person sending, with what to do about it.
    public static func reason(_ error: NWError) -> String {
        switch error {
        case .posix(.ECONNREFUSED):
            return "对方没有开启接收，或者已经退出了应用"
        case .posix(.EHOSTUNREACH), .posix(.EHOSTDOWN), .posix(.ENETUNREACH), .posix(.ENETDOWN):
            return "对方可能合上了电脑，或者不在这个网络里"
        case .posix(.ETIMEDOUT):
            return "对方没有响应，可能合上了电脑"
        case .dns(let code) where code == policyDenied:
            return "没有本地网络权限，请在系统设置 › 隐私与安全性 › 本地网络里允许本应用"
        case .dns(let code) where code == noSuchRecord:
            return "找不到对方，可能已经离线"
        default:
            return error.localizedDescription
        }
    }

    /// `kDNSServiceErr_PolicyDenied`: the Local Network privacy switch is off.
    static let policyDenied: DNSServiceErrorType = -65570
    /// `kDNSServiceErr_NoSuchRecord`.
    static let noSuchRecord: DNSServiceErrorType = -65554
}

// MARK: - Frames on a connection

enum PeerWire {
    static func readFrame(from connection: NWConnection) async throws -> Data {
        let header = try await receive(exactly: PeerFrame.headerSize, from: connection)
        guard let length = PeerFrame.bodyLength(header) else { throw PeerError.tooLarge }
        return try await receive(exactly: length, from: connection)
    }

    static func writeFrame(_ body: Data, to connection: NWConnection) async throws {
        let frame = try PeerFrame.encode(body)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: frame, completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: PeerError.connection(error.localizedDescription))
                } else {
                    continuation.resume()
                }
            })
        }
    }

    private static func receive(exactly count: Int, from connection: NWConnection) async throws -> Data {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
                if let error {
                    continuation.resume(throwing: PeerError.connection(error.localizedDescription))
                } else if let data, data.count == count {
                    continuation.resume(returning: data)
                } else {
                    continuation.resume(throwing: PeerError.connection("对方提前断开了连接"))
                }
            }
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
