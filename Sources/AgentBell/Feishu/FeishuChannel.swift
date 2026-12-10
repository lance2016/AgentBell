import BellCore
import CoreGraphics
import Foundation
import KeyVaultStore
import Observation

/// Feishu as a remote channel into AgentBell: settings, the connection's state for the UI,
/// and what happens to each message. It never touches Claude Code; plain text goes to the
/// small-talk model when that is switched on, with the tools the sender may use.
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
        /// Groups an allowed person wrote from, as JSON `[KnownChat]`. Before 2.35.2 it held
        /// direct chats too.
        static let chats = "feishu.chats"
        /// Where cards go, session notices and the test message: `Destination.stored`.
        /// Before 2.35.2 a bare chat_id.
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

    /// A group the bot has heard an allowed person in: somewhere it may write to.
    struct KnownChat: Codable, Equatable, Identifiable {
        let id: String
        let kind: RemoteMessage.ChatKind
        var lastSeen: Date
        /// Who wrote in a direct chat: only in what 2.35.1 saved, read to move its target.
        var person: String? = nil
        /// The group's name from Feishu, once looked up.
        var name: String? = nil
    }

    /// Where cards go. A person on the list gets a direct message by open_id, so a direct
    /// chat never has to be guessed from who wrote last; a group must be one the bot has
    /// heard an allowed person in.
    enum Destination: Hashable {
        case person(String)
        case group(String)

        /// As kept in defaults: `user:<open_id>` or `chat:<chat_id>`.
        init?(stored: String) {
            if stored.hasPrefix("user:") {
                self = .person(String(stored.dropFirst(5)))
            } else if stored.hasPrefix("chat:") {
                self = .group(String(stored.dropFirst(5)))
            } else {
                return nil
            }
        }

        var stored: String {
            switch self {
            case .person(let id): "user:\(id)"
            case .group(let id): "chat:\(id)"
            }
        }

        var recipient: FeishuAPI.Recipient {
            switch self {
            case .person(let id): .user(openID: id)
            case .group(let id): .chat(id)
            }
        }

        var id: String {
            switch self {
            case .person(let id), .group(let id): id
            }
        }

        var chatKind: RemoteMessage.ChatKind {
            switch self {
            case .person: .direct
            case .group: .group
            }
        }
    }

    /// Groups kept for 发到; the one longest silent goes first.
    static let groupLimit = 10

    /// Someone on the list and what they may do. The name is Feishu's when the contact
    /// directory gave it, else what the user typed; only kept on this Mac.
    struct Person: Codable, Equatable, Identifiable {
        let id: String
        var name: String
        var capabilities: Set<RemoteCapability>
        /// Gets access requests as cards, and may answer them there.
        var isAdmin: Bool

        init(id: String, name: String, capabilities: Set<RemoteCapability>, isAdmin: Bool = false) {
            self.id = id
            self.name = name
            self.capabilities = capabilities
            self.isAdmin = isAdmin
        }

        /// Saved before permissions existed: everything they could do then.
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(String.self, forKey: .id)
            name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
            let raw = try container.decodeIfPresent([String].self, forKey: .capabilities)
            // Sessions ticked before 2.42 are dropped: only admins see them now.
            capabilities = (raw.map { Set($0.compactMap(RemoteCapability.init(rawValue:))) } ?? RemoteCapability.legacy)
                .subtracting([.sessions])
            isAdmin = try container.decodeIfPresent(Bool.self, forKey: .isAdmin) ?? false
        }

        /// What they may really do: sessions only for an admin.
        var effective: Set<RemoteCapability> { RemoteCapability.effective(capabilities, isAdmin: isAdmin) }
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
    /// A message asking for a code review, with the text after `review`: `RemoteReviews`.
    @ObservationIgnored var onReview: ((_ message: RemoteMessage, _ text: String) -> Void)?
    /// `提需求 …`, or a reply to a requirement card (with that card's message id):
    /// `RemoteRequirements`. Only called for people allowed to ask for requirements.
    @ObservationIgnored var onRequirement: ((_ message: RemoteMessage, _ text: String, _ card: String?) -> Void)?
    /// Whether a message id is a requirement card, so a reply to it goes to `onRequirement`.
    @ObservationIgnored var isRequirementCard: ((String) -> Bool)?
    /// A button on a requirement form: `RemoteRequirements`. Nil when it is not one.
    @ObservationIgnored var onRequirementCard: ((FeishuEvent.CardAction) -> Data?)?
    /// Feishu refused a reaction for good, such as without the permission: no more tries
    /// until the next connection.
    @ObservationIgnored private var reactionsRefused = false
    /// A requirement the small-talk model wrote down: stores it as a draft, replies with its
    /// card and returns its code. `document` is the one read for it, if any. Offered as a
    /// tool only while set.
    /// `我的需求`: the card listing what this open_id asked for.
    @ObservationIgnored var myRequirements: ((_ openID: String) -> FeishuCard)?
    @ObservationIgnored var draftRequirement: ((_ message: RemoteMessage, _ draft: RequirementDraft,
                                                _ document: FeishuDocument.Info?) async -> String)?
    /// The document small talk last read while answering a message, by its message id: a
    /// requirement drafted after it records it as the source.
    @ObservationIgnored private var documentsRead: [String: FeishuDocument.Info] = [:]
    /// People who let the bot read documents as them; Settings lists and removes them.
    let documentGrants = DocumentGrants()
    /// Strangers told once that they have no permission, by open_id: one notice a day each.
    @ObservationIgnored private var strangersTold: [String: Date] = [:]
    /// The session each pushed card was about, by the card's message id: a reply to the
    /// card means that session, however many run side by side.
    @ObservationIgnored private var cardSessions: [String: String] = [:]
    @ObservationIgnored private var cardOrder: [String] = []
    @ObservationIgnored private var previousSessions: [String: Session]?
    private static let activityLimit = 30

    private(set) var status: Status = .notConfigured
    private(set) var activity: [Activity] = []
    private(set) var people: [Person] = FeishuChannel.loadPeople()
    private(set) var groups: [KnownChat]
    private var storedTarget: Destination?
    /// What the last 发送测试消息 did, for its description line.
    private(set) var testResult: (text: String, failed: Bool)?
    private(set) var sendingTest = false
    private(set) var hasSecret = false
    /// Answers plain text when switched on and configured.
    let chat = FeishuChat()
    /// 申请开通 and its approval.
    let access = RemoteAccess()

    @ObservationIgnored private var connection: FeishuConnection?
    @ObservationIgnored private var client: FeishuClient?
    @ObservationIgnored private var bot: FeishuAPI.BotInfo?
    @ObservationIgnored private var gate = RemoteGate(allowed: [])
    @ObservationIgnored private let log = AppLog("feishu")
    @ObservationIgnored private let secretStore = KeychainBackend(
        service: "\(Bundle.main.bundleIdentifier ?? "agent-bell").feishu",
        label: "\(AppBrand.displayName) · 飞书 App Secret"
    )

    init() {
        let (groups, target) = Self.loadGroupsAndTarget()
        self.groups = groups
        storedTarget = target
        access.channel = self
        makeTargetAdminIfNone()
    }

    /// Up to 2.41 anyone with 查看会话 saw sessions. Now only admins do: when there is none
    /// yet, the person session notices went to, the Mac's own user, becomes one, so the
    /// upgrade does not lock them out.
    private func makeTargetAdminIfNone() {
        guard !people.contains(where: \.isAdmin), case .person(let id)? = storedTarget,
              let index = people.firstIndex(where: { $0.id == id }) else { return }
        people[index].isAdmin = true
        savePeople()
        log.info("made \(id), the notice target, an admin: sessions are admins' only")
    }

    var appID: String { UserDefaults.standard.string(forKey: Key.appID) ?? "" }
    var isEnabled: Bool { UserDefaults.standard.bool(forKey: Key.enabled) }
    var isConfigured: Bool { !appID.isEmpty && hasSecret }

    /// At launch: connects when switched on and configured.
    func start() {
        hasSecret = (try? secretStore.load()).flatMap { $0 } != nil
        chat.start()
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

    /// What someone may do; nothing for a stranger.
    func capabilities(of openID: String) -> Set<RemoteCapability> {
        people.first { $0.id == openID }?.effective ?? []
    }

    /// Adds someone, or changes their name and permissions when already there. `isAdmin`
    /// nil keeps what they had.
    func allow(_ openID: String, name: String, capabilities: Set<RemoteCapability>, isAdmin: Bool? = nil) {
        let id = openID.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return }
        let capabilities = capabilities.subtracting([.sessions])
        if let index = people.firstIndex(where: { $0.id == id }) {
            people[index].name = name
            people[index].capabilities = capabilities
            if let isAdmin { people[index].isAdmin = isAdmin }
        } else {
            people.append(Person(id: id, name: name, capabilities: capabilities, isAdmin: isAdmin ?? false))
        }
        log.info("permissions of \(id): \(capabilities.sorted().map(\.rawValue).joined(separator: ","))")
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
        documentGrants.remove(openID)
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
            let name: String
            do {
                name = try await lookUpName(person.id)
            } catch {
                log.warning("no name for \(person.id): \(Self.describe(error))")
                continue
            }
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
        let legacy = RemoteGate.parseAllowlist(defaults.string(forKey: Key.legacyAllowlist) ?? "")
            .map { Person(id: $0, name: "", capabilities: RemoteCapability.legacy) }
        if let data = try? JSONEncoder().encode(legacy) { defaults.set(data, forKey: Key.people) }
        defaults.removeObject(forKey: Key.legacyAllowlist)
        return legacy
    }

    // MARK: Sending

    /// Where session notices may go: the admins, each in a direct chat. Never a group:
    /// what runs on this Mac is not for everyone there.
    var destinations: [Destination] {
        people.filter(\.isAdmin).map { .person($0.id) }
    }

    /// The one picked, while it is still an admin; else the first admin.
    var target: Destination? {
        let destinations = destinations
        if let storedTarget, destinations.contains(storedTarget) { return storedTarget }
        return destinations.first
    }

    func setTarget(_ destination: Destination) {
        storedTarget = destination
        UserDefaults.standard.set(destination.stored, forKey: Key.target)
    }

    /// A person by name, a group by its Feishu name; the id's end until a name is known.
    func title(of destination: Destination) -> String {
        switch destination {
        case .person(let id):
            let name = name(of: id) ?? ""
            return "私聊 · " + (name.isEmpty ? "…\(id.suffix(6))" : name)
        case .group(let id):
            let name = groups.first { $0.id == id }?.name ?? ""
            return "群聊 · " + (name.isEmpty ? "…\(id.suffix(6))" : name)
        }
    }

    /// A group still known only by its id.
    func isUnnamed(_ destination: Destination) -> Bool {
        guard case .group(let id) = destination else { return false }
        return (groups.first { $0.id == id }?.name ?? "").isEmpty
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
            let id = try await client.send(.card(card), to: target.recipient)
            note(.outgoing, messageID: id, chatKind: target.chatKind, chatID: target.id, type: "interactive", outcome: "已发送")
            testResult = ("已发送，去飞书里看看", false)
        } catch {
            let reason = Self.describe(error)
            log.error("test message to \(target.id) failed: \(reason)")
            note(.outgoing, messageID: "", chatKind: target.chatKind, chatID: target.id, type: "interactive",
                 outcome: "发送失败：\(reason)", failed: true)
            testResult = ("发送失败：\(reason)", true)
            forgetIfGone(error, target)
        }
    }

    // MARK: Incoming

    /// An event from the long connection. Returns what goes back in its acknowledgement:
    /// only a button click has an answer.
    private func receive(_ payload: Data) -> Data? {
        let event: FeishuEvent
        do {
            event = try FeishuEvent.parse(payload, appID: appID, botOpenID: bot?.openID)
        } catch {
            log.warning("unreadable event: \((error as? FeishuEvent.ParseError)?.reason ?? "unknown")")
            return nil
        }
        switch event {
        case .cardAction(let click, let eventID):
            log.info("card action \(eventID) from \(click.operatorID) on \(click.messageID)")
            if let answer = access.handle(click) { return answer }
            if let answer = onRequirementCard?(click) { return answer }
            if let command = MenuCommand.parse(click.value) { return menu(command, click) }
            return nil
        case .message(let message, let eventID):
            gate.allowed = Set(people.filter { !$0.effective.isEmpty }.map(\.id))
            let verdict = gate.check(message, eventID: eventID)
            log.info("message \(message.messageID) from \(message.senderID) in \(message.chatID) "
                + "(\(message.chatKind.rawValue), \(message.type), sent \(Int(message.sentAt.timeIntervalSince1970))): \(verdict.rawValue)")
            // A redelivery adds no line: the first copy already has one.
            guard verdict != .duplicate else { return nil }
            note(.incoming, messageID: message.messageID, chatKind: message.chatKind, chatID: message.chatID,
                 senderID: message.senderID, type: message.type, outcome: Self.describe(verdict),
                 failed: verdict == .rateLimited, stranger: verdict == .notAllowed ? message.senderID : nil)
            if verdict == .notAllowed { Task { await tellStranger(message) } }
            guard verdict == .accept else { return nil }
            // Groups are offered for session notices only where someone who may see them asked.
            if message.chatKind == .group, capabilities(of: message.senderID).contains(.sessions) {
                rememberGroup(message.chatID)
            }
            Task { await answer(message) }
        case .fromApp(let id):
            log.debug("ignored message \(id) from an app")
        case .foreignApp(let app):
            log.warning("ignored an event addressed to app \(app)")
        case .other(let type, let id):
            log.debug("ignored event \(id) of type \(type)")
        }
        return nil
    }

    /// Answers a command with a card. The text is matched against fixed commands only;
    /// nothing in it is run. Every command goes into the log with who sent it and where.
    /// Each kind of request needs its own permission; help shows only what the person has.
    private func answer(_ message: RemoteMessage) async {
        let granted = capabilities(of: message.senderID)
        let command = RemoteCommand.parse(message.text ?? "")
        let replied = message.repliesTo.flatMap { cardSessions[$0] }
        let requirementCard = message.repliesTo.flatMap { isRequirementCard?($0) == true ? $0 : nil }

        // What the message asks for: a reply to a requirement card is about that requirement,
        // plain text is small talk when that is on, otherwise the command decides.
        let needed: RemoteCapability?
        if requirementCard != nil, command == .none {
            needed = .requirements
        } else if command == .none {
            needed = replied != nil ? .sessions : chat.isActive && granted.contains(.chat) ? .chat : nil
        } else {
            needed = command.capability
        }
        if let needed, !granted.contains(needed) {
            log.info("audit: denied \(needed.rawValue) to \(message.senderID) in \(message.chatID)")
            await reply(RemoteReport.deniedCard(needed), to: message.messageID, outcome: "没有「\(needed.title)」权限")
            return
        }

        if command == .myRequirements, let card = myRequirements?(message.senderID) {
            log.info("audit: command myRequirements from \(message.senderID) in \(message.chatID)")
            await reply(card, to: message.messageID, outcome: "已回复我的需求")
            return
        }
        if needed == .requirements {
            log.info("audit: requirement from \(message.senderID) in \(message.chatID)")
            // 提需求 starts a new one even under a card; anything else under one is about it.
            if case .requirement(let rest) = command {
                onRequirement?(message, rest, nil)
            } else {
                onRequirement?(message, message.text ?? "", requirementCard)
            }
            return
        }
        if case .review(let text) = command {
            log.info("audit: command review from \(message.senderID) in \(message.chatID)")
            onReview?(message, text)
            return
        }
        if needed == .chat {
            await smallTalk(message)
            return
        }
        let card: FeishuCard
        switch command {
        case .none where replied != nil:
            card = FeishuCard(title: "现在只能查看", tone: .grey, blocks: [
                "AgentBell 对 Claude Code 是只读的，还不能把文字送进会话。回复这张卡片发 `/agent session` 可以看这个会话的详情。",
            ])
        case .help, .none:
            card = RemoteReport.helpCard(for: granted, inGroup: message.chatKind == .group)
        case .unknown(let word):
            card = RemoteReport.helpCard(for: granted, unknownWord: word, inGroup: message.chatKind == .group)
        default:
            card = report().answer(command, about: replied)
        }
        log.info("audit: command \(Self.auditName(command)) from \(message.senderID) in \(message.chatID)"
            + (replied.map { " about session \(AppLog.short($0))" } ?? ""))
        // Sessions are for the admin's eyes: asked in a group, they go to a direct chat.
        if needed == .sessions, message.chatKind == .group {
            let sent = await send(card, to: .person(message.senderID), outcome: "会话信息已私聊发出") != nil
            await reply(sent ? Self.sentPrivately : Self.notSentPrivately, to: message.messageID,
                        outcome: sent ? "会话信息改为私聊发送" : "会话信息没能私聊发出")
            return
        }
        await reply(card, to: message.messageID, outcome: "已回复 \(Self.auditName(command))")
    }

    static let sentPrivately = FeishuCard(title: "", tone: .grey, blocks: ["会话信息只在私聊里看，已经私聊发给你了。"])
    static let notSentPrivately = FeishuCard(title: "", tone: .grey,
                                             blocks: ["会话信息只在私聊里看。私聊没发出去，直接私聊机器人发同样的指令。"])

    /// A help card button: the command runs as if typed, answered under the help card.
    /// The click's own answer is only a toast when it is refused.
    private func menu(_ command: MenuCommand, _ click: FeishuEvent.CardAction) -> Data? {
        guard capabilities(of: click.operatorID).contains(command.capability) else {
            log.info("audit: denied menu \(command.rawValue) to \(click.operatorID)")
            return FeishuAPI.cardAnswer(toast: "你还没有「\(command.capability.title)」的权限", kind: .error, card: nil)
        }
        log.info("audit: menu \(command.rawValue) from \(click.operatorID) in \(click.chatID)")
        switch command {
        case .list, .status:
            // Sessions go to the admin's direct chat, wherever the help card was.
            let card = report().answer(command == .list ? .list : .status)
            Task { await send(card, to: .person(click.operatorID), outcome: "已私聊回复菜单 \(command.rawValue)") }
            return FeishuAPI.cardAnswer(toast: "已私聊发给你", kind: .info, card: nil)
        case .requirement:
            Task { await reply(RequirementCards.blankForm, to: click.messageID, outcome: "已回复菜单 \(command.rawValue)") }
            return nil
        case .myRequirements:
            guard let card = myRequirements?(click.operatorID) else { return nil }
            Task { await reply(card, to: click.messageID, outcome: "已回复菜单 \(command.rawValue)") }
            return nil
        }
    }

    /// Marks a message as being worked on, for work that takes a while. Returns the mark,
    /// for `settle`; nil when Feishu would not take it.
    func markWorking(_ messageID: String) async -> String? {
        guard !reactionsRefused, let client = client ?? makeClient() else { return nil }
        do {
            return try await client.addReaction(to: messageID, emoji: Self.workingEmoji)
        } catch {
            noteReactionFailure(error)
            return nil
        }
    }

    /// Swaps the working mark for done or failed.
    func settle(_ messageID: String, mark: String?, ok: Bool) async {
        guard let mark, !reactionsRefused, let client = client ?? makeClient() else { return }
        do {
            try await client.removeReaction(from: messageID, reaction: mark)
            _ = try await client.addReaction(to: messageID, emoji: ok ? Self.doneEmoji : Self.failedEmoji)
        } catch {
            noteReactionFailure(error)
        }
    }

    static let workingEmoji = "OnIt"
    static let doneEmoji = "DONE"
    static let failedEmoji = "CrossMark"

    private func noteReactionFailure(_ error: Error) {
        let failure = error as? FeishuAPI.Failure
        log.warning("reaction failed: \(Self.describe(error))")
        // Missing the permission: every later try would fail the same way.
        if let code = failure?.code, [99_991_672, 99_991_679].contains(code) { reactionsRefused = true }
    }

    /// Someone not on the list @-ed the bot or wrote to it: tell them once a day, so a
    /// colleague is not left wondering. The card's 申请开通 goes to the admins; 加入名单 in
    /// 最近通信 still works. A message that arrived late is not answered.
    private func tellStranger(_ message: RemoteMessage, now: Date = Date()) async {
        guard now.timeIntervalSince(message.sentAt) <= gate.maxAge else { return }
        if let told = strangersTold[message.senderID], now.timeIntervalSince(told) < 24 * 3600 { return }
        strangersTold[message.senderID] = now
        await reply(AccessCards.stranger(appName: AppBrand.displayName), to: message.messageID,
                    outcome: "不在名单，已提示对方申请开通")
    }

    /// Plain text to the configured model, with the tools the sender may use; its answer,
    /// or why there is none, goes under the message. The log gets who and where, never the
    /// text. The answer is written into a streaming card as it arrives; without one (no
    /// `cardkit:card:write`, say) it comes whole.
    private func smallTalk(_ message: RemoteMessage) async {
        log.info("audit: chat from \(message.senderID) in \(message.chatID)")
        guard let client = client ?? makeClient() else { return }
        let tools = RemoteChatTool.offered(to: capabilities(of: message.senderID))
            .filter { $0 != .createRequirement || draftRequirement != nil }
        let card = AnswerCard(client: client, replyingTo: message.messageID)
        defer { documentsRead[message.messageID] = nil }
        do {
            let outcome = try await chat.converse(
                message.text ?? "", in: message.chatID, label: chatLabel(message), tools: tools,
                run: { call in await self.run(call, for: message, offered: tools, card: card) },
                onText: { text in card.show(RemoteChat.cardText(text)) }
            )
            switch outcome {
            case .answer(let answer):
                if await card.finish(RemoteChat.cardText(answer), summary: RemoteReport.clip(answer, 40)) {
                    update(message.messageID, outcome: "已闲聊回复", failed: false)
                } else {
                    await reply(RemoteChat.card(answer), to: message.messageID,
                                outcome: card.isOpen ? "已闲聊回复（流式卡片没写上）" : "已闲聊回复")
                }
            case .handled(let note):
                // Text shown before the tool ran ends with what the tool did.
                _ = await card.finish(note, summary: RemoteReport.clip(note, 40))
            }
        } catch {
            let reason = FeishuChat.describe(error)
            log.error("chat for \(message.messageID) failed: \(reason)")
            if await card.finish(RemoteChat.failureText(reason), summary: "没能回答") {
                update(message.messageID, outcome: "闲聊没回答：\(reason)", failed: true)
            } else {
                await reply(RemoteChat.failureCard(reason), to: message.messageID, outcome: "闲聊没回答：\(reason)", failed: true)
            }
        }
    }

    /// One tool call of the model. Only tools offered to this sender run; what comes back
    /// goes to the model, which never sees ids beyond this chat's.
    private func run(_ call: ChatToolCall, for message: RemoteMessage, offered: [RemoteChatTool],
                     card: AnswerCard) async -> FeishuChat.ToolResult {
        guard let tool = RemoteChatTool(rawValue: call.name), offered.contains(tool) else {
            log.warning("model asked for tool \(call.name.prefix(40)), not offered")
            return .reply("没有这个工具：\(call.name.prefix(40))")
        }
        switch tool {
        case .readMessages:
            return .reply(await readMessages(call.arguments, for: message, card: card))
        case .readDocument:
            return .reply(await readDocument(call.arguments, for: message, card: card))
        case .createRequirement:
            guard let draftRequirement, let draft = RequirementDraft.parse(modelAnswer: call.arguments)?.first else {
                return .reply("参数不对：至少要有 title")
            }
            log.info("audit: requirement from \(message.senderID) in \(message.chatID), written down by the model")
            let code = await draftRequirement(message, draft, documentsRead[message.messageID])
            return .done("已整理成需求草稿 \(code)，见下面的卡片")
        }
    }

    /// The chat's messages in the range the model asked for, as a transcript; or why they
    /// could not be read, for the model to pass on.
    private func readMessages(_ arguments: String, for message: RemoteMessage, card: AnswerCard) async -> String {
        let query: ChatHistory.Query
        do {
            query = try ChatHistory.query(arguments: arguments)
        } catch {
            return "参数不对：\(FeishuChat.describe(error))"
        }
        guard let client = client ?? makeClient() else { return "读取失败：飞书没有配置好" }
        card.show("正在读这里的聊天记录…")
        log.info("audit: \(message.senderID) had the model read \(message.chatID) from \(Int(query.start.timeIntervalSince1970)) "
            + "to \(Int(query.end.timeIntervalSince1970)), at most \(query.limit)")
        let read: (entries: [ChatHistory.Entry], truncated: Bool)
        do {
            read = try await client.messages(chatID: message.chatID, query: query)
        } catch {
            let reason = Self.describe(error)
            log.error("reading \(message.chatID) failed: \(reason)")
            if let failure = error as? FeishuAPI.Failure, [99_991_672, 99_991_679].contains(failure.code) {
                return "读取失败：机器人应用缺少读消息的权限（获取群组中所有消息 im:message.group_msg、"
                    + "读取单聊和群组消息 im:message:readonly），请管理员在飞书开放平台开通后发布新版本"
            }
            return "读取失败：\(reason)"
        }
        var names = Dictionary(people.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        if message.chatKind == .group {
            do {
                names.merge(try await client.memberNames(chatID: message.chatID)) { _, member in member }
            } catch {
                log.warning("no member names for \(message.chatID): \(Self.describe(error))")
            }
        }
        names[appID] = bot?.name ?? AppBrand.displayName
        log.info("read \(read.entries.count) messages of \(message.chatID)" + (read.truncated ? ", more left out" : ""))
        return ChatHistory.transcript(read.entries, query: query, truncated: read.truncated, names: names)
    }

    /// The text of the document the model was given a link to; or why it could not be read,
    /// for the model to pass on. Read as the app first; a document not shared with it is
    /// read as the asker, once they have agreed, and never as anyone else.
    private func readDocument(_ arguments: String, for message: RemoteMessage, card: AnswerCard) async -> String {
        let link: FeishuDocument.Link
        let url: String
        do {
            (link, url) = try FeishuDocument.link(arguments: arguments)
        } catch {
            return "读取失败：\(FeishuChat.describe(error))"
        }
        guard let client = client ?? makeClient() else { return "读取失败：飞书没有配置好" }
        card.show("正在读飞书文档…")
        log.info("audit: \(message.senderID) had the model read a document in \(message.chatID): \(link)")
        do {
            return try await fetchDocument(link, url: url, userToken: nil, client: client, for: message)
        } catch where Self.isDenied(error) {
            log.info("the app may not read that document; trying as \(message.senderID)")
        } catch {
            return documentFailure(error, for: message)
        }
        // The asker's grant reads only what the asker pointed at: a link the model found in
        // the chat or in another document could be someone else's way to reach their files.
        guard FeishuDocument.links(in: message.text).contains(link) else {
            log.warning("not reading \(link) as \(message.senderID): the link is not in their message")
            return "读取失败：机器人没有这篇文档的权限。用提问人的授权读文档，只读他自己这条消息里贴出的链接；请他把链接直接发过来"
        }
        guard let token = await documentGrants.token(for: message.senderID, client: client) else {
            return await askForGrant(message, client: client)
        }
        do {
            return try await fetchDocument(link, url: url, userToken: token, client: client, for: message)
        } catch where Self.isDenied(error) {
            return "读取失败：提问人自己也没有这篇文档的权限。请文档所有者给他开权限，或把机器人应用加为协作者"
        } catch let failure as FeishuAPI.Failure where [99_991_668, 99_991_677].contains(failure.code) {
            documentGrants.remove(message.senderID)
            return "读取失败：提问人的授权失效了，再问一次会重新私聊发授权链接"
        } catch {
            return documentFailure(error, for: message)
        }
    }

    private func fetchDocument(_ link: FeishuDocument.Link, url: String, userToken: String?, client: FeishuClient,
                               for message: RemoteMessage) async throws -> String {
        let read = try await client.document(link, url: url, userToken: userToken)
        documentsRead[message.messageID] = read.info
        log.info("read document \(read.info.id) as \(userToken == nil ? "the app" : message.senderID), \(read.text.count) characters")
        return FeishuDocument.text(read.info, content: read.text)
    }

    /// Sends the asker a link to let the bot read as them, in a direct chat only: whoever
    /// agrees on it is checked to be them.
    private func askForGrant(_ message: RemoteMessage, client: FeishuClient) async -> String {
        let person = message.senderID
        do {
            let sent = try await documentGrants.ask(person, client: client) { [weak self] card in
                await self?.send(card, to: .person(person), outcome: "文档授权")
            }
            return "读取失败：机器人没有这篇文档的权限。" + (sent ? "已经私聊给提问人发了授权链接" : "之前已经私聊给提问人发过授权链接")
                + "：授权机器人用他自己的身份读文档后，再问一次就行。也可以请文档所有者把机器人应用加为协作者"
        } catch {
            log.error("asking \(person) for a document grant failed: \(Self.describe(error))")
            return "读取失败：机器人没有这篇文档的权限，也没能发出授权链接（\(Self.describe(error))）。"
                + "请文档所有者把机器人应用加为协作者"
        }
    }

    /// The document is there but not for this caller.
    private static func isDenied(_ error: Error) -> Bool {
        [1_770_032, 1_770_002, 131_006].contains((error as? FeishuAPI.Failure)?.code)
    }

    /// Feishu's other refusals in words the asker can act on.
    private func documentFailure(_ error: Error, for message: RemoteMessage) -> String {
        let reason = Self.describe(error)
        log.error("reading a document for \(message.messageID) failed: \(reason)")
        switch (error as? FeishuAPI.Failure)?.code {
        case 99_991_672, 99_991_679:
            return "读取失败：机器人应用缺少读文档的权限（查看新版文档 docx:document:readonly、查看知识库 wiki:wiki:readonly），"
                + "请管理员在飞书开放平台开通后发布新版本"
        default:
            return "读取失败：\(reason)"
        }
    }

    /// Where a message came from and who sent it, as Settings lists remembered chats.
    private func chatLabel(_ message: RemoteMessage) -> String {
        let sender = name(of: message.senderID).flatMap { $0.isEmpty ? nil : $0 } ?? "…\(message.senderID.suffix(6))"
        guard message.chatKind == .group else { return "私聊 · \(sender)" }
        let group = groups.first { $0.id == message.chatID }?.name ?? ""
        return "群聊 · \(group.isEmpty ? "…\(message.chatID.suffix(6))" : group) · \(sender)"
    }

    /// Replies under a message, in the chat it came from, and notes the outcome on that
    /// message's 最近通信 line. A review's answers come later, but go the same way.
    /// Returns the reply's message id, nil when it could not be sent.
    @discardableResult
    func reply(_ card: FeishuCard, to messageID: String, outcome: String, failed: Bool = false) async -> String? {
        guard isSwitchedOn(outcome), let client = client ?? makeClient() else { return nil }
        do {
            let id = try await client.reply(.card(card), to: messageID)
            update(messageID, outcome: outcome, failed: failed)
            return id
        } catch {
            let reason = Self.describe(error)
            log.error("reply to \(messageID) failed: \(reason)")
            update(messageID, outcome: "回复失败：\(reason)", failed: true)
            return nil
        }
    }

    /// Switched off, the bot writes nothing, though the credentials would still let it: a
    /// requirement's progress or an approval made on the Mac stays on the Mac.
    private func isSwitchedOn(_ outcome: String) -> Bool {
        guard isEnabled else {
            log.info("not sent, the bot is switched off: \(outcome)")
            return false
        }
        return true
    }

    /// A new message to a person or a group, noted in 最近通信. Returns its id, nil when it
    /// could not be sent.
    @discardableResult
    func send(_ card: FeishuCard, to destination: Destination, outcome: String) async -> String? {
        guard isSwitchedOn(outcome), let client = client ?? makeClient() else { return nil }
        do {
            let id = try await client.send(.card(card), to: destination.recipient)
            note(.outgoing, messageID: id, chatKind: destination.chatKind, chatID: destination.id, type: "interactive",
                 outcome: outcome)
            return id
        } catch {
            let reason = Self.describe(error)
            log.error("card to \(destination.id) failed: \(reason)")
            note(.outgoing, messageID: "", chatKind: destination.chatKind, chatID: destination.id, type: "interactive",
                 outcome: "没发出：\(reason)", failed: true)
            return nil
        }
    }

    /// A group's name when it is already known here; nil for a direct chat or a group
    /// never named.
    func knownGroupName(_ chatID: String) -> String? {
        groups.first { $0.id == chatID }?.name.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// A group's name: the one kept for 发到, else asked from Feishu (needs 获取群组信息).
    func groupName(_ chatID: String) async -> String? {
        if let name = groups.first(where: { $0.id == chatID })?.name, !name.isEmpty { return name }
        guard let client = client ?? makeClient() else { return nil }
        return try? await client.chatName(chatID: chatID)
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
        case .review: "review"
        case .requirement: "requirement"
        case .myRequirements: "myRequirements"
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

    private func push(_ card: FeishuCard, about session: Session, kind: Notice.Kind, to target: Destination) async {
        guard let client else { return }
        do {
            let id = try await client.send(.card(card), to: target.recipient)
            remember(card: id, session: session.id)
            log.info("pushed \(kind.rawValue) notice for session \(AppLog.short(session.id)) as \(id)")
            note(.outgoing, messageID: id, chatKind: target.chatKind, chatID: target.id, type: "interactive",
                 outcome: "会话提醒已发出")
        } catch {
            let reason = Self.describe(error)
            log.error("push for session \(AppLog.short(session.id)) failed: \(reason)")
            note(.outgoing, messageID: "", chatKind: target.chatKind, chatID: target.id, type: "interactive",
                 outcome: "会话提醒没发出：\(reason)", failed: true)
            forgetIfGone(error, target)
        }
    }

    /// The end of a review started in the window: to 发到, on the same terms as a session
    /// notice. One asked for from Feishu is answered under its message instead.
    func pushReview(_ card: FeishuCard) async {
        guard connection != nil, let client, let target, PushMode.current != .off else { return }
        guard PushMode.current == .always || Self.userAway else {
            log.debug("held a review card: the user is at the Mac")
            return
        }
        do {
            let id = try await client.send(.card(card), to: target.recipient)
            log.info("pushed a review card as \(id)")
            note(.outgoing, messageID: id, chatKind: target.chatKind, chatID: target.id, type: "interactive",
                 outcome: "审查结果已发出")
        } catch {
            let reason = Self.describe(error)
            log.error("review card push failed: \(reason)")
            note(.outgoing, messageID: "", chatKind: target.chatKind, chatID: target.id, type: "interactive",
                 outcome: "审查结果没发出：\(reason)", failed: true)
            forgetIfGone(error, target)
        }
    }

    /// Feishu says the bot is no longer in the group: it leaves 发到, and so does the
    /// choice of it, so a later @ there does not quietly make it the target again.
    private func forgetIfGone(_ error: Error, _ target: Destination) {
        guard case .group(let id) = target, (error as? FeishuAPI.Failure)?.code == 230_002 else { return }
        let next = Self.forgetting(id, groups: groups, target: storedTarget)
        groups = next.groups
        storedTarget = next.target
        saveGroups()
        if let target = next.target {
            UserDefaults.standard.set(target.stored, forKey: Key.target)
        } else {
            UserDefaults.standard.removeObject(forKey: Key.target)
        }
        log.info("the bot is no longer in group \(id): removed from the destinations")
    }

    static func forgetting(_ chatID: String, groups: [KnownChat], target: Destination?) -> (groups: [KnownChat], target: Destination?) {
        (groups.filter { $0.id != chatID }, target == .group(chatID) ? nil : target)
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
            reactionsRefused = false
            if bot == nil { Task { await loadBot() } }
            if people.contains(where: { $0.name.isEmpty }) { Task { await fillMissingNames() } }
            if groups.contains(where: { ($0.name ?? "").isEmpty }) { Task { await fillGroupNames() } }
        }
    }

    /// The bot's open_id tells a mention of it from a mention of someone else.
    private func loadBot() async {
        guard let client else { return }
        do {
            let info = try await client.botInfo()
            // Reconnected with other credentials meanwhile: this is another app's bot.
            guard self.client === client else { return }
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

    private func rememberGroup(_ chatID: String) {
        let isNew = !groups.contains { $0.id == chatID }
        groups = Self.remembering(chatID, in: groups, at: Date())
        saveGroups()
        if isNew { Task { await fillGroupNames() } }
    }

    /// Groups keep the order they were first heard in, so the menu does not shuffle with
    /// every message; past `groupLimit` the one longest silent goes.
    static func remembering(_ chatID: String, in groups: [KnownChat], at date: Date) -> [KnownChat] {
        var next = groups
        if let index = next.firstIndex(where: { $0.id == chatID }) {
            next[index].lastSeen = date
            return next
        }
        next.append(KnownChat(id: chatID, kind: .group, lastSeen: date))
        if next.count > groupLimit, let oldest = next.indices.min(by: { next[$0].lastSeen < next[$1].lastSeen }) {
            next.remove(at: oldest)
        }
        return next
    }

    /// Names for groups known only by id. Needs the app's 获取群组信息 permission; without
    /// it the menu keeps the id's end.
    private func fillGroupNames() async {
        guard let client else { return }
        for group in groups where (group.name ?? "").isEmpty {
            do {
                let name = try await client.chatName(chatID: group.id)
                if let index = groups.firstIndex(where: { $0.id == group.id }) { groups[index].name = name }
            } catch {
                log.warning("no name for group \(group.id): \(Self.describe(error))")
            }
        }
        saveGroups()
    }

    private func saveGroups() {
        if let data = try? JSONEncoder().encode(groups) { UserDefaults.standard.set(data, forKey: Key.chats) }
    }

    private static func loadGroupsAndTarget() -> (groups: [KnownChat], target: Destination?) {
        let defaults = UserDefaults.standard
        let chats = defaults.data(forKey: Key.chats).flatMap { try? JSONDecoder().decode([KnownChat].self, from: $0) } ?? []
        let moved = migrate(chats: chats, target: defaults.string(forKey: Key.target))
        if let data = try? JSONEncoder().encode(moved.groups) { defaults.set(data, forKey: Key.chats) }
        if let target = moved.target { defaults.set(target.stored, forKey: Key.target) } else { defaults.removeObject(forKey: Key.target) }
        return moved
    }

    /// Up to 2.35.1 every chat heard in was kept, direct ones too, and the target was a bare
    /// chat_id. Direct chats are now the people themselves; a direct target becomes its
    /// person when 2.35.1 noted who, else falls back to the first destination.
    static func migrate(chats: [KnownChat], target: String?) -> (groups: [KnownChat], target: Destination?) {
        let groups = chats.filter { $0.kind == .group }
        guard let target, !target.isEmpty else { return (groups, nil) }
        if let destination = Destination(stored: target) { return (groups, destination) }
        guard let chat = chats.first(where: { $0.id == target }) else { return (groups, nil) }
        switch chat.kind {
        case .group: return (groups, .group(chat.id))
        case .direct: return (groups, chat.person.map(Destination.person))
        }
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
