import AppKit
import BellCore
import Network
import Observation
import PeerTransport
import PeerWire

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
        /// Made up once, such as 认真的水獭: the name until the user picks one.
        static let randomName = "peer.randomName"
        /// One emoji; made up with the random name.
        static let avatar = "peer.avatar"
        static let deviceID = "peer.deviceID"
        /// Put before a report copied from the inbox; empty copies the report alone.
        static let copyPrefix = "peer.copyPrefix"
        /// 戳一戳 from colleagues; defaults to on.
        static let nudgesEnabled = "peer.nudge.enabled"
        /// The MRs whose nudges are turned down.
        static let mutedNudges = "peer.nudge.muted"
        /// The user's GitLab usernames, as 待我审查 last learned them.
        static let gitlabUsernames = "peer.gitlabUsernames"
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
    /// The nudges of the last day, both ways.
    private(set) var nudges = NudgeRecord()
    /// A message was received and kept.
    @ObservationIgnored var onReceive: ((InboxItem) -> Void)?
    /// A nudge was taken; `rings` is false when it is only counted.
    @ObservationIgnored var onNudge: ((_ message: PeerMessage, _ rings: Bool) -> Void)?
    /// Whether a saved report covers this MR at this commit: a nudge for it is turned down.
    @ObservationIgnored var hasReviewed: (_ mergeRequest: String, _ head: String) -> Bool = { _, _ in false }
    /// Opens Settings › 同事互传, where a switch that is off or a failure is dealt with.
    @ObservationIgnored var openSettings: () -> Void = {}

    @ObservationIgnored private var listener: PeerListener?
    @ObservationIgnored private var browser: PeerBrowser?
    @ObservationIgnored private var port: UInt16?
    /// This copy as Bonjour lists it, for a test sent to itself.
    @ObservationIgnored private var ownEndpoint: NWEndpoint?
    /// The switch, name, avatar and GitLab usernames the network side was started with.
    @ObservationIgnored private var applied: (enabled: Bool, name: String, avatar: String, gitlab: [String])?
    @ObservationIgnored private let archive = ReviewInbox()
    @ObservationIgnored private let sentLog = SentLog()
    @ObservationIgnored private let nudgeLog = NudgeLog()
    @ObservationIgnored private var undoExpiry: Task<Void, Never>?
    static let undoSeconds = 6
    @ObservationIgnored private let log = AppLog("peer")

    static var isEnabled: Bool { UserDefaults.standard.object(forKey: Key.enabled) as? Bool ?? true }
    static var nudgesEnabled: Bool { UserDefaults.standard.object(forKey: Key.nudgesEnabled) as? Bool ?? true }

    static var displayName: String {
        let saved = UserDefaults.standard.string(forKey: Key.displayName)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return saved.isEmpty ? defaultName : saved
    }

    /// Random until the user picks a name, so nothing on the network names them unasked.
    static var defaultName: String {
        if let name = UserDefaults.standard.string(forKey: Key.randomName), !name.isEmpty { return name }
        return rerollRandomName()
    }

    static var avatar: String {
        if let saved = UserDefaults.standard.string(forKey: Key.avatar).flatMap(PeerProfile.avatar) { return saved }
        let made = PeerProfile.randomIdentity().avatar
        UserDefaults.standard.set(made, forKey: Key.avatar)
        return made
    }

    /// A new random name, with the avatar that goes with it.
    @discardableResult
    static func rerollRandomName() -> String {
        let identity = PeerProfile.randomIdentity()
        UserDefaults.standard.set(identity.name, forKey: Key.randomName)
        UserDefaults.standard.set(identity.avatar, forKey: Key.avatar)
        return identity.name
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
        nudges = nudgeLog.load()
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

    /// A message stops counting once it is read; a report waits to be marked handled.
    func opened(_ id: String) {
        guard let item = item(id) else { return }
        let opened = item.opened()
        if opened != item { store(opened) }
    }

    /// Hung on a task: the task keeps it, so it leaves the inbox for good.
    func remove(_ id: String) {
        try? archive.delete(id)
        inbox.removeAll { $0.id == id }
    }

    /// `reviewID` is the saved review the report came from, to note whom it went to.
    func send(report: String, repository: String?, to peer: PeerEndpoint, reviewID: String?) async throws {
        let message = PeerMessage(kind: .review, sender: Self.displayName, repository: repository, report: report,
                                  senderID: Self.deviceID, avatar: Self.avatar)
        try await message.send(to: peer.endpoint)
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
        try await PeerMessage.test(sender: Self.displayName, avatar: Self.avatar, senderID: Self.deviceID).send(to: endpoint)
    }

    // MARK: - Messages

    func sendMessage(_ text: String, to peer: PeerEndpoint) async throws {
        let message = PeerMessage.message(sender: Self.displayName, avatar: Self.avatar, senderID: Self.deviceID,
                                          text: text.trimmingCharacters(in: .whitespacesAndNewlines))
        try await send(message, to: peer, what: "消息")
        log.info("sent a message to a colleague")
    }

    /// The colleague a message came from, while they are on the network: by name and
    /// avatar, else by name alone.
    func sender(of message: PeerMessage) -> PeerEndpoint? {
        message.sender(among: peers)
    }

    /// Sends a kind an older copy may not know; `what` names it when it does not.
    private func send(_ message: PeerMessage, to peer: PeerEndpoint, what: String) async throws {
        do {
            try await message.send(to: peer.endpoint)
        } catch let failure as PeerError where failure.isFromOlderReceiver {
            throw ReviewFailure("\(peer.name) 的 \(AppBrand.displayName) 版本太旧，还收不了\(what)，请对方更新到最新版")
        }
    }

    // MARK: - 戳一戳

    /// Nil when `peer` may be nudged about `mergeRequest` now, else from when.
    func nextNudge(of mergeRequest: String, to peer: PeerEndpoint) -> Date? {
        NudgePolicy.nextAllowed(nudges.sent, mergeRequest: mergeRequest, to: peer.deviceID)
    }

    func isMuted(_ mergeRequest: String) -> Bool {
        (UserDefaults.standard.stringArray(forKey: Key.mutedNudges) ?? []).contains { NudgePolicy.same($0, mergeRequest) }
    }

    func setMuted(_ mergeRequest: String, _ muted: Bool) {
        let others = (UserDefaults.standard.stringArray(forKey: Key.mutedNudges) ?? [])
            .filter { !NudgePolicy.same($0, mergeRequest) }
        UserDefaults.standard.set(muted ? others + [mergeRequest] : others, forKey: Key.mutedNudges)
    }

    func sendNudge(_ target: NudgeTarget, to peer: PeerEndpoint) async throws {
        if let next = nextNudge(of: target.url, to: peer) {
            throw ReviewFailure("\(NudgePolicy.waitText(until: next)) 之后才能再戳 \(peer.name)")
        }
        let message = PeerMessage.nudge(sender: Self.displayName, avatar: Self.avatar, senderID: Self.deviceID,
                                        mergeRequest: target.url,
                                        title: target.title,
                                        head: target.head)
        try await send(message, to: peer, what: "戳一戳")
        log.info("nudged a colleague")
        do {
            nudges = try nudgeLog.add(sent: NudgeNote(mergeRequest: target.url, person: peer.deviceID, at: Date()))
        } catch {
            log.error("noting a nudge failed: \(error.localizedDescription)")
        }
    }

    /// Turned down with a reason the sender sees; otherwise kept, and rung unless a
    /// nudge of the same MR rang a moment ago or the sender has rung enough today.
    private func receiveNudge(_ message: PeerMessage) throws {
        guard Self.nudgesEnabled else { throw PeerError.refused("对方关闭了戳一戳", code: .nudgesOff) }
        guard let mergeRequest = message.mergeRequest else { throw PeerError.invalid }
        if isMuted(mergeRequest) { throw PeerError.refused("对方设置了这个 MR 不再提醒", code: .muted) }
        if let head = message.head, !head.isEmpty, hasReviewed(mergeRequest, head) {
            throw PeerError.refused("对方已经审过这个 MR 的最新提交", code: .alreadyReviewed)
        }
        let rings = NudgePolicy.rings(nudges.received, mergeRequest: mergeRequest, from: message.sender)
        let note = NudgeNote(mergeRequest: mergeRequest, person: message.sender, at: Date(), rang: rings)
        do {
            nudges = try nudgeLog.add(received: note)
        } catch {
            log.error("noting a nudge failed: \(error.localizedDescription)")
        }
        log.info("received a nudge, rings: \(rings)")
        onNudge?(message, rings)
    }

    // MARK: - The network side

    /// Starts, stops or re-advertises to match Settings.
    private func apply() {
        let gitlab = UserDefaults.standard.stringArray(forKey: Key.gitlabUsernames) ?? []
        let wanted = (enabled: Self.isEnabled, name: Self.displayName, avatar: Self.avatar, gitlab: gitlab)
        guard applied?.enabled != wanted.enabled || applied?.name != wanted.name || applied?.avatar != wanted.avatar
                || applied?.gitlab != wanted.gitlab else { return }
        stopNetwork()
        applied = wanted
        if wanted.enabled {
            startNetwork(name: wanted.name, avatar: wanted.avatar, gitlab: wanted.gitlab)
        } else {
            status = .off
        }
    }

    /// `gitlab` holds usernames; only their digests are advertised.
    private func startNetwork(name: String, avatar: String, gitlab: [String]) {
        status = .starting
        let deviceID = Self.deviceID
        let archive = archive
        let listener: PeerListener
        do {
            let advert = PeerAdvert(name: name, deviceID: deviceID, avatar: avatar, level: 1,
                                    extras: [PeerBonjour.gitlabKey: gitlab.map { PeerProfile.digest(gitLabUsername: $0) }
                                        .joined(separator: ",")])
            listener = try PeerListener(type: PeerBonjour.type, advert: advert,
                                        handler: PeerMessage.receiving { [weak self] message in
                if message.kind == .nudge {
                    try await MainActor.run {
                        guard let self else {
                            throw PeerError.refused("对方的 \(AppBrand.displayName) 正在退出", code: .unavailable)
                        }
                        try self.receiveNudge(message)
                    }
                    return
                }
                let item = InboxItem(message: message, receivedAt: Date())
                do {
                    try archive.save(item)
                } catch {
                    throw PeerError.refused(message.kind == .message ? "对方的电脑没能保存这条消息" : "对方的电脑没能保存这份报告",
                                            code: .notSaved)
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
        let browser = PeerBrowser(type: PeerBonjour.type, onChange: { [weak self] found in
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
