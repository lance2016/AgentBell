import BellCore
import BellSupport
import BellUI
import CoreGraphics
import Foundation
import Observation

/// Feishu as a remote channel into LUMO: the bots (one per company, `FeishuBot`), who
/// may use them, and what happens to each message. Whatever comes in through a bot is
/// answered through it. It never touches Claude Code; plain text goes to the small-talk
/// model when that is switched on, with the tools the sender may use.
@MainActor
@Observable
final class FeishuChannel {
    enum Key {
        /// The bots, as JSON `[FeishuBot.Config]`.
        static let bots = "feishu.bots"
        /// Up to 2.46 the one bot's switch and App ID; moved into `bots` once.
        static let legacyEnabled = "feishu.enabled"
        static let legacyAppID = "feishu.appID"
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
        /// The App ID of the bot that heard it.
        var bot: String? = nil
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
        /// The App ID of the bot they talk to: their open_id is that bot's.
        var bot: String
        /// The custom tools ticked for them, by id; an admin has every one without a tick.
        var tools: Set<String>

        init(id: String, name: String, capabilities: Set<RemoteCapability>, isAdmin: Bool = false, bot: String = "",
             tools: Set<String> = []) {
            self.id = id
            self.bot = bot
            self.name = name
            self.capabilities = capabilities
            self.isAdmin = isAdmin
            self.tools = tools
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
            bot = try container.decodeIfPresent(String.self, forKey: .bot) ?? ""
            tools = try container.decodeIfPresent(Set<String>.self, forKey: .tools) ?? []
        }

        /// What they may really do: everything for an admin, their ticks for anyone else.
        var effective: Set<RemoteCapability> { RemoteCapability.effective(capabilities, isAdmin: isAdmin) }
        /// Whether the bot answers them at all.
        var hasAccess: Bool { !effective.isEmpty || !tools.isEmpty }
    }

    /// What the channel reads of LUMO: open and recent sessions, and the tasks. Set by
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
    /// People who let the bot act as them; Settings lists and removes them.
    let userGrants = UserGrants()
    /// 今天的会 and the calendar tool: each person's own meetings.
    let meetings = RemoteCalendar()
    /// 早报 for admins, on workday mornings and when asked.
    let briefs = MorningBriefs()
    /// Strangers told once that they have no permission, by open_id: one notice a day each.
    @ObservationIgnored private var strangersTold: [String: Date] = [:]
    /// The session each pushed card was about, by the card's message id: a reply to the
    /// card means that session, however many run side by side.
    @ObservationIgnored private var cardSessions: [String: String] = [:]
    @ObservationIgnored private var cardOrder: [String] = []
    @ObservationIgnored private var previousSessions: [String: Session]?

    /// In the order they were added. Settable for `addBot` and `removeBot` in the extension;
    /// nothing else changes it.
    var bots: [FeishuBot] = []
    private(set) var people: [Person]
    var groups: [KnownChat]
    private var storedTarget: Destination?
    /// What the last 发送测试消息 did, for its description line.
    private(set) var testResult: (text: String, failed: Bool)?
    private(set) var sendingTest = false
    /// Answers plain text when switched on and configured.
    let chat = FeishuChat()
    /// 申请开通 and its approval.
    let access = RemoteAccess()
    /// Questions about a project's code, and the projects that may be asked about.
    let questions = ProjectQuestions()
    /// Development started from an admin's direct chat.
    let dev = RemoteDevSessions()
    /// 催审查: reminders to reviewers of the admin's MRs.
    let chase = RemoteChase()
    /// Background work for people in Feishu, one at a time: project questions and custom tools.
    let jobs = RemoteJobs()
    /// The tools the Mac's owner added themselves.
    let tools = CustomTools()
    /// What was said about messages the bot did not act on, so it is not said over and over.
    @ObservationIgnored private var gateNotices = GateNotices()

    @ObservationIgnored private var gate = RemoteGate(allowed: [])
    @ObservationIgnored let log = AppLog("feishu")

