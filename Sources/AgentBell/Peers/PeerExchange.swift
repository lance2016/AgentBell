import AppKit
import BellCore
import Network
import Observation

/// 同事互传: advertises this copy on the local network, lists the colleagues who do the
/// same, sends them review reports, and keeps what they send in the inbox until it is
/// hung on a task or deleted. Nothing received is acted on without the user.
@MainActor
@Observable
final class PeerExchange {
    enum Status: Equatable {
        case off
        case starting
        case ready
        case failed(String)
    }

    enum Key {
        /// Defaults to on.
        static let enabled = "peer.enabled"
        /// Empty for `defaultName`.
        static let displayName = "peer.displayName"
        static let deviceID = "peer.deviceID"
        /// Put before a report copied from the inbox; empty copies the report alone.
        static let copyPrefix = "peer.copyPrefix"
    }

    /// Inbox items are opened on the 审查 page by this prefix and their id.
    static let selectionPrefix = "inbox:"

    private(set) var status: Status = .off
    /// The others on the network, without this copy.
    private(set) var peers: [PeerEndpoint] = []
    private(set) var inbox: [InboxItem] = []
    /// The one just deleted, for a few seconds, so 撤销 can bring it back.
    private(set) var recentlyDeleted: InboxItem?
    /// Whom each review was sent to, by review id.
    private(set) var sent: [String: [SentNote]] = [:]
    /// A message was received and kept.
    @ObservationIgnored var onReceive: ((InboxItem) -> Void)?

    @ObservationIgnored private var listener: PeerListener?
    @ObservationIgnored private var browser: PeerBrowser?
    @ObservationIgnored private var port: UInt16?
    /// This copy as Bonjour lists it, for a test sent to itself.
    @ObservationIgnored private var ownEndpoint: NWEndpoint?
    /// The switch and name the network side was started with.
    @ObservationIgnored private var applied: (enabled: Bool, name: String)?
    @ObservationIgnored private let archive = ReviewInbox()
    @ObservationIgnored private let sentLog = SentLog()
    @ObservationIgnored private var undoExpiry: Task<Void, Never>?
    static let undoSeconds = 6
    @ObservationIgnored private let log = AppLog("peer")

    static var isEnabled: Bool { UserDefaults.standard.object(forKey: Key.enabled) as? Bool ?? true }

    static var displayName: String {
        let saved = UserDefaults.standard.string(forKey: Key.displayName)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return saved.isEmpty ? defaultName : saved
    }

    /// The account's full name, which colleagues know better than the Mac's.
    static var defaultName: String {
        let full = NSFullUserName().trimmingCharacters(in: .whitespacesAndNewlines)
        return full.isEmpty ? (Host.current().localizedName ?? "同事") : full
    }

    /// Made once and kept: it tells this copy apart from the others in Bonjour's list.
    private static var deviceID: String {
        if let id = UserDefaults.standard.string(forKey: Key.deviceID), !id.isEmpty { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: Key.deviceID)
        return id
    }

    /// What the 同事发来 tab counts: waiting reports, tests left out.
    var waitingCount: Int { inbox.filter(\.counts).count }

