import AppKit
import BellCore
import BellSupport
import BellUI
import Observation
import PeerChat
import PeerRuntime
import PeerTransport
import PeerWire

/// 同事互传: the review side of local-network messaging. The package's `Messenger` finds
/// colleagues and carries messages; this keeps what they send in the inbox until it is
/// hung on a task or deleted, notes whom reviews went to, and rations 戳一戳. Nothing
/// received is acted on without the user.
@MainActor
@Observable
final class PeerExchange {
    typealias Status = Messenger.Status

    enum Key {
        static let enabled = identity.key(.enabled)
        /// Empty for `defaultName`.
        static let displayName = identity.key(.displayName)
        /// Made up once, such as 认真的水獭: the name until the user picks one.
        static let randomName = identity.key(.randomName)
        /// One emoji; made up with the random name.
        static let avatar = identity.key(.avatar)
        /// Put before a report copied from the inbox; empty copies the report alone.
        static let copyPrefix = "peer.copyPrefix"
        /// 戳一戳 from colleagues; defaults to on.
        static let nudgesEnabled = "peer.nudge.enabled"
        /// Colleagues see 开会中 or 暂时离开 beside the name; defaults to on.
        static let sharesPresence = "peer.presence.enabled"
        /// Colleagues are told how far their messages were read; defaults to on.
        static let readReceipts = "peer.chat.readReceipts"
        /// The MRs whose nudges are turned down.
        static let mutedNudges = "peer.nudge.muted"
        /// The user's GitLab usernames, as 待我审查 last learned them.
        static let gitlabUsernames = "peer.gitlabUsernames"
    }

    /// Name, avatar, device and the receiving switch, under the `peer.` keys of old.
    nonisolated static let identity = PeerIdentity(prefix: "peer")

    /// Inbox items are opened on the 审查 page by this prefix and their id.
    static let selectionPrefix = "inbox:"

    let messenger: Messenger
    var status: Status { messenger.status }
    /// The others on the network, without this copy.
    var peers: [PeerEndpoint] { messenger.peers }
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
    /// Opens the 消息 page on the conversation with a colleague, by device id.
    @ObservationIgnored var openConversation: (String) -> Void = { _ in }

    @ObservationIgnored private let archive = ReviewInbox()
    @ObservationIgnored private let sentLog = SentLog()
    @ObservationIgnored private let nudgeLog = NudgeLog()
    @ObservationIgnored private var undoExpiry: Task<Void, Never>?
    static let undoSeconds = 6
    @ObservationIgnored private let log = AppLog("peer")
    /// The screen is locked: the user is away.
    @ObservationIgnored private var screenLocked = false
    @ObservationIgnored private var lockObservers: [NSObjectProtocol] = []

    init() {
        messenger = Messenger(.init(
            serviceType: PeerBonjour.type, identity: Self.identity,
            attachments: BellPaths.supportDirectory.appendingPathComponent("Messages/Attachments", isDirectory: true),
            compatibility: PeerMessage.compatibility, maxAttachment: max(ChatImages.maxImageBytes, ChatFiles.maxBytes),
            outbox: BellPaths.supportDirectory.appendingPathComponent("Messages/Outbox", isDirectory: true),
            seen: BellPaths.supportDirectory.appendingPathComponent("Messages/Seen.json")))
        // Only digests of the GitLab usernames go out.
        messenger.extras = {
            let usernames = UserDefaults.standard.stringArray(forKey: Key.gitlabUsernames) ?? []
            return [PeerBonjour.gitlabKey: usernames.map { PeerProfile.digest(gitLabUsername: $0) }.joined(separator: ",")]
        }
        let log = log
        messenger.log = { log.error($0) }
        messenger.presence = { [weak self] in self?.presence }
    }

    /// What colleagues see: in a meeting, away while the screen is locked, else online.
    private var presence: PeerPresence? {
        guard UserDefaults.standard.object(forKey: Key.sharesPresence) as? Bool ?? true else { return nil }
        if MeetingMode.shared.isOn { return .meeting }
        return screenLocked ? .away : nil
    }

    /// Re-advertises when a meeting starts or ends, or the screen locks or unlocks.
    private func followPresence() {
        let center = DistributedNotificationCenter.default()
        for (name, locked) in [("com.apple.screenIsLocked", true), ("com.apple.screenIsUnlocked", false)] {
            lockObservers.append(center.addObserver(forName: Notification.Name(name), object: nil, queue: .main) {
                [weak self] _ in
                MainActor.assumeIsolated {
                    self?.screenLocked = locked
                    self?.messenger.apply()
                }
            })
        }
        followMeeting()
    }