    init() {
        Self.moveToBots()
        people = Self.loadPeople()
        let (groups, target) = Self.loadGroupsAndTarget()
        self.groups = groups
        storedTarget = target
        access.channel = self
        questions.channel = self
        dev.channel = self
        chase.channel = self
        jobs.outlet = RemoteJobs.Outlet(
            admins: { [weak self] bot in self?.people(of: bot).filter(\.isAdmin).map(\.id) ?? [] },
            mark: { [weak self] message in await self?.markWorking(message.messageID, via: message.bot) },
            settle: { [weak self] message, mark, ok in await self?.settle(message.messageID, via: message.bot, mark: mark, ok: ok) },
            reply: { [weak self] card, message, outcome in await self?.reply(card, to: message, outcome: outcome) != nil },
            send: { [weak self] card, id, outcome in await self?.send(card, to: .person(id), outcome: outcome) != nil }
        )
        tools.channel = self
        meetings.channel = self
        briefs.channel = self
        makeTargetAdminIfNone()
        bots = Self.loadBots().map(makeBot)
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

    /// At launch: connects the bots that are switched on.
    func start() {
        chat.start()
        for bot in bots { bot.start() }
    }

    /// On quit: closes the sockets so Feishu stops routing events here.
    func stop() {
        dev.stopAll()
        for bot in bots { bot.stop() }
    }

    // MARK: Allowlist

    func name(of openID: String) -> String? {
        people.first { $0.id == openID }.map(\.name)
    }

    /// What someone may do; nothing for a stranger.
    func capabilities(of openID: String) -> Set<RemoteCapability> {
        people.first { $0.id == openID }?.effective ?? []
    }

    /// Adds someone who talks to `bot`, or changes their name and permissions when already
    /// there. `isAdmin` nil keeps what they had.
    func allow(_ openID: String, bot: String, name: String, capabilities: Set<RemoteCapability>, isAdmin: Bool? = nil,
               tools: Set<String>? = nil) {
        let id = openID.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return }
        let capabilities = capabilities.subtracting([.sessions])
        if let index = people.firstIndex(where: { $0.id == id }) {
            people[index].name = name
            people[index].capabilities = capabilities
            if let isAdmin { people[index].isAdmin = isAdmin }
            if let tools { people[index].tools = tools }
        } else {
            people.append(Person(id: id, name: name, capabilities: capabilities, isAdmin: isAdmin ?? false, bot: bot,
                                 tools: tools ?? []))
        }
        log.info("permissions of \(id): \(capabilities.sorted().map(\.rawValue).joined(separator: ","))")
        savePeople()
    }

    func remove(_ openID: String) {
        people.removeAll { $0.id == openID }
        savePeople()
        userGrants.remove(openID)
        log.info("removed \(openID) from the allowlist")
    }

    /// A custom tool is gone: nobody keeps a tick for it.
    func untick(tool id: String) {
        guard people.contains(where: { $0.tools.contains(id) }) else { return }
        for index in people.indices { people[index].tools.remove(id) }
        savePeople()
    }

    /// The people a custom tool is ticked for, admins aside.
    func members(ticked tool: String) -> [Person] {
        people.filter { !$0.isAdmin && $0.tools.contains(tool) }
    }

    func savePeople() {
        if let data = try? JSONEncoder().encode(people) { UserDefaults.standard.set(data, forKey: Key.people) }
    }

    static func loadPeople() -> [Person] {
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
            let bot = bots.count > 1 ? bot(for: id).map { " · \($0.title)" } ?? "" : ""
            return "私聊 · " + (name.isEmpty ? "…\(id.suffix(6))" : name) + bot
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
        guard let target, let client = sender(for: target)?.client else { return }
        sendingTest = true
        defer { sendingTest = false }
        let card = FeishuCard(title: "LUMO 测试消息", tone: .blue,
                              blocks: ["机器人可以主动发消息到这里。之后会话等你确认、做完或出错时，通知也会发到这里。"],
                              note: "发送时间 \(Date().formatted(date: .omitted, time: .standard))")
        do {
            let id = try await client.send(.card(card), to: target.recipient)
            log.info("test message sent to \(target.id) as \(id)")
            testResult = ("已发送，去飞书里看看", false)
        } catch {
            let reason = Self.describe(error)
            log.error("test message to \(target.id) failed: \(reason)")
            testResult = ("发送失败：\(reason)", true)
            forgetIfGone(error, target)
        }
    }

    // MARK: Incoming

