import AppKit
import BellCore
import BellSupport
import Foundation
import Network

/// The long connection to Feishu: one WebSocket at a time, its heartbeat, the ack for
/// every pushed frame, and reconnecting after a drop, a wake from sleep or the network
/// coming back. Nothing here blocks the main thread; every wait is a suspended task.
@MainActor
final class FeishuConnection {
    enum State: Equatable {
        case stopped
        /// `attempt` counts the tries since the last working connection, from 0.
        case connecting(attempt: Int)
        case connected(since: Date)
        /// Dropped or refused; trying again at `retryAt`.
        case retrying(at: Date, attempt: Int, reason: String)
        /// Refused for a reason retrying cannot fix, such as a wrong App Secret.
        case failed(String)
    }

    private(set) var state: State = .stopped {
        didSet { if state != oldValue { onState?(state) } }
    }

    var onState: ((State) -> Void)?
    /// An event's JSON payload. It is acknowledged as soon as this returns, with what it
    /// returns as the answer, such as a toast for a button click.
    var onEvent: ((Data) -> Data?)?

    private let client: FeishuClient
    private let log = AppLog("feishu")
    private var run: Task<Void, Never>?
    private var retryWait: Task<Void, Never>?
    private var socket: URLSessionWebSocketTask?
    private var config: FeishuAPI.ClientConfig?
    private var fragments = FeishuFragments()
    private var lastFrameAt = Date()
    private var pathMonitor: NWPathMonitor?
    private var networkUp = true
    /// The current socket delivered a frame: the next drop starts counting attempts afresh.
    private var opened = false
    private var wakeObserver: NSObjectProtocol?

    init(client: FeishuClient) {
        self.client = client
    }

    /// Connects unless already connected or on the way. Calling it twice opens one socket.
    func start() {
        guard run == nil else { return }
        watchSystem()
        run = Task { await runLoop() }
    }

    /// Closes the socket and stops trying. Safe to call when stopped.
    func stop() {
        run?.cancel()
        run = nil
        retryWait?.cancel()
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        unwatchSystem()
        state = .stopped
    }

    /// Drops the current socket and connects again at once, such as after a wake.
    func reconnectNow() {
        guard run != nil else { return }
        if case .retrying = state {
            retryWait?.cancel()
        } else {
            socket?.cancel(with: .goingAway, reason: nil)
        }
    }

    private func runLoop() async {
        var attempt = 0
        while !Task.isCancelled {
            state = .connecting(attempt: attempt)
            let failure: FeishuAPI.Failure
            opened = false
            do {
                defer { if opened { attempt = 0 } }
                try await connectOnce()
                guard !Task.isCancelled else { return }
                failure = FeishuAPI.Failure(code: -1, message: "连接断开", retryable: true)
            } catch let error as FeishuAPI.Failure {
                failure = error
            } catch {
                failure = FeishuAPI.Failure(code: -1, message: "连接断开", retryable: true)
            }
            guard !Task.isCancelled else { return }
            socket = nil
            let reason = failure.errorDescription ?? "连接失败"
            guard failure.retryable else {
                log.error("connection refused: \(reason)")
                state = .failed(reason)
                run = nil
                unwatchSystem()
                return
            }
            attempt += 1
            let delay = FeishuAPI.retryDelay(attempt: attempt, config: config, jitter: Double.random(in: 0..<1))
            log.warning("connection lost (\(reason)); attempt \(attempt) in \(Int(delay)) s")
            state = .retrying(at: Date().addingTimeInterval(delay), attempt: attempt, reason: reason)
            let wait = Task { _ = try? await Task.sleep(for: .seconds(delay)) }
            retryWait = wait
            await wait.value
            retryWait = nil
        }
    }

    /// One connection, from asking for the address to the socket closing. Returns when the
    /// server closes it; throws when it fails.
    private func connectOnce() async throws {
        let endpoint = try await client.endpoint()
        config = endpoint.config ?? config
        guard !Task.isCancelled else { return }
        let socket = FeishuClient.session.webSocketTask(with: endpoint.url)
        socket.maximumMessageSize = 4 << 20
        self.socket = socket
        socket.resume()
        // Only the host: the URL's query holds connection tickets.
        log.info("connecting to \(endpoint.url.host ?? "feishu")")
        lastFrameAt = Date()
        try await withThrowingTaskGroup(of: Void.self) { group in
            // Before the group waits for the other task: a pending receive ends only when
            // its socket closes.
            defer { socket.cancel(with: .goingAway, reason: nil) }
            group.addTask { try await self.receive(on: socket) }
            group.addTask { try await self.heartbeat(on: socket, service: endpoint.serviceID) }
            try await group.next()
            group.cancelAll()
        }
    }