    private func followMeeting() {
        withObservationTracking {
            _ = MeetingMode.shared.isOn
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.messenger.apply()
                self?.followMeeting()
            }
        }
    }

    static var isEnabled: Bool { identity.isEnabled }
    static var nudgesEnabled: Bool { UserDefaults.standard.object(forKey: Key.nudgesEnabled) as? Bool ?? true }
    static var displayName: String { identity.displayName }
    /// Random until the user picks a name, so nothing on the network names them unasked.
    static var defaultName: String { identity.defaultName }
    static var avatar: String { identity.avatar }

    /// A new random name, with the avatar that goes with it.
    @discardableResult
    static func rerollRandomName() -> String { identity.rerollRandomName() }

    /// What the 同事发来 tab counts: waiting reports, tests left out.
    var waitingCount: Int { inbox.filter(\.counts).count }

    /// Starts the network side. Texts the inbox kept before chat had its own page move
    /// into `chat` first.
    func start(movingMessagesTo chat: ChatCenter) {
        inbox = archive.load()
        moveMessages(to: chat)
        sent = sentLog.load()
        nudges = nudgeLog.load()
        let archive = archive
        let keep: @Sendable (PeerMessage) async throws -> Void = { [weak self] message in
            let item = InboxItem(message: message, receivedAt: Date())
            do {
                try archive.save(item)
            } catch {
                throw PeerError.refused(message.kind == .message ? "对方的电脑没能保存这条消息" : "对方的电脑没能保存这份报告",
                                        code: .notSaved)
            }
            await self?.received(item)
        }
        messenger.register(ReviewPayload.self) { try await keep(PeerMessage($0.header, $0.payload)) }
        messenger.register(TestPayload.self) { try await keep(PeerMessage($0.header, $0.payload)) }
        messenger.register(NudgePayload.self) { [weak self] incoming in
            let message = PeerMessage(incoming.header, incoming.payload)
            try await MainActor.run {
                guard let self else {
                    throw PeerError.refused("对方的 \(AppBrand.displayName) 正在退出", code: .unavailable)
                }
                try self.receiveNudge(message)
            }
        }
        messenger.start()
        followPresence()
    }

    func item(_ id: String) -> InboxItem? { inbox.first { $0.id == id } }

    /// Texts from before 2.30 sat in the inbox beside reports; they belong to chat now.
    private func moveMessages(to chat: ChatCenter) {
        for item in inbox where item.message.kind == .message {
            do {
                try chat.adopt(item.message.header, text: item.message.text ?? "", receivedAt: item.receivedAt,
                               read: item.isHandled)
                try archive.delete(item.id)
            } catch {
                log.error("moving a message into chat failed: \(error.localizedDescription)")
            }
        }
        inbox = archive.load()
    }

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
        try await messenger.send(ReviewPayload(report: report, repository: repository), to: peer)
        log.info("sent a review to a colleague")
        guard let reviewID else { return }
        do {
            sent = try sentLog.add(SentNote(name: peer.name, at: Date()), for: reviewID)
        } catch {
            log.error("noting a sent review failed: \(error.localizedDescription)")
        }
    }

    /// Without `peer`, to this copy.
    func sendTest(to peer: PeerEndpoint?) async throws {
        guard let target = peer ?? messenger.me else { throw PeerError.unreachable("同事互传还没有启动") }
        let report = PeerMessage.test(sender: Self.displayName).report
        try await messenger.send(TestPayload(report: report), to: target)
    }

    /// Sends a kind an older copy may not know; `what` names it when it does not.
    private func send<P: PeerPayload>(_ payload: P, to peer: PeerEndpoint, what: String) async throws {
        do {
            try await messenger.send(payload, to: peer)
        } catch let failure as PeerError where failure.isFromOlderReceiver {
            throw UserFacingError("\(peer.name) 的 \(AppBrand.displayName) 版本太旧，还收不了\(what)，请对方更新到最新版")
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
            throw UserFacingError("\(NudgePolicy.waitText(until: next)) 之后才能再戳 \(peer.name)")
        }
        try await send(NudgePayload(mergeRequest: target.url, title: target.title, head: target.head), to: peer,
                       what: "戳一戳")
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
        let rings = NudgePolicy.rings(nudges.received, mergeRequest: mergeRequest, from: message.senderID ?? message.sender)
        let note = NudgeNote(mergeRequest: mergeRequest, person: message.sender, senderID: message.senderID, at: Date(), rang: rings)
        do {
            nudges = try nudgeLog.add(received: note)
        } catch {
            log.error("noting a nudge failed: \(error.localizedDescription)")
        }
        log.info("received a nudge, rings: \(rings)")
        onNudge?(message, rings)
    }

    // MARK: - Received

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
}