    /// An event from the long connection. Returns what goes back in its acknowledgement:
    /// only a button click has an answer.
    func receive(_ payload: Data, from bot: FeishuBot) -> Data? {
        let event: FeishuEvent
        do {
            event = try FeishuEvent.parse(payload, appID: bot.appID, botOpenID: bot.info?.openID)
        } catch {
            log.warning("unreadable event: \((error as? FeishuEvent.ParseError)?.reason ?? "unknown")")
            return nil
        }
        switch event {
        case .cardAction(let click, let eventID):
            log.info("card action \(eventID) from \(click.operatorID) on \(click.messageID)")
            if let answer = access.handle(click) { return answer }
            if let answer = onRequirementCard?(click) { return answer }
            if let answer = jobs.handleCard(click) { return answer }
            if let answer = dev.handleCard(click) { return answer }
            if let answer = chase.handleCard(click) { return answer }
            if let command = MenuCommand.parse(click.value) { return menu(command, click) }
            return nil
        case .message(let message, let eventID):
            // Only the people of the bot it came to: an open_id means nothing in another bot.
            gate.allowed = Set(people.filter { $0.hasAccess && $0.bot == message.bot }.map(\.id))
            let verdict = gate.check(message, eventID: eventID)
            log.info("message \(message.messageID) from \(message.senderID) in \(message.chatID) "
                + "(\(message.chatKind.rawValue), \(message.type), sent \(Int(message.sentAt.timeIntervalSince1970))): \(verdict.rawValue)")
            // A redelivery was handled as its first copy.
            guard verdict != .duplicate else { return nil }
            if verdict == .notAllowed { Task { await tellStranger(message) } }
            // Not acted on, but not left in silence either: the sender is told why, once in a while.
            if let text = gateNotices.text(for: verdict, message: message, maxAge: gate.maxAge) {
                Task { await reply(FeishuCard(title: "", tone: .grey, blocks: [text]), to: message, outcome: "没处理（\(verdict.rawValue)），已说明") }
            }
            guard verdict == .accept else { return nil }
            // Groups are offered for session notices only where someone who may see them asked.
            if message.chatKind == .group, capabilities(of: message.senderID).contains(.sessions) {
                rememberGroup(message.chatID, bot: message.bot)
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
        var command = RemoteCommand.parse(message.text ?? "")
        // 「开发 …」 is a command only for admins; anyone else is just talking.
        if case .develop = command, !granted.contains(.sessions) { command = .none }
        let replied = message.repliesTo.flatMap { cardSessions[$0] }
        let requirementCard = message.repliesTo.flatMap { isRequirementCard?($0) == true ? $0 : nil }
        let devCard = message.repliesTo.flatMap { dev.isCard($0) ? $0 : nil }

        // A custom tool named by its keyword. The bot's own commands come first, and a reply
        // to a card stays about that card.
        // A link after the keyword belongs to the tool: only a message that is not the
        // tool's is reviewed for the MR link in it.
        if command == .none || Self.isBareLink(command, in: message.text ?? ""), replied == nil, requirementCard == nil, devCard == nil,
           let (tool, request) = CustomTool.match(message.text ?? "", in: tools.tools) {
            await use(tool, request: request, for: message)
            return
        }

        // What the message asks for: a reply to a requirement card is about that requirement,
        // plain text is small talk when that is on, otherwise the command decides.
        let needed: RemoteCapability?
        if requirementCard != nil, command == .none {
            needed = .requirements
        } else if devCard != nil, command == .none {
            needed = .sessions
        } else if command == .none {
            needed = replied != nil ? .sessions : chat.isActive && granted.contains(.chat) ? .chat : nil
        } else {
            needed = command.capability
        }
        if let needed, !granted.contains(needed) {
            log.info("audit: denied \(needed.rawValue) to \(message.senderID) in \(message.chatID)")
            await reply(RemoteReport.deniedCard(needed), to: message, outcome: "没有「\(needed.title)」权限")
            return
        }

        if command == .myRequirements, let card = myRequirements?(message.senderID) {
            log.info("audit: command myRequirements from \(message.senderID) in \(message.chatID)")
            await reply(card, to: message, outcome: "已回复我的需求")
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
        // Dev cards only ever go to an admin's direct chat.
        if let devCard, command == .none, message.chatKind == .direct {
            log.info("audit: reply to a dev card from \(message.senderID)")
            await dev.reply(message, card: devCard)
            return
        }
        if case .develop(let text) = command {
            await dev.request(message, text: text)
            return
        }
        if command == .chase {
            guard granted.contains(.sessions) else {
                log.info("audit: denied chase to \(message.senderID) in \(message.chatID)")
                await reply(Self.chaseAdminsOnly, to: message, outcome: "催审查只有管理员能用")
                return
            }
            await chase.start(replyingTo: message.messageID, via: message.bot, asker: message.senderID, mark: true)
            return
        }
        if command == .brief {
            guard granted.contains(.sessions) else {
                log.info("audit: denied brief to \(message.senderID) in \(message.chatID)")
                await reply(Self.briefAdminsOnly, to: message, outcome: "早报只有管理员能看")
                return
            }
            log.info("audit: command brief from \(message.senderID) in \(message.chatID)")
            await briefs.answer(message)
            return
        }
        if case .meetings(let day) = command {
            log.info("audit: command meetings \(day) from \(message.senderID) in \(message.chatID)")
            await meetings.answer(message, day: day)
            return
        }
        if case .review(let text) = command {
            log.info("audit: command review from \(message.senderID) in \(message.chatID)")
            onReview?(message, text)
            return
        }
        if case .question(let text) = command {
            log.info("audit: command question from \(message.senderID) in \(message.chatID)")
            await ask(message, text: text)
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
                "LUMO 对 Claude Code 是只读的，还不能把文字送进会话。回复这张卡片发 `/agent session` 可以看这个会话的详情。",
            ])
        case .help, .none:
            card = RemoteReport.helpCard(for: granted, inGroup: message.chatKind == .group,
                                         tools: tools.offered(to: message.senderID, in: message.chatKind), chatOn: chat.isActive)
        case .unknown(let word):
            card = RemoteReport.helpCard(for: granted, unknownWord: word, inGroup: message.chatKind == .group,
                                         tools: tools.offered(to: message.senderID, in: message.chatKind), chatOn: chat.isActive)
        case .jobs:
            card = JobCards.list(jobs.lines(of: message.bot))
        default:
            card = report().answer(command, about: replied)
        }
        log.info("audit: command \(Self.auditName(command)) from \(message.senderID) in \(message.chatID)"
            + (replied.map { " about session \(AppLog.short($0))" } ?? ""))
        // Sessions are for the admin's eyes: asked in a group, they go to a direct chat.
        if needed == .sessions, message.chatKind == .group {
            let sent = await send(card, to: .person(message.senderID), outcome: "会话信息已私聊发出") != nil
            await reply(sent ? Self.sentPrivately : Self.notSentPrivately, to: message,
                        outcome: sent ? "会话信息改为私聊发送" : "会话信息没能私聊发出")
            return
        }
        await reply(card, to: message, outcome: "已回复 \(Self.auditName(command))")
    }

    static let chaseAdminsOnly = FeishuCard(title: "没有权限", tone: .grey,
                                             blocks: ["催审查只有机器人的管理员能用：它用管理员的 GitLab 账号查 MR。"])
    static let briefAdminsOnly = FeishuCard(title: "没有权限", tone: .grey,
                                             blocks: ["早报只有机器人的管理员能看：里面有这台 Mac 上的会话和管理员的 MR。想看自己的会，发「今天的会」。"])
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
            Task { await reply(RequirementCards.blankForm, to: click.messageID, via: click.bot, outcome: "已回复菜单 \(command.rawValue)") }
            return nil
        case .myRequirements:
            guard let card = myRequirements?(click.operatorID) else { return nil }
            Task { await reply(card, to: click.messageID, via: click.bot, outcome: "已回复菜单 \(command.rawValue)") }
            return nil
        case .chase:
            Task { await chase.start(replyingTo: click.messageID, via: click.bot, asker: click.operatorID, mark: false) }
            return FeishuAPI.cardAnswer(toast: "正在查你的 MR", kind: .info, card: nil)
        case .meetings:
            Task { await meetings.sendToday(to: click.operatorID, via: click.bot) }
            return FeishuAPI.cardAnswer(toast: "日程私聊发给你", kind: .info, card: nil)
        case .brief:
            Task { await briefs.send(to: click.operatorID) }
            return FeishuAPI.cardAnswer(toast: "正在准备早报，私聊发给你", kind: .info, card: nil)
        case .jobs:
            let card = JobCards.list(jobs.lines(of: click.bot))
            Task { await send(card, to: .person(click.operatorID), outcome: "已私聊回复菜单 \(command.rawValue)") }
            return FeishuAPI.cardAnswer(toast: "已私聊发给你", kind: .info, card: nil)
        }
    }

    /// Marks a message as being worked on, for work that takes a while. Returns the mark,
    /// for `settle`; nil when Feishu would not take it.
    func markWorking(_ messageID: String, via botID: String) async -> String? {
        guard let bot = bot(botID), !bot.reactionsRefused, let client = bot.client else { return nil }
        do {
            return try await client.addReaction(to: messageID, emoji: Self.workingEmoji)
        } catch {
            noteReactionFailure(error, bot: bot)
            return nil
        }
    }

    /// Swaps the working mark for done or failed.
    func settle(_ messageID: String, via botID: String, mark: String?, ok: Bool) async {
        guard let mark, let bot = bot(botID), !bot.reactionsRefused, let client = bot.client else { return }
        do {
            try await client.removeReaction(from: messageID, reaction: mark)
            _ = try await client.addReaction(to: messageID, emoji: ok ? Self.doneEmoji : Self.failedEmoji)
        } catch {
            noteReactionFailure(error, bot: bot)
        }
    }

    static let workingEmoji = "OnIt"
    static let doneEmoji = "DONE"
    static let failedEmoji = "CrossMark"

    private func noteReactionFailure(_ error: Error, bot: FeishuBot) {
        let failure = error as? FeishuAPI.Failure
        log.warning("reaction failed on app \(bot.appID): \(Self.describe(error))")
        // Missing the permission: every later try would fail the same way.
        if let code = failure?.code, [99_991_672, 99_991_679].contains(code) { bot.reactionsRefused = true }
    }

    /// Someone not on the list @-ed the bot or wrote to it: once a day they get the 申请开通
    /// form, so a colleague is not left wondering. A message that arrived late is not answered.
    private func tellStranger(_ message: RemoteMessage, now: Date = Date()) async {
        guard now.timeIntervalSince(message.sentAt) <= gate.maxAge else { return }
        if let told = strangersTold[message.senderID], now.timeIntervalSince(told) < 24 * 3600 { return }
        strangersTold[message.senderID] = now
        await reply(AccessCards.stranger(appName: AppBrand.displayName), to: message,
                    outcome: "不在名单，已提示对方申请开通")
    }

    /// Plain text to the configured model, with the tools the sender may use; its answer,
    /// or why there is none, goes under the message. The log gets who and where, never the
    /// text. The answer is written into a streaming card as it arrives; without one (no
    /// `cardkit:card:write`, say) it comes whole.
    private func smallTalk(_ message: RemoteMessage) async {
        log.info("audit: chat from \(message.senderID) in \(message.chatID)")
        guard let client = bot(message.bot)?.client else { return }
        let offer = chatOffer(for: message.senderID, in: message.chatKind)
        let card = AnswerCard(client: client, replyingTo: message.messageID)
        defer { documentsRead[message.messageID] = nil }
        let quoted = await quotedText(message)
        let text = (quoted.map { "（引用了一条消息）\n\($0)\n\n" } ?? "") + (message.text ?? "")
        do {
            let outcome = try await chat.converse(
                text, in: message.chatID, label: chatLabel(message), asker: message.senderID, offer: offer, projects: questions.projects,
                run: { call in await self.run(call, for: message, quoted: quoted, offer: offer, card: card) },
                onText: { text in card.show(RemoteChat.cardText(text)) }
            )
            switch outcome {
            case .answer(let answer):
                if await card.finish(RemoteChat.cardText(answer), summary: RemoteReport.clip(answer, 40)) {
                    log.info("answered \(message.messageID) in a streaming card")
                } else {
                    await reply(RemoteChat.card(answer), to: message,
                                outcome: card.isOpen ? "已闲聊回复（流式卡片没写上）" : "已闲聊回复")
                }
            case .handled(let note):
                // Text shown before the tool ran ends with what the tool did.
                _ = await card.finish(note, summary: RemoteReport.clip(note, 40))
            }
        } catch {
            let reason = FeishuChat.describe(error)
            log.error("chat for \(message.messageID) failed: \(reason)")
            if await !card.finish(RemoteChat.failureText(reason), summary: "没能回答") {
                await reply(RemoteChat.failureCard(reason), to: message, outcome: "闲聊没回答：\(reason)")
            }
        }
    }

    /// What small talk gives this person in this kind of chat; Settings previews it too.
    func chatOffer(for openID: String, in kind: RemoteMessage.ChatKind) -> ChatOffer {
        ChatOffer.make(capabilities: capabilities(of: openID), chatKind: kind, developmentOn: dev.isEnabled,
                       hasProjects: !questions.projects.isEmpty, canDraftRequirements: draftRequirement != nil,
                       custom: tools.offered(to: openID, in: kind))
    }

    /// One tool call of the model. Only tools offered to this sender run; what comes back
    /// goes to the model, which never sees ids beyond this chat's.
    private func run(_ call: ChatToolCall, for message: RemoteMessage, quoted: String?, offer: ChatOffer,
                     card: AnswerCard) async -> FeishuChat.ToolResult {
        if let custom = CustomTool.called(call.name, in: offer.custom) {
            return await run(custom, arguments: call.arguments, for: message, quoted: quoted)
        }
        guard let tool = RemoteChatTool(rawValue: call.name), offer.tools.contains(tool) else {
            log.warning("model asked for tool \(call.name.prefix(40)), not offered")
            return .reply("没有这个工具：\(call.name.prefix(40))")
        }
        switch tool {
        case .readMessages:
            return .reply(await readMessages(call.arguments, for: message, card: card))
        case .readDocument:
            return .reply(await readDocument(call.arguments, for: message, card: card))
        case .readCalendar:
            return .reply(await meetings.tool(call.arguments, for: message, card: card))
        case .createRequirement:
            guard let draftRequirement, let draft = RequirementDraft.parse(modelAnswer: call.arguments)?.first else {
                return .reply("参数不对：至少要有 title")
            }
            log.info("audit: requirement from \(message.senderID) in \(message.chatID), written down by the model")
            let code = await draftRequirement(message, draft, documentsRead[message.messageID])
            return .done("已整理成需求草稿 \(code)，见下面的卡片")
        case .askProject:
            let asked: ProjectQuestion.Call
            do {
                asked = try ProjectQuestion.call(arguments: call.arguments)
            } catch {
                return .reply("参数不对：\(FeishuChat.describe(error))")
            }
            let question = ProjectQuestion.Question(text: message.text ?? "", quoted: quoted, restated: asked.question)
            switch await questions.ask(message, question: question, project: asked.project) {
            case .accepted(let project): return .done(ProjectQuestion.acceptedNote(project))
            case .refused(let reason): return .reply("没能交给分析：\(reason)")
            }
        case .startDevelopment:
            let proposed = await dev.propose(message, arguments: call.arguments)
            return proposed.ok ? .done(proposed.note) : .reply(proposed.note)
        }
    }

    /// A review asked for only by an MR link somewhere in the text, not by `/agent review`.
    private static func isBareLink(_ command: RemoteCommand, in text: String) -> Bool {
        guard case .review = command else { return false }
        return !text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("/agent")
    }

    /// A custom tool the model picked: its request goes to Claude Code as a background job.
    private func run(_ tool: CustomTool, arguments: String, for message: RemoteMessage, quoted: String?) async -> FeishuChat.ToolResult {
        let request: String
        do {
            request = try CustomTool.request(arguments: arguments)
        } catch {
            return .reply("参数不对：\(FeishuChat.describe(error))")
        }
        switch await tools.ask(tool, request: request, quoted: quoted, message: message, confirmed: false) {
        case .accepted(let note), .confirming(let note): return .done(note)
        case .refused(let reason): return .reply("没能交给「\(tool.title)」：\(reason)")
        }
    }

    /// A custom tool asked for by its keyword: no model in between, so it starts at once.
    private func use(_ tool: CustomTool, request: String, for message: RemoteMessage) async {
        let quoted = await quotedText(message)
        guard !request.isEmpty || quoted != nil else {
            await reply(FeishuCard(title: "", tone: .grey, blocks: ["在「\(tool.keyword)」后面写上要做的事，或者引用一条消息再发「\(tool.keyword)」。"]),
                        to: message, outcome: "自定义工具没写要求")
            return
        }
        let note = switch await tools.ask(tool, request: request, quoted: quoted, message: message, confirmed: true) {
        case .accepted(let note), .confirming(let note): note
        case .refused(let reason): reason
        }
        await reply(FeishuCard(title: "", tone: .grey, blocks: [note]), to: message, outcome: "自定义工具 \(tool.function) 已回复")
    }

    /// Who asked and where, as the admins' cards of a background job show it.
    func origin(of message: RemoteMessage, text: String, quoted: String?) async -> JobOrigin {
        let asker = name(of: message.senderID).flatMap { $0.isEmpty ? nil : $0 } ?? "…\(message.senderID.suffix(6))"
        let place = message.chatKind == .group
            ? "群聊「\(await groupName(message.chatID, via: message.bot) ?? "…\(message.chatID.suffix(6))")」"
            : "私聊"
        return JobOrigin(asker: asker, place: place, inGroup: message.chatKind == .group, text: text, quoted: quoted)
    }

    /// `问项目 …`: straight to Claude, without small talk's model. The project is the only
    /// one, or the one named first.
    private func ask(_ message: RemoteMessage, text: String) async {
        let quoted = await quotedText(message)
        guard !text.isEmpty || quoted != nil else {
            await reply(FeishuCard(title: "", tone: .grey, blocks: ["在「问项目」后面写上问题，或者引用一条消息再发「问项目」。"]),
                        to: message, outcome: "问项目没写问题")
            return
        }
        let first = text.split(whereSeparator: \.isWhitespace).first.map(String.init)
        let named = questions.projects.first { $0.name.lowercased() == first?.lowercased() }?.name
        let question = ProjectQuestion.Question(text: text, quoted: quoted)
        let answer = switch await questions.ask(message, question: question, project: named) {
        case .accepted(let project): ProjectQuestion.acceptedNote(project)
        case .refused(let reason): "没能开始分析：\(reason)"
        }
        await reply(FeishuCard(title: "", tone: .grey, blocks: [answer]), to: message, outcome: "问项目已回复")
    }

    /// The message this one quotes, as `谁：内容`; nil when it quotes none or Feishu would
    /// not give it (reading needs 获取单聊、群组消息).
    private func quotedText(_ message: RemoteMessage) async -> String? {
        guard let id = message.repliesTo, let bot = bot(message.bot), let client = bot.client else { return nil }
        do {
            guard let entry = try await client.message(id) else { return nil }
            var who = entry.fromApp ? bot.info?.name ?? AppBrand.displayName : name(of: entry.senderID) ?? ""
            if who.isEmpty, message.chatKind == .group {
                who = (try? await client.memberNames(chatID: message.chatID))?[entry.senderID] ?? ""
            }
            return "\(who.isEmpty ? "…\(entry.senderID.suffix(6))" : who)：\(entry.text)"
        } catch {
            log.warning("quoted message \(id) unreadable: \(Self.describe(error))")
            return nil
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
        guard let bot = bot(message.bot), let client = bot.client else { return "读取失败：飞书没有配置好" }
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
        names[bot.appID] = bot.info?.name ?? AppBrand.displayName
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
        guard let client = bot(message.bot)?.client else { return "读取失败：飞书没有配置好" }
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
        guard let token = await userGrants.token(for: message.senderID, needing: FeishuUserAuth.documentScopes, client: client) else {
            return await askForGrant(message, client: client)
        }
        do {
            return try await fetchDocument(link, url: url, userToken: token, client: client, for: message)
        } catch where Self.isDenied(error) {
            return "读取失败：提问人自己也没有这篇文档的权限。请文档所有者给他开权限，或把机器人应用加为协作者"
        } catch let failure as FeishuAPI.Failure where [99_991_668, 99_991_677].contains(failure.code) {
            userGrants.remove(message.senderID)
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
            let sent = try await userGrants.ask(person, purpose: .documents, needing: FeishuUserAuth.documentScopes,
                                                client: client) { [weak self] card in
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

    /// Replies under a message, in the chat it came from; the log notes the outcome. A
    /// review's answers come later, but go the same way.
    /// Returns the reply's message id, nil when it could not be sent.
    @discardableResult
    func reply(_ card: FeishuCard, to message: RemoteMessage, outcome: String) async -> String? {
        await reply(card, to: message.messageID, via: message.bot, outcome: outcome)
    }

    /// Replies under a message that came through the bot with this App ID.
    @discardableResult
    func reply(_ card: FeishuCard, to messageID: String, via botID: String, outcome: String) async -> String? {
        guard let bot = bot(botID), isSwitchedOn(bot, outcome), let client = bot.client else {
            if bot(botID) == nil { log.warning("no bot \(botID) to reply to \(messageID) with: \(outcome)") }
            return nil
        }
        do {
            let id = try await client.reply(.card(card), to: messageID)
            log.info("replied to \(messageID) as \(id): \(outcome)")
            return id
        } catch {
            let reason = Self.describe(error)
            log.error("reply to \(messageID) failed: \(reason)")
            return nil
        }
    }

    /// Switched off, the bot writes nothing, though the credentials would still let it: a
    /// requirement's progress or an approval made on the Mac stays on the Mac.
    private func isSwitchedOn(_ bot: FeishuBot, _ outcome: String) -> Bool {
        guard bot.isEnabled else {
            log.info("not sent, app \(bot.appID) is switched off: \(outcome)")
            return false
        }
        return true
    }

    /// A new message to a person or a group, noted in the log. Returns its id, nil when it
    /// could not be sent.
    @discardableResult
    func send(_ card: FeishuCard, to destination: Destination, outcome: String) async -> String? {
        guard let bot = sender(for: destination) else {
            log.warning("no bot to reach \(destination.id) through: \(outcome)")
            return nil
        }
        guard isSwitchedOn(bot, outcome), let client = bot.client else { return nil }
        do {
            let id = try await client.send(.card(card), to: destination.recipient)
            log.info("sent a card to \(destination.id) as \(id): \(outcome)")
            return id
        } catch {
            let reason = Self.describe(error)
            log.error("card to \(destination.id) failed: \(reason) (\(outcome))")
            return nil
        }
    }

    /// A new direct message to someone found by email, through the bot with this App ID.
    /// Fails with a sentence saying why.
    func send(_ card: FeishuCard, toEmail email: String, via botID: String, outcome: String) async -> Result<String, ChaseFailure> {
        guard let bot = bot(botID), let client = bot.client else { return .failure(ChaseFailure("机器人没有连接")) }
        guard isSwitchedOn(bot, outcome) else { return .failure(ChaseFailure("机器人已关闭")) }
        do {
            let id = try await client.send(.card(card), to: .email(email))
            log.info("sent a card by email as \(id): \(outcome)")
            return .success(id)
        } catch {
            let reason = Self.describe(error)
            log.error("card by email failed: \(reason) (\(outcome))")
            return .failure(ChaseFailure(reason))
        }
    }

    struct ChaseFailure: Error {
        let reason: String
        init(_ reason: String) { self.reason = reason }
    }

    /// A group's name when it is already known here; nil for a direct chat or a group
    /// never named.
    func knownGroupName(_ chatID: String) -> String? {
        groups.first { $0.id == chatID }?.name.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// A group's name: the one kept for 发到, else asked from Feishu (needs 获取群组信息).
    func groupName(_ chatID: String, via botID: String) async -> String? {
        if let name = groups.first(where: { $0.id == chatID })?.name, !name.isEmpty { return name }
        guard let client = bot(botID)?.client else { return nil }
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
        case .question: "question"
        case .develop: "develop"
        case .chase: "chase"
        case .meetings(let day): "meetings \(day)"
        case .brief: "brief"
        case .jobs: "jobs"
        case .none: "none"
        }
    }

    // MARK: Session notices

    /// Called with the open sessions each time they change. The first call only sets the
    /// baseline, as the notifier does: a restart announces nothing that was already so.
    func sessionsChanged(_ live: [String: Session]) {
        dev.sessionsChanged(live)
        guard let previous = previousSessions else {
            previousSessions = live
            return
        }
        previousSessions = live
        guard let target, sender(for: target)?.isConnected == true, PushMode.current != .off else { return }
        let changes = Notices.changes(from: previous, to: live, prefs: Self.noticePrefs)
        guard !changes.post.isEmpty else { return }
        guard PushMode.current == .always || Self.userAway else {
            log.debug("held \(changes.post.count) session notices: the user is at the Mac")
            return
        }
        let report = report()
        // Sessions run for Feishu say it all on their own cards.
        for notice in changes.post where !dev.isHosted(notice.session) {
            guard let session = live[notice.session] else { continue }
            Task { await push(report.notice(notice, session: session), about: session, kind: notice.kind, to: target) }
        }
    }

    private func push(_ card: FeishuCard, about session: Session, kind: Notice.Kind, to target: Destination) async {
        guard let client = sender(for: target)?.client else { return }
        do {
            let id = try await client.send(.card(card), to: target.recipient)
            remember(card: id, session: session.id)
            log.info("pushed \(kind.rawValue) notice for session \(AppLog.short(session.id)) as \(id)")
        } catch {
            let reason = Self.describe(error)
            log.error("push for session \(AppLog.short(session.id)) failed: \(reason)")
            forgetIfGone(error, target)
        }
    }

    /// The end of a review started in the window: to 发到, on the same terms as a session
    /// notice. One asked for from Feishu is answered under its message instead.
    func pushReview(_ card: FeishuCard) async {
        guard let target, let bot = sender(for: target), bot.isConnected, let client = bot.client,
              PushMode.current != .off else { return }
        guard PushMode.current == .always || Self.userAway else {
            log.debug("held a review card: the user is at the Mac")
            return
        }
        do {
            let id = try await client.send(.card(card), to: target.recipient)
            log.info("pushed a review card as \(id)")
        } catch {
            let reason = Self.describe(error)
            log.error("review card push failed: \(reason)")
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

    private func rememberGroup(_ chatID: String, bot: String) {
        let isNew = !groups.contains { $0.id == chatID }
        groups = Self.remembering(chatID, in: groups, at: Date())
        if let index = groups.firstIndex(where: { $0.id == chatID }) { groups[index].bot = bot }
        saveGroups()
        if isNew, let bot = self.bot(bot) { Task { await fillGroupNames(for: bot) } }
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
    func fillGroupNames(for bot: FeishuBot) async {
        guard let client = bot.client else { return }
        for group in groups where (group.name ?? "").isEmpty && group.bot == bot.appID {
            do {
                let name = try await client.chatName(chatID: group.id)
                if let index = groups.firstIndex(where: { $0.id == group.id }) { groups[index].name = name }
            } catch {
                log.warning("no name for group \(group.id): \(Self.describe(error))")
            }
        }
        saveGroups()
    }

    func saveGroups() {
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

    static func describe(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? "未知错误"
    }
}
