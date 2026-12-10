import Foundation
import Network
import PeerWire

/// One TCP connection that carries frames. It gives up when nothing moves for
/// `idleTimeout`, however long the whole exchange takes, so a large attachment still
/// gets through while a silent peer does not hold the line.
public final class PeerConnection: PeerFrameChannel, @unchecked Sendable {
    private let connection: NWConnection
    private let queue: DispatchQueue
    private let idleTimeout: TimeInterval
    private let lock = NSLock()
    /// The first thing that went wrong, which explains a later "cancelled" better than
    /// the cancel does.
    private var trouble: PeerError?
    private var idle: DispatchWorkItem?

    /// Connects to `endpoint`; frames written before it is ready wait for it.
    public convenience init(to endpoint: NWEndpoint, idleTimeout: TimeInterval = 10) {
        self.init(NWConnection(to: endpoint, using: .tcp), idleTimeout: idleTimeout, label: "peer send")
        // A refused or unresolvable peer waits for the network to change; stop there.
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .waiting(let error):
                self?.fail(.unreachable(PeerError.reason(error)))
            case .failed(let error):
                self?.fail(.unreachable(PeerError.reason(error)))
            default:
                break
            }
        }
        start()
    }

    init(_ connection: NWConnection, idleTimeout: TimeInterval, label: String) {
        self.connection = connection
        self.idleTimeout = idleTimeout
        queue = DispatchQueue(label: "PeerConnection \(label)")
    }

    func start() {
        connection.start(queue: queue)
        touch()
    }

    /// The other end's address, without its port; nil when it is not an address.
    public var remoteHost: String? {
        guard case .hostPort(let host, _) = connection.endpoint else { return nil }
        return "\(host)"
    }

    public func cancel() {
        lock.withLock {
            idle?.cancel()
            idle = nil
        }
        connection.cancel()
    }

    public func readFrame() async throws -> Data {
        let header = try await receive(exactly: PeerFrame.headerSize)
        guard let length = PeerFrame.bodyLength(header) else { throw PeerError.tooLarge }
        return try await receive(exactly: length)
    }

    public func writeFrame(_ body: Data) async throws {
        let frame = try PeerFrame.encode(body)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: frame, completion: .contentProcessed { [weak self] error in
                if let error {
                    continuation.resume(throwing: self?.failure(or: .connection(error.localizedDescription))
                                        ?? PeerError.connection(error.localizedDescription))
                } else {
                    self?.touch()
                    continuation.resume()
                }
            })
        }
    }

    private func receive(exactly count: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            connection.receive(minimumIncompleteLength: count, maximumLength: count) { [weak self] data, _, _, error in
                if let error {
                    continuation.resume(throwing: self?.failure(or: .connection(error.localizedDescription))
                                        ?? PeerError.connection(error.localizedDescription))
                } else if let data, data.count == count {
                    self?.touch()
                    continuation.resume(returning: data)
                } else {
                    continuation.resume(throwing: self?.failure(or: .connection("对方提前断开了连接"))
                                        ?? PeerError.connection("对方提前断开了连接"))
                }
            }
        }
    }

    /// Something moved: the idle clock starts again.
    private func touch() {
        let item = DispatchWorkItem { [weak self] in self?.fail(.timeout) }
        lock.withLock {
            idle?.cancel()
            idle = item
        }
        queue.asyncAfter(deadline: .now() + idleTimeout, execute: item)
    }

    private func fail(_ error: PeerError) {
        lock.withLock { if trouble == nil { trouble = error } }
        connection.cancel()
    }

    private func failure(or error: PeerError) -> PeerError {
        lock.withLock { trouble ?? error }
    }
}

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
    public static let policyDenied: DNSServiceErrorType = -65570
    /// `kDNSServiceErr_NoSuchRecord`.
    public static let noSuchRecord: DNSServiceErrorType = -65554
}