    func start() {
        inbox = archive.load()
        sent = sentLog.load()
        apply()
        NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.apply() }
        }
    }

    func item(_ id: String) -> InboxItem? { inbox.first { $0.id == id } }

    /// Can be taken back for a few seconds with `undoDelete`.
    func delete(_ id: String) {
        guard let item = item(id) else { return }
        do {
            try archive.delete(id)
        } catch {
            log.error("deleting inbox item failed: \(error.localizedDescription)")
            return
        }
        inbox.removeAll { $0.id == id }
        recentlyDeleted = item
        undoExpiry?.cancel()
        undoExpiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(Self.undoSeconds)) } catch { return }
            self?.recentlyDeleted = nil
        }
    }

    func undoDelete() {
        guard let item = recentlyDeleted else { return }
        undoExpiry?.cancel()
        recentlyDeleted = nil
        store(item)
    }

    /// The handled ones, all at once; not undone.
    func deleteHandled() {
        for item in inbox where item.isHandled {
            try? archive.delete(item.id)
        }
        inbox.removeAll(where: \.isHandled)
    }

    func setHandled(_ id: String, _ handled: Bool) {
        guard let item = item(id), item.isHandled != handled else { return }
        store(item.handled(handled))
    }

    /// Hung on a task: the task keeps it, so it leaves the inbox for good.
    func remove(_ id: String) {
        try? archive.delete(id)
        inbox.removeAll { $0.id == id }
    }

    /// `reviewID` is the saved review the report came from, to note whom it went to.
    func send(report: String, repository: String?, to peer: PeerEndpoint, reviewID: String?) async throws {
        let message = PeerMessage(kind: .review, sender: Self.displayName, repository: repository, report: report)
        try await PeerClient.send(message, to: peer.endpoint)
        log.info("sent a review to a colleague")
        guard let reviewID else { return }
        do {
            sent = try sentLog.add(SentNote(name: peer.name, at: Date()), for: reviewID)
        } catch {
            log.error("noting a sent review failed: \(error.localizedDescription)")
        }
    }

    /// Without `peer`, to this copy: through Bonjour once it lists itself, which also
    /// shows it can be found, else straight to its port.
    func sendTest(to peer: PeerEndpoint?) async throws {
        let endpoint: NWEndpoint
        if let peer {
            endpoint = peer.endpoint
        } else if let ownEndpoint {
            endpoint = ownEndpoint
        } else if let port, let local = NWEndpoint.Port(rawValue: port) {
            endpoint = .hostPort(host: "127.0.0.1", port: local)
        } else {
            throw PeerError.unreachable("同事互传还没有启动")
        }
        try await PeerClient.send(.test(sender: Self.displayName), to: endpoint)
    }

    // MARK: - The network side

    /// Starts, stops or re-advertises to match Settings.
    private func apply() {
        let wanted = (enabled: Self.isEnabled, name: Self.displayName)
        guard applied?.enabled != wanted.enabled || applied?.name != wanted.name else { return }
        stopNetwork()
        applied = wanted
        if wanted.enabled {
            startNetwork(name: wanted.name)
        } else {
            status = .off
        }
    }

    private func startNetwork(name: String) {
        status = .starting
        let deviceID = Self.deviceID
        let archive = archive
        let listener: PeerListener
        do {
            listener = try PeerListener(service: (name, deviceID, Host.current().localizedName ?? ""),
                                        handler: { [weak self] message in
                let item = InboxItem(message: message, receivedAt: Date())
                do {
                    try archive.save(item)
                } catch {
                    throw PeerError.refused("对方的电脑没能保存这份报告")
                }
                Task { @MainActor in self?.received(item) }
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
                log.info("listening on port \(port)")
            } catch {
                guard self.listener === listener else { return }
                failed(error.localizedDescription)
            }
        }
        let browser = PeerBrowser(onChange: { [weak self] found in
            Task { @MainActor in self?.found(found, own: deviceID) }
        }, onFailure: { [weak self] reason in
            Task { @MainActor in self?.failed(reason) }
        })
        browser.start()
        self.browser = browser
    }

    private func stopNetwork() {
        listener?.stop()
        browser?.stop()
        listener = nil
        browser = nil
        port = nil
        ownEndpoint = nil
        peers = []
    }

    private func found(_ endpoints: [PeerEndpoint], own deviceID: String) {
        guard browser != nil else { return }
        peers = endpoints.filter { $0.deviceID != deviceID }
        ownEndpoint = endpoints.first { $0.deviceID == deviceID }?.endpoint
        // Browsing waits while the network is down, as just after login; results again
        // mean it is back.
        if case .failed = status, port != nil, !endpoints.isEmpty { status = .ready }
    }

    private func received(_ item: InboxItem) {
        inbox.removeAll { $0.id == item.id }
        inbox.insert(item, at: 0)
        log.info("received a \(item.message.kind.rawValue) message")
        onReceive?(item)
    }

    /// Saves it and puts it in the list in received order.
    private func store(_ item: InboxItem) {
        do {
            try archive.save(item)
        } catch {
            log.error("saving inbox item failed: \(error.localizedDescription)")
            return
        }
        inbox.removeAll { $0.id == item.id }
        inbox.append(item)
        inbox.sort { $0.receivedAt > $1.receivedAt }
    }

    private func failed(_ reason: String) {
        guard applied?.enabled == true else { return }
        log.error("peer exchange failed: \(reason)")
        status = .failed(reason)
    }
}
