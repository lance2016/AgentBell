import BellCore
import CoreGraphics
import Foundation
import KeyVaultStore
import Observation

/// Feishu as a remote channel into AgentBell: settings, the connection's state for the UI,
/// and what happens to each message. It never touches Claude Code; for now every accepted
/// message gets a fixed answer.
@MainActor
@Observable
final class FeishuChannel {
    /// What Settings shows: 未配置、未连接、连接中、已连接、异常.
    enum Status: Equatable {
        case notConfigured
        case disconnected
        case connecting(attempt: Int, lastError: String?, retryAt: Date?)
        case connected(since: Date, bot: String?)
        case failed(String)
    }

    enum Key {
        /// Connects at launch when on.
        static let enabled = "feishu.enabled"
        static let appID = "feishu.appID"
        /// Who may use the channel, as JSON `[Person]`.
        static let people = "feishu.people"
        /// The first version's allowlist, open_ids separated by commas; read once and moved.
        static let legacyAllowlist = "feishu.allowlist"
        /// Chats an allowed person wrote from, for 发送到.
        static let chats = "feishu.chats"
        /// Where cards go: session notices and the test message.
        static let target = "feishu.target"
        /// When session notices are pushed: `PushMode`.
        static let push = "feishu.push"
        /// Cards may carry session titles, prompts, replies and task names.
        static let showContent = "feishu.showContent"
    }

    /// When a session that needs the user, failed or finished a long round is pushed.
    enum PushMode: String, CaseIterable, Identifiable {
        case off
        /// Only while the user is away from this Mac: no input for 5 minutes, or the screen
        /// locked. At the desk the banner and the bubble already said it.
        case away
        case always

        var id: Self { self }

        var title: String {
            switch self {
            case .off: "不推送"
            case .away: "离开电脑时"
            case .always: "一直推送"
            }
        }

        static var current: PushMode {
            UserDefaults.standard.string(forKey: Key.push).flatMap(PushMode.init) ?? .away
        }
    }

    /// A chat the bot has heard an allowed person in: somewhere it may write to.
    struct KnownChat: Codable, Equatable, Identifiable {
        let id: String
        let kind: RemoteMessage.ChatKind
        var lastSeen: Date
        /// Who wrote in a direct chat, so the picker can name them; nil for groups and
        /// for chats remembered before 2.35.1.
        var person: String? = nil
    }

    /// Someone on the allowlist. The name is Feishu's when the contact directory gave it,
    /// else what the user typed; only kept on this Mac.
    struct Person: Codable, Equatable, Identifiable {
        let id: String
        var name: String
    }

    /// One line of 最近通信. Holds ids and outcomes, never the message's text.
    struct Activity: Identifiable, Equatable {
        enum Direction { case incoming, outgoing }

        let id = UUID()
        let at: Date
        let direction: Direction
        let messageID: String
        let chatKind: RemoteMessage.ChatKind?
        let chatID: String
        let senderID: String?
        let type: String
        var outcome: String
        var failed: Bool
        /// From someone not on the allowlist: the row offers to add them.
        var strangerID: String?
    }

    /// What the channel reads of AgentBell: open and recent sessions, and the tasks. Set by
    /// the session store; the channel never changes any of it.
    @ObservationIgnored var readState: (() -> (live: [Session], recent: [Session], tasks: [DevTask]))?
    /// The session each pushed card was about, by the card's message id: a reply to the
    /// card means that session, however many run side by side.
    @ObservationIgnored private var cardSessions: [String: String] = [:]
    @ObservationIgnored private var cardOrder: [String] = []
    @ObservationIgnored private var previousSessions: [String: Session]?
    private static let activityLimit = 30

    private(set) var status: Status = .notConfigured
    private(set) var activity: [Activity] = []
    private(set) var chats: [KnownChat] = FeishuChannel.loadChats()
    private(set) var people: [Person] = FeishuChannel.loadPeople()
    /// What the last 发送测试消息 did, for its description line.
    private(set) var testResult: (text: String, failed: Bool)?
    private(set) var sendingTest = false
    private(set) var hasSecret = false