    private func receive(on socket: URLSessionWebSocketTask) async throws {
        while !Task.isCancelled {
            let message: URLSessionWebSocketTask.Message
            do {
                message = try await socket.receive()
            } catch {
                throw Self.failure(of: socket, error)
            }
            lastFrameAt = Date()
            if !opened {
                opened = true
                state = .connected(since: Date())
                log.info("connected")
            }
            guard case .data(let data) = message else { continue }
            do {
                try await handle(try FeishuFrame(decoding: data), on: socket)
            } catch let error as FeishuFrame.DecodeError {
                log.warning("unreadable frame: \(error.reason)")
            }
        }
    }

    /// Pings at the server's interval and gives up on a socket silent for two of them.
    private func heartbeat(on socket: URLSessionWebSocketTask, service: Int32) async throws {
        while !Task.isCancelled {
            do {
                try await socket.send(.data(FeishuFrame.ping(service: service).encoded()))
            } catch {
                // The first ping waits for the handshake: its failure carries the refusal.
                throw Task.isCancelled ? CancellationError() : Self.failure(of: socket, error)
            }
            let interval = FeishuAPI.pingInterval(config)
            try await Task.sleep(for: .seconds(interval))
            if Date().timeIntervalSince(lastFrameAt) > interval * 2 + 5 {
                throw FeishuAPI.Failure(code: -1, message: "飞书长时间没有回应", retryable: true)
            }
        }
    }

    private func handle(_ frame: FeishuFrame, on socket: URLSessionWebSocketTask) async throws {
        switch FeishuFrame.Method(rawValue: frame.method) {
        case .control:
            // A pong may bring new settings for the heartbeat and reconnecting.
            if frame.header(FeishuFrameHeader.type) == FeishuFrameHeader.pong, let payload = frame.payload, !payload.isEmpty,
               let next = try? JSONDecoder().decode(FeishuAPI.ClientConfig.self, from: payload) {
                config = next
            }
        case .data:
            let started = Date()
            let type = frame.header(FeishuFrameHeader.type)
            let payload = fragments.add(messageID: frame.header(FeishuFrameHeader.messageID) ?? "",
                                        sum: frame.intHeader(FeishuFrameHeader.sum) ?? 1,
                                        seq: frame.intHeader(FeishuFrameHeader.seq) ?? 0,
                                        payload: frame.payload ?? Data())
            // Parts of a split message are acknowledged together, with the last part.
            guard let payload else { return }
            // Button clicks come as events now; `card` is the older type for them.
            let answer = type == FeishuFrameHeader.event || type == FeishuFrameHeader.card ? onEvent?(payload) : nil
            let elapsed = Int(Date().timeIntervalSince(started) * 1000)
            try await socket.send(.data(frame.acknowledgement(handledIn: elapsed, data: answer).encoded()))
        case nil:
            break
        }
    }

    /// Why a socket stopped: the handshake's own refusal when there was one.
    private static func failure(of socket: URLSessionWebSocketTask, _ error: Error) -> FeishuAPI.Failure {
        if let response = socket.response as? HTTPURLResponse, response.statusCode != 101 {
            let headers = response.allHeaderFields.reduce(into: [String: String]()) { result, item in
                if let key = item.key as? String, let value = item.value as? String { result[key] = value }
            }
            return FeishuAPI.handshakeFailure(status: response.statusCode, headers: headers)
        }
        if let error = error as? URLError {
            return FeishuAPI.Failure(code: error.errorCode, message: FeishuClient.describe(error), retryable: true)
        }
        return FeishuAPI.Failure(code: -1, message: "连接断开", retryable: true)
    }

    // MARK: Network and sleep

    /// The network coming back or the Mac waking up: try at once instead of waiting.
    private func watchSystem() {
        guard pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let satisfied = path.status == .satisfied
            Task { @MainActor in self?.networkChanged(up: satisfied) }
        }
        monitor.start(queue: DispatchQueue(label: "com.agentbell.AgentBell.feishu.path"))
        pathMonitor = monitor
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reconnectNow() }
        }
    }

    private func networkChanged(up: Bool) {
        defer { networkUp = up }
        if up && !networkUp { reconnectNow() }
    }

    private func unwatchSystem() {
        pathMonitor?.cancel()
        pathMonitor = nil
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
    }
}