    @ObservationIgnored private var connection: FeishuConnection?
    @ObservationIgnored private var client: FeishuClient?
    @ObservationIgnored private var bot: FeishuAPI.BotInfo?
    @ObservationIgnored private var gate = RemoteGate(allowed: [])
    @ObservationIgnored private let log = AppLog("feishu")
    @ObservationIgnored private let secretStore = KeychainBackend(
        service: "\(Bundle.main.bundleIdentifier ?? "agent-bell").feishu",
        label: "\(AppBrand.displayName) · 飞书 App Secret"
    )

    var appID: String { UserDefaults.standard.string(forKey: Key.appID) ?? "" }
    var isEnabled: Bool { UserDefaults.standard.bool(forKey: Key.enabled) }
    var isConfigured: Bool { !appID.isEmpty && hasSecret }

    /// At launch: connects when switched on and configured.
    func start() {
        hasSecret = (try? secretStore.load()).flatMap { $0 } != nil
        if isEnabled && isConfigured { connect() } else { refreshIdleStatus() }
    }

    func setEnabled(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: Key.enabled)
        if on && isConfigured { connect() } else if !on { disconnect() }
    }

    /// Saves new credentials: the App ID in defaults, the secret in its Keychain item.
    /// An empty secret keeps the saved one. Reconnects when switched on.
    func saveCredentials(appID: String, secret: String) throws {
        let id = appID.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        if !secret.isEmpty {
            try secretStore.save(Data(secret.utf8))
            hasSecret = true
        }
        UserDefaults.standard.set(id, forKey: Key.appID)
        log.info("credentials saved for app \(id)")
        disconnect()
        if isEnabled && isConfigured { connect() }
    }

    func connect() {
        guard connection == nil else { return }
        guard let client = makeClient() else {
            refreshIdleStatus()
            return
        }
        let connection = FeishuConnection(client: client)
        connection.onState = { [weak self] state in self?.connectionChanged(state) }
        connection.onEvent = { [weak self] payload in self?.receive(payload) }
        self.client = client
        self.connection = connection
        bot = nil
        connection.start()
    }

    /// A client for the saved credentials; nil while either is missing.
    private func makeClient() -> FeishuClient? {
        guard isConfigured, let secret = try? secretStore.load().flatMap({ String(data: $0, encoding: .utf8) }) else { return nil }
        return FeishuClient(appID: appID, appSecret: secret)
    }

    func disconnect() {
        connection?.stop()
        connection = nil
        client = nil
        refreshIdleStatus()
    }

    /// On quit: closes the socket so Feishu stops routing events here.
    func stop() {
        connection?.stop()
        connection = nil
    }

    // MARK: Allowlist

    func name(of openID: String) -> String? {
        people.first { $0.id == openID }.map(\.name)
    }

    /// Adds someone, or renames them when already there.
    func allow(_ openID: String, name: String) {
        let id = openID.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return }
        if let index = people.firstIndex(where: { $0.id == id }) {
            people[index].name = name
        } else {
            people.append(Person(id: id, name: name))
            log.info("allowed \(id)")
        }
        savePeople()
        activity = activity.map { entry in
            var entry = entry
            if entry.strangerID == id { entry.strangerID = nil }
            return entry
        }
    }

    func remove(_ openID: String) {
        people.removeAll { $0.id == openID }
        savePeople()
        log.info("removed \(openID) from the allowlist")
    }

    /// The person's name in Feishu's contact directory. Needs `contact:user.base:readonly`.
    func lookUpName(_ openID: String) async throws -> String {
        guard let client = client ?? makeClient() else {
            throw FeishuAPI.Failure(code: -1, message: "先填写应用凭证", retryable: false)
        }
        return try await client.userName(openID: openID.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// People added before names were looked up, or whose lookup failed then: try again
    /// once connected. A typed name is never replaced.
    private func fillMissingNames() async {
        for person in people where person.name.isEmpty {
            guard let name = try? await lookUpName(person.id) else { continue }
            if let index = people.firstIndex(where: { $0.id == person.id }), people[index].name.isEmpty {
                people[index].name = name
            }
        }
        savePeople()
    }

    private func savePeople() {
        if let data = try? JSONEncoder().encode(people) { UserDefaults.standard.set(data, forKey: Key.people) }
    }

    private static func loadPeople() -> [Person] {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: Key.people) {
            return (try? JSONDecoder().decode([Person].self, from: data)) ?? []
        }
        // Moved from the first version's text field.
        let legacy = RemoteGate.parseAllowlist(defaults.string(forKey: Key.legacyAllowlist) ?? "").map { Person(id: $0, name: "") }
        if let data = try? JSONEncoder().encode(legacy) { defaults.set(data, forKey: Key.people) }
        defaults.removeObject(forKey: Key.legacyAllowlist)
        return legacy
    }

    // MARK: Sending

    var target: KnownChat? {
        let stored = UserDefaults.standard.string(forKey: Key.target)
        return chats.first { $0.id == stored } ?? chats.first
    }

    func setTarget(_ id: String) {
        UserDefaults.standard.set(id, forKey: Key.target)
    }

    /// A card to the chosen chat, to show the bot can write first.
    func sendTest() async {
        // Sending needs no long connection, only the credentials.
        guard let client = client ?? makeClient(), let target else { return }
        sendingTest = true
        defer { sendingTest = false }
        let card = FeishuCard(title: "AgentBell 测试消息", tone: .blue,
                              blocks: ["机器人可以主动发消息到这里。之后会话等你确认、做完或出错时，通知也会发到这里。"],
                              note: "发送时间 \(Date().formatted(date: .omitted, time: .standard))")
        do {
            let id = try await client.send(.card(card), to: .chat(target.id))
            note(.outgoing, messageID: id, chatKind: target.kind, chatID: target.id, type: "interactive", outcome: "已发送")
            testResult = ("已发送，去飞书里看看", false)
        } catch {
            let reason = Self.describe(error)
            log.error("test message to \(target.id) failed: \(reason)")
            note(.outgoing, messageID: "", chatKind: target.kind, chatID: target.id, type: "interactive",
                 outcome: "发送失败：\(reason)", failed: true)
            testResult = ("发送失败：\(reason)", true)
        }
    }

    // MARK: Incoming

    private func receive(_ payload: Data) {
        let event: FeishuEvent
        do {
            event = try FeishuEvent.parse(payload, appID: appID, botOpenID: bot?.openID)
        } catch {
            log.warning("unreadable event: \((error as? FeishuEvent.ParseError)?.reason ?? "unknown")")
            return
        }
        switch event {
        case .message(let message, let eventID):
            gate.allowed = Set(people.map(\.id))
            let verdict = gate.check(message, eventID: eventID)
            log.info("message \(message.messageID) from \(message.senderID) in \(message.chatID) "
                + "(\(message.chatKind.rawValue), \(message.type), sent \(Int(message.sentAt.timeIntervalSince1970))): \(verdict.rawValue)")
            // A redelivery adds no line: the first copy already has one.
            guard verdict != .duplicate else { return }
            note(.incoming, messageID: message.messageID, chatKind: message.chatKind, chatID: message.chatID,
                 senderID: message.senderID, type: message.type, outcome: Self.describe(verdict),
                 failed: verdict == .rateLimited, stranger: verdict == .notAllowed ? message.senderID : nil)
            guard verdict == .accept else { return }
            rememberChat(message)
            Task { await answer(message) }
        case .fromApp(let id):
            log.debug("ignored message \(id) from an app")
        case .foreignApp(let app):
            log.warning("ignored an event addressed to app \(app)")
        case .other(let type, let id):
            log.debug("ignored event \(id) of type \(type)")
        }
    }

    /// Answers a command with a card. The text is matched against fixed commands only;
    /// nothing in it is run. Every command goes into the log with who sent it and where.
    private func answer(_ message: RemoteMessage) async {
        guard let client else { return }
        let command = RemoteCommand.parse(message.text ?? "")
        let replied = message.repliesTo.flatMap { cardSessions[$0] }
        let card: FeishuCard
        if command == .none, replied != nil {
            card = FeishuCard(title: "现在只能查看", tone: .grey, blocks: [
                "AgentBell 对 Claude Code 是只读的，还不能把文字送进会话。回复这张卡片发 `/agent session` 可以看这个会话的详情。",
            ])
        } else {
            card = report().answer(command, about: replied)
        }
        log.info("audit: command \(Self.auditName(command)) from \(message.senderID) in \(message.chatID)"
            + (replied.map { " about session \(AppLog.short($0))" } ?? ""))
        do {
            try await client.reply(.card(card), to: message.messageID)
            update(message.messageID, outcome: "已回复 \(Self.auditName(command))", failed: false)
        } catch {
            let reason = Self.describe(error)
            log.error("reply to \(message.messageID) failed: \(reason)")
            update(message.messageID, outcome: "回复失败：\(reason)", failed: true)
        }
    }

    private func report() -> RemoteReport {
        let (live, recent, tasks) = readState?() ?? ([], [], [])
        return RemoteReport(live: live, recent: recent, tasks: tasks,
                            showContent: UserDefaults.standard.bool(forKey: Key.showContent))
    }

    private static func auditName(_ command: RemoteCommand) -> String {
        switch command {
        case .help: "help"
        case .list: "list"
        case .status: "status"
        case .sessions: "sessions"
        case .session(let id): "session \(id ?? "(replied card)")"
        case .unknown(let word): "unknown \(word.prefix(20))"
        case .none: "none"
        }
    }

    // MARK: Session notices

    /// Called with the open sessions each time they change. The first call only sets the
    /// baseline, as the notifier does: a restart announces nothing that was already so.
    func sessionsChanged(_ live: [String: Session]) {
        guard let previous = previousSessions else {
            previousSessions = live
            return
        }
        previousSessions = live
        guard connection != nil, let target, PushMode.current != .off else { return }
        let changes = Notices.changes(from: previous, to: live, prefs: Self.noticePrefs)
        guard !changes.post.isEmpty else { return }
        guard PushMode.current == .always || Self.userAway else {
            log.debug("held \(changes.post.count) session notices: the user is at the Mac")
            return
        }
        let report = report()
        for notice in changes.post {
            guard let session = live[notice.session] else { continue }
            Task { await push(report.notice(notice, session: session), about: session, kind: notice.kind, to: target) }
        }
    }

    private func push(_ card: FeishuCard, about session: Session, kind: Notice.Kind, to target: KnownChat) async {
        guard let client else { return }
        do {
            let id = try await client.send(.card(card), to: .chat(target.id))
            remember(card: id, session: session.id)
            log.info("pushed \(kind.rawValue) notice for session \(AppLog.short(session.id)) as \(id)")
            note(.outgoing, messageID: id, chatKind: target.kind, chatID: target.id, type: "interactive",
                 outcome: "会话提醒已发出")
        } catch {
            let reason = Self.describe(error)
            log.error("push for session \(AppLog.short(session.id)) failed: \(reason)")
            note(.outgoing, messageID: "", chatKind: target.kind, chatID: target.id, type: "interactive",
                 outcome: "会话提醒没发出：\(reason)", failed: true)
        }
    }

    private func remember(card: String, session: String) {
        cardSessions[card] = session
        cardOrder.append(card)
        if cardOrder.count > 200 { cardSessions[cardOrder.removeFirst()] = nil }
    }

    /// The notifier's own switches, with content always in: whether a card shows it is
    /// decided by 卡片里显示具体内容, not by the macOS banner's switch.
    private static var noticePrefs: NoticePrefs {
        let isOn = { (key: String) in UserDefaults.standard.object(forKey: key) as? Bool ?? true }
        return NoticePrefs(waiting: isOn(Notifier.Key.waiting), failed: isOn(Notifier.Key.failed), done: isOn(Notifier.Key.done),
                           showContent: true,
                           longRound: UserDefaults.standard.object(forKey: Notifier.Key.longRound) as? Double
                               ?? NoticePrefs.longRoundChoices[0])
    }

    /// No keyboard or mouse for 5 minutes, or the screen is locked.
    private static var userAway: Bool {
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        let locked = (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
        return locked || idle >= DailyReminder.awayAfter
    }

    // MARK: State

    private func connectionChanged(_ state: FeishuConnection.State) {
        switch state {
        case .stopped:
            refreshIdleStatus()
        case .connecting(let attempt):
            status = .connecting(attempt: attempt, lastError: nil, retryAt: nil)
        case .retrying(let at, let attempt, let reason):
            status = .connecting(attempt: attempt, lastError: reason, retryAt: at)
        case .failed(let reason):
            status = .failed(reason)
            connection = nil
            client = nil
        case .connected(let since):
            status = .connected(since: since, bot: bot?.name)
            if bot == nil { Task { await loadBot() } }
            if people.contains(where: { $0.name.isEmpty }) { Task { await fillMissingNames() } }
        }
    }

    /// The bot's open_id tells a mention of it from a mention of someone else.
    private func loadBot() async {
        guard let client else { return }
        do {
            let info = try await client.botInfo()
            bot = info
            if case .connected(let since, _) = status { status = .connected(since: since, bot: info.name) }
        } catch {
            log.warning("bot info unavailable: \(Self.describe(error)); any mention in a group counts")
        }
    }

    private func refreshIdleStatus() {
        status = isConfigured ? .disconnected : .notConfigured
    }

    private func note(_ direction: Activity.Direction, messageID: String, chatKind: RemoteMessage.ChatKind?, chatID: String,
                      senderID: String? = nil, type: String, outcome: String, failed: Bool = false, stranger: String? = nil) {
        let entry = Activity(at: Date(), direction: direction, messageID: messageID, chatKind: chatKind, chatID: chatID,
                             senderID: senderID, type: type, outcome: outcome, failed: failed, strangerID: stranger)
        activity = Array(([entry] + activity).prefix(Self.activityLimit))
    }

    private func update(_ messageID: String, outcome: String, failed: Bool) {
        guard let index = activity.firstIndex(where: { $0.direction == .incoming && $0.messageID == messageID }) else { return }
        activity[index].outcome = outcome
        activity[index].failed = failed
    }

    private func rememberChat(_ message: RemoteMessage) {
        var next = chats.filter { $0.id != message.chatID }
        next.insert(KnownChat(id: message.chatID, kind: message.chatKind, lastSeen: Date(),
                              person: message.chatKind == .direct ? message.senderID : nil), at: 0)
        chats = Array(next.prefix(10))
        if let data = try? JSONEncoder().encode(chats) { UserDefaults.standard.set(data, forKey: Key.chats) }
    }

    private static func loadChats() -> [KnownChat] {
        guard let data = UserDefaults.standard.data(forKey: Key.chats) else { return [] }
        return (try? JSONDecoder().decode([KnownChat].self, from: data)) ?? []
    }

    static func describe(_ verdict: RemoteGate.Verdict) -> String {
        switch verdict {
        case .accept: "已收到"
        case .duplicate: "重复投递，已忽略"
        case .notAllowed: "不在白名单，已忽略"
        case .notMentioned: "没有 @ 机器人，已忽略"
        case .unsupported: "不支持的消息类型，已忽略"
        case .rateLimited: "发得太频繁，已忽略"
        case .stale: "发出超过 2 分钟才送到，已忽略"
        }
    }

    static func describe(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? "未知错误"
    }
}
