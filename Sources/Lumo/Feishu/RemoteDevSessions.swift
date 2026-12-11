import BellCore
import BellSupport
import Foundation
import Observation

/// Development started from Feishu (docs/feishu-dev-sessions.md). An admin says what to
/// build in a direct chat; a confirmation card comes back, and only its 开始开发 starts
/// anything: a new worktree, a development task, and Claude Code hosted here, one process
/// a round. Whatever Claude waits on the admin for comes as a card; their click or reply
/// is the answer.
@MainActor
@Observable
final class RemoteDevSessions {
    enum Key {
        static let enabled = "feishu.dev.enabled"
        static let model = "feishu.dev.model"
        static let mode = "feishu.dev.mode"
        static let limit = "feishu.dev.limit"
        static let sessions = "feishu.dev.sessions"
    }

    static let limitChoices = [1, 2, 3]
    static let defaultLimit = 2

    /// A brief waiting for its card to be clicked.
    private struct Pending {
        var brief: DevBrief
        var choices: DevCards.Choices
        let admin: String
        let bot: String
        var started = false
    }

    /// A request Claude waits on.
    private struct Waiting {
        let session: String
        let request: HostedClaude.Request
    }

    private(set) var records: [DevSessionRecord]
    /// Sessions with a round running, by id.
    private(set) var runningIDs: Set<String> = []

    @ObservationIgnored weak var channel: FeishuChannel?
    /// The Claude Code executable, once LUMO has found it.
    @ObservationIgnored var claude: (() -> URL?)?
    /// Makes the development task a session belongs to: its title and note.
    @ObservationIgnored var makeTask: ((_ title: String, _ note: String) -> UUID?)?
    /// Hangs a session on its task once it shows in the session list.
    @ObservationIgnored var linkTask: ((_ session: Session, _ task: UUID) -> Void)?
    /// Opens a terminal resuming the session; false when it could not.
    @ObservationIgnored var openInTerminal: ((DevSessionRecord) async -> Bool)?

    @ObservationIgnored private var rounds: [String: HostedClaude.Round] = [:]
    /// Confirmed sessions still making their worktree: they count toward the limit.
    @ObservationIgnored private var starting = 0
    /// Sessions whose running round has reported its result.
    @ObservationIgnored private var resulted: Set<String> = []
    /// Sessions the admin stopped, so their round's end is not a failure.
    @ObservationIgnored private var stopping: Set<String> = []
    @ObservationIgnored private var briefs: [String: Pending] = [:]
    @ObservationIgnored private var waiting: [String: Waiting] = [:]
    /// The request a card asks about, by the card's message id.
    @ObservationIgnored private var requestCards: [String: String] = [:]
    @ObservationIgnored private var linked: Set<String> = []
    @ObservationIgnored private var activity: NSObjectProtocol?
    @ObservationIgnored private let log = AppLog("feishu")

    init() {
        records = UserDefaults.standard.data(forKey: Key.sessions)
            .flatMap { try? JSONDecoder().decode([DevSessionRecord].self, from: $0) } ?? []
    }

    var isEnabled: Bool { UserDefaults.standard.bool(forKey: Key.enabled) }

    private var defaultModel: String { UserDefaults.standard.string(forKey: Key.model) ?? "" }

    private var defaultMode: DevStartMode {
        UserDefaults.standard.string(forKey: Key.mode).flatMap(DevStartMode.init) ?? .direct
    }

    private var limit: Int {
        let stored = UserDefaults.standard.integer(forKey: Key.limit)
        return Self.limitChoices.contains(stored) ? stored : Self.defaultLimit
    }

    /// A session LUMO runs for Feishu: its cards say everything, so session notices
    /// leave it out.
    func isHosted(_ sessionID: String) -> Bool {
        records.contains { $0.id == sessionID && !$0.ended }
    }

    /// A card of this feature: a reply to it goes to `reply`.
    func isCard(_ messageID: String) -> Bool {
        briefs[messageID] != nil || requestCards[messageID] != nil || record(card: messageID) != nil
    }

    // MARK: Asking

    /// Why this message cannot start development; nil when it can.
    private func refusal(for message: RemoteMessage) -> String? {
        guard isEnabled else { return "「飞书里开发」还没打开：在 LUMO 的设置 › 飞书机器人里打开。" }
        guard message.chatKind == .direct else { return "开发只在私聊里发起：私聊机器人发「开发 要做的事」。" }
        guard channel?.questions.projects.isEmpty == false else {
            return "还没有可以开发的项目：在 LUMO 的设置 › 飞书机器人 › 问项目里添加。"
        }
        return nil
    }

    /// `开发 …`: the text tidied into a brief, answered with the confirmation card.
    func request(_ message: RemoteMessage, text: String) async {
        guard let channel else { return }
        log.info("audit: develop from \(message.senderID) in \(message.chatID)")
        if let reason = refusal(for: message) {
            await channel.reply(DevCards.refused(reason), to: message, outcome: "没能发起开发")
            return
        }
        guard !text.isEmpty else {
            await channel.reply(DevCards.refused("在「开发」后面写上要做的事。"), to: message, outcome: "开发没写内容")
            return
        }
        let mark = await channel.markWorking(message.messageID, via: message.bot)
        let (brief, failure) = await tidy(text)
        let sent = await sendBrief(brief, failure: failure, choices: nil, to: message)
        await channel.settle(message.messageID, via: message.bot, mark: mark, ok: sent)
    }

    /// `start_development` from small talk: the model's brief, answered with the card.
    /// The note goes back to the model; `ok` false lets it try again or explain.
    func propose(_ message: RemoteMessage, arguments: String) async -> (ok: Bool, note: String) {
        log.info("audit: develop from \(message.senderID) in \(message.chatID), written by the model")
        if let reason = refusal(for: message) { return (false, reason) }
        guard let brief = DevBrief.parse(arguments) else { return (false, "参数不对：要有 title 和 task") }
        let sent = await sendBrief(brief, failure: nil, choices: nil, to: message)
        return sent ? (true, "已回一张确认卡片，管理员点「开始开发」才开工") : (false, "确认卡片没发出去")
    }

    /// Replies with the card and keeps the brief for its click. False when it was not sent.
    private func sendBrief(_ brief: DevBrief, failure: String?, choices: DevCards.Choices?, to message: RemoteMessage) async -> Bool {
        guard let channel else { return false }
        let names = channel.questions.projects.map(\.name)
        let choices = choices ?? DevCards.Choices(
            projects: names, project: names.first { $0.lowercased() == brief.project?.lowercased() },
            model: defaultModel, mode: defaultMode
        )
        let card = DevCards.confirm(brief, choices: choices, failure: failure)
        guard let id = await channel.reply(card, to: message, outcome: "已回开发确认卡片") else { return false }
        briefs[id] = Pending(brief: brief, choices: choices, admin: message.senderID, bot: message.bot)
        return true
    }

    /// The brief from the model, or the text as it stood with why.
    private func tidy(_ text: String) async -> (DevBrief, String?) {
        guard let chat = channel?.chat, chat.isConfigured else { return (.untidied(text), nil) }
        do {
            let answer = try await chat.complete(system: chat.prompts.text(.devBrief), question: text + projectList)
            guard let brief = DevBrief.parse(answer) else { return (.untidied(text), "模型的回答不是需要的格式") }
            return (brief, nil)
        } catch {
            return (.untidied(text), FeishuChat.describe(error))
        }
    }

    private var projectList: String {
        guard let projects = channel?.questions.projects, !projects.isEmpty else { return "" }
        return "\n\n" + ProjectQuestion.projectList(projects)
    }

    // MARK: Replies

    /// A reply to one of the feature's cards: more for a brief, an answer for a request,
    /// or the next thing to say in a session.
    func reply(_ message: RemoteMessage, card: String) async {
        guard let channel else { return }
        let text = (message.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if let pending = briefs[card] {
            await supplement(pending, card: card, with: text, message: message)
            return
        }
        if let token = requestCards[card], let item = waiting[token] {
            let sent = answer(token, item, text: text)
            let note = sent ? "已转告 Claude。" : "这一轮已经停了，回答没有送出。"
            await channel.reply(FeishuCard(title: "", tone: .grey, blocks: [note]), to: message, outcome: "开发请求已用文字回答")
            return
        }
        guard let record = record(card: card) else {
            await channel.reply(DevCards.outdated, to: message, outcome: "开发卡片已过期")
            return
        }
        if record.ended {
            await channel.reply(DevCards.endedAlready(record), to: message, outcome: "开发会话已结束")
            return
        }
        if rounds[record.id] != nil {
            await channel.reply(DevCards.busy(record), to: message, outcome: "开发会话还在跑")
            return
        }
        // An answer meant for a question that is gone must not become the next instruction.
        if record.requestCards.contains(card) {
            await channel.reply(DevCards.refused("这个问题那一轮已经结束了，回答没有送出。要接着说，请回复最新的那张卡片。"),
                                to: message, outcome: "开发请求已过时")
            return
        }
        guard isEnabled else {
            await channel.reply(DevCards.refused("「飞书里开发」已经关了：在 LUMO 的设置 › 飞书机器人里打开。"), to: message,
                                outcome: "飞书里开发已关")
            return
        }
        guard rounds.count + starting < limit else {
            await channel.reply(DevCards.refused("已经有 \(rounds.count + starting) 个在跑，等一个做完再回复。"), to: message,
                                outcome: "开发到了同时运行上限")
            return
        }
        log.info("audit: next round of dev session \(AppLog.short(record.id)) from \(message.senderID)")
        await startRound(record.id, message: text)
    }

    private func supplement(_ pending: Pending, card: String, with text: String, message: RemoteMessage) async {
        guard let channel else { return }
        guard !pending.started else {
            await channel.reply(DevCards.refused("已经开始开发了，补充请回复开发过程中的卡片。"), to: message, outcome: "开发已开始")
            return
        }
        briefs[card] = nil
        let mark = await channel.markWorking(message.messageID, via: message.bot)
        var merged = pending.brief
        var failure: String?
        let chat = channel.chat
        if chat.isConfigured {
            do {
                let question = pending.brief.mergeQuestion(text, instruction: chat.prompts.text(.devBriefMerge)) + projectList
                let answer = try await chat.complete(system: chat.prompts.text(.devBrief), question: question)
                if let brief = DevBrief.parse(answer) { merged = brief } else { failure = "模型的回答不是需要的格式" }
            } catch {
                failure = FeishuChat.describe(error)
            }
        } else {
            failure = "没有配置模型接口"
        }
        if failure != nil {
            merged.task = String((merged.task + "\n\n补充：" + text).prefix(DevBrief.taskLimit))
        }
        var choices = pending.choices
        if let named = merged.project, let project = choices.projects.first(where: { $0.lowercased() == named.lowercased() }) {
            choices = DevCards.Choices(projects: choices.projects, project: project, model: choices.model, mode: choices.mode)
        }
        let sent = await sendBrief(merged, failure: failure, choices: choices, to: message)
        await channel.settle(message.messageID, via: message.bot, mark: mark, ok: sent)
    }

    // MARK: Clicks

    /// A button on one of the feature's cards; nil when it is not one. Only admins may.
    func handleCard(_ click: FeishuEvent.CardAction) -> Data? {
        guard let action = DevAction.parse(click.value, name: click.name) else { return nil }
        guard channel?.people.first(where: { $0.id == click.operatorID })?.isAdmin == true else {
            log.info("audit: denied a dev card to \(click.operatorID)")
            return FeishuAPI.cardAnswer(toast: "只有管理员能操作", kind: .error, card: nil)
        }
        switch action {
        case .start: return start(click)
        case .cancel:
            guard let pending = briefs[click.messageID] else {
                return FeishuAPI.cardAnswer(toast: "已经处理过了", kind: .info, card: DevCards.outdated)
            }
            guard !pending.started else { return FeishuAPI.cardAnswer(toast: "已经开始了，取消不了", kind: .warning, card: nil) }
            briefs[click.messageID] = nil
            return FeishuAPI.cardAnswer(toast: "已取消", kind: .info, card: DevCards.cancelled)
        case .allow(let token), .always(let token), .deny(let token), .pick(let token, _):
            return decide(action, token: token)
        case .answer:
            guard let token = requestCards[click.messageID] else {
                return FeishuAPI.cardAnswer(toast: "已经处理过了，或者这一轮已经结束", kind: .info, card: nil)
            }
            return decide(action, token: token, form: click.formValue)
        case .stop(let session):
            guard let round = rounds[session] else { return FeishuAPI.cardAnswer(toast: "这一轮已经结束了", kind: .info, card: nil) }
            log.info("audit: dev session \(AppLog.short(session)) stopped by \(click.operatorID)")
            stopping.insert(session)
            round.stop()
            settleRequests(of: session)
            return FeishuAPI.cardAnswer(toast: "正在停下", kind: .info, card: nil)
        case .end(let session), .desk(let session):
            guard let record = records.first(where: { $0.id == session }) else {
                return FeishuAPI.cardAnswer(toast: "找不到这个会话了", kind: .warning, card: nil)
            }
            guard !record.ended else {
                return FeishuAPI.cardAnswer(toast: "已经结束了", kind: .info, card: DevCards.ended(record))
            }
            let atDesk = if case .desk = action { true } else { false }
            end(record, atDesk: atDesk)
            return FeishuAPI.cardAnswer(toast: atDesk ? "正在打开终端" : "已结束", kind: .success,
                                        card: DevCards.ended(record, atDesk: atDesk))
        }
    }

    /// 开始开发: the form checked here, the worktree and the first round after the click's answer.
    private func start(_ click: FeishuEvent.CardAction) -> Data {
        guard var pending = briefs[click.messageID] else {
            return FeishuAPI.cardAnswer(toast: "这张卡片已经过期", kind: .warning, card: DevCards.outdated)
        }
        guard !pending.started else { return FeishuAPI.cardAnswer(toast: "已经开始了", kind: .info, card: nil) }
        guard isEnabled else { return FeishuAPI.cardAnswer(toast: "「飞书里开发」已经关了", kind: .warning, card: nil) }
        let form = DevCards.confirmed(click.formValue)
        guard !form.brief.title.isEmpty, !form.brief.task.isEmpty else {
            return FeishuAPI.cardAnswer(toast: "标题和要做的事都要写", kind: .warning, card: nil)
        }
        guard let project = channel?.questions.projects.first(where: { $0.name == form.project }) else {
            return FeishuAPI.cardAnswer(toast: "选一个项目", kind: .warning, card: nil)
        }
        guard let branch = DevBrief.branchName(form.brief.branch),
              !WorkspaceGit.isProtected(branch, defaultBranch: project.branch) else {
            return FeishuAPI.cardAnswer(toast: "换一个新分支名，不能用默认分支和长期分支", kind: .warning, card: nil)
        }
        guard rounds.count + starting < limit else {
            return FeishuAPI.cardAnswer(toast: "已经有 \(rounds.count + starting) 个在跑，等一个做完再开始", kind: .warning, card: nil)
        }
        pending.started = true
        starting += 1
        briefs[click.messageID] = pending
        log.info("audit: dev session confirmed by \(click.operatorID) for \(project.name) on \(branch)")
        let brief = DevBrief(title: form.brief.title, task: form.brief.task, branch: branch)
        Task { await begin(brief, project: project, model: form.model, mode: form.mode, admin: pending.admin,
                           bot: pending.bot, card: click.messageID) }
        return FeishuAPI.cardAnswer(toast: "开始准备", kind: .success,
                                    card: DevCards.preparing(brief.title, project: project.name, branch: branch))
    }

    private func begin(_ brief: DevBrief, project: QuestionProject, model: String, mode: DevStartMode,
                       admin: String, bot: String, card: String) async {
        defer { starting -= 1 }
        guard let channel else { return }
        let directory: String
        do {
            directory = try await NewWorktree.create(branch: brief.branch, from: "origin/" + project.branch,
                                                     projectRoot: project.path)
        } catch {
            let reason = FeishuChannel.describe(error)
            log.error("dev worktree for \(project.name) failed: \(reason)")
            briefs[card] = nil
            await channel.reply(DevCards.refused(reason), to: card, via: bot, outcome: "开发没能新建 worktree")
            return
        }
        briefs[card] = nil
        let taskID = makeTask?(brief.title, brief.task)
        let record = DevSessionRecord(id: UUID().uuidString.lowercased(), title: brief.title, task: brief.task, mode: mode,
                                      project: project.name, directory: directory, branch: brief.branch, model: model,
                                      admin: admin, bot: bot, createdAt: Date(), taskID: taskID)
        records = DevSessionRecord.trimmed(records + [record])
        save()
        log.info("dev session \(AppLog.short(record.id)) for \(project.name) in \(directory)")
        await send(DevCards.started(record, mode: mode), about: record.id, outcome: "开发已开始")
        await startRound(record.id, message: nil)
    }

    /// The first thing Claude reads: the fixed preface, then the task.
    private func kickoff(_ record: DevSessionRecord) -> String {
        (channel?.chat.prompts.text(.devSession) ?? "") + "\n\n# 任务：\(record.title)\n\n\(record.task)"
    }

    /// Answers a request from a button or a form. The answer goes back with the click,
    /// as the card with the buttons replaced by what was chosen.
    private func decide(_ action: DevAction, token: String, form: [String: String] = [:]) -> Data {
        guard let item = waiting[token], let record = records.first(where: { $0.id == item.session }) else {
            return FeishuAPI.cardAnswer(toast: "已经处理过了，或者这一轮已经结束", kind: .info, card: nil)
        }
        guard let round = rounds[item.session], round.canAnswer else {
            settle(token)
            return FeishuAPI.cardAnswer(toast: "这一轮已经停了，回答没有送出", kind: .warning, card: nil)
        }
        let request = item.request
        let line: Data
        let chosen: String
        switch (action, request.kind) {
        case (.pick(_, let option), .questions(let questions)):
            guard let question = questions.first, question.options.indices.contains(option) else {
                return FeishuAPI.cardAnswer(toast: "没有这个选项", kind: .warning, card: nil)
            }
            line = HostedClaude.allow(request, answers: [question.text: question.options[option]])
            chosen = "你选了：\(question.options[option])"
        case (.answer, .questions(let questions)):
            let answers = DevCards.answers(form, to: questions)
            line = HostedClaude.allow(request, answers: answers)
            chosen = "你的回答：" + questions.map { answers[$0.text] ?? "" }.joined(separator: "；")
        case (.allow, _):
            line = HostedClaude.allow(request)
            chosen = if case .plan = request.kind { "已按方案开始" } else { "已允许" }
        case (.always, _):
            line = HostedClaude.allow(request, remember: true)
            chosen = "已允许，以后同样的不再问"
        case (.deny, _):
            line = HostedClaude.deny(request, message: "用户在飞书里拒绝了。")
            chosen = if case .plan = request.kind { "先不做" } else { "已拒绝" }
        default:
            return FeishuAPI.cardAnswer(toast: "这张卡片不认这个操作", kind: .warning, card: nil)
        }
        settle(token)
        round.send(line)
        if case .plan = request.kind, case .allow = action { update(item.session) { $0.planApproved = true } }
        log.info("audit: dev session \(AppLog.short(item.session)) \(request.tool): \(chosen)")
        return FeishuAPI.cardAnswer(toast: chosen, kind: .success, card: card(for: request, token: token, record: record, decided: chosen))
    }

    /// Text typed as the answer: a single question's answer, else a no with the text.
    private func answer(_ token: String, _ item: Waiting, text: String) -> Bool {
        guard let round = rounds[item.session], round.canAnswer else {
            settle(token)
            return false
        }
        let request = item.request
        let line: Data
        if case .questions(let questions) = request.kind, questions.count == 1, let question = questions.first {
            line = HostedClaude.allow(request, answers: [question.text: text])
        } else {
            line = HostedClaude.deny(request, message: "用户在飞书里回复：\(text)")
        }
        settle(token)
        round.send(line)
        log.info("audit: dev session \(AppLog.short(item.session)) \(request.tool) answered in words")
        return true
    }

    private func settle(_ token: String) {
        waiting[token] = nil
        requestCards = requestCards.filter { $0.value != token }
    }

    /// The session's requests, moot once its round stops.
    private func settleRequests(of session: String) {
        for (token, item) in waiting where item.session == session { settle(token) }
    }

    private func card(for request: HostedClaude.Request, token: String, record: DevSessionRecord, decided: String? = nil) -> FeishuCard {
        switch request.kind {
        case .permission: DevCards.permission(request, token: token, record: record, decided: decided)
        case .questions(let questions): DevCards.questions(questions, token: token, record: record, decided: decided)
        case .plan(let plan): DevCards.plan(plan, token: token, record: record, decided: decided)
        }
    }

    // MARK: Rounds

    /// Runs a round with `message`, nil for the first one. Until Claude has made the
    /// session, every round starts it afresh with the task, the message added to it.
    private func startRound(_ id: String, message: String?) async {
        guard let record = records.first(where: { $0.id == id }) else { return }
        let first = !record.created
        let text = first ? kickoff(record) + (message.map { "\n\n补充：\($0)" } ?? "") : message ?? ""
        guard let claude = claude?() else {
            await send(DevCards.failed("这台 Mac 上找不到 Claude Code。", record: record), about: id, outcome: "开发找不到 Claude")
            return
        }
        guard rounds[id] == nil else { return }
        let round = HostedClaude.Round(session: id)
        rounds[id] = round
        resulted.remove(id)
        stopping.remove(id)
        runningChanged()
        let arguments = HostedClaude.arguments(session: id, resume: !first, model: record.model, planMode: record.plans,
                                               name: first ? "飞书 · \(record.title)" : nil)
        do {
            try round.start(claude: claude, arguments: arguments, environment: await HostedClaude.environment(for: claude),
                            in: URL(fileURLWithPath: record.directory, isDirectory: true), message: text,
                            onEvent: { [weak self] event in self?.handle(event, session: id) },
                            onExit: { [weak self] code, stderr in self?.roundEnded(id, code: code, stderr: stderr) })
        } catch is CancellationError {
            // Stopped or ended while the environment was read.
            rounds[id] = nil
            runningChanged()
            if self.records.first(where: { $0.id == id })?.ended == false {
                await send(DevCards.stopped(record), about: id, outcome: "开发这一轮没开始就停下了")
            }
        } catch {
            rounds[id] = nil
            runningChanged()
            log.error("dev session \(AppLog.short(id)) could not start: \(error.localizedDescription)")
            await send(DevCards.failed("Claude Code 没能启动：\(error.localizedDescription)", record: record), about: id,
                       outcome: "开发没能启动")
        }
    }

    private func handle(_ event: HostedClaude.Event, session id: String) {
        guard let record = records.first(where: { $0.id == id }) else { return }
        switch event {
        case .started:
            if !record.created { update(id) { $0.created = true } }
        case .text, .tool:
            break
        case .request(let request):
            guard !record.ended else {
                rounds[id]?.send(HostedClaude.deny(request, message: "会话已经结束。"))
                return
            }
            let token = String(UUID().uuidString.prefix(8)).lowercased()
            waiting[token] = Waiting(session: id, request: request)
            log.info("audit: dev session \(AppLog.short(id)) asks about \(request.tool)")
            Task {
                guard let card = await send(card(for: request, token: token, record: record), about: id,
                                            outcome: "开发等你回答 \(request.tool)") else {
                    // Nobody can answer a card that never arrived: Claude is not left waiting.
                    if waiting[token] != nil {
                        settle(token)
                        rounds[id]?.send(HostedClaude.deny(request, message: "没能把这个请求发到用户的飞书，用户看不到。先跳过这一步，在总结里说明。"))
                    }
                    return
                }
                update(id) { $0.requestCards = Array(($0.requestCards + [card]).suffix(50)) }
                // Answered before the card was even sent: nothing to map.
                if waiting[token] != nil { requestCards[card] = token }
            }
        case .result(let result):
            resulted.insert(id)
            update(id) { $0.rounds += 1 }
            guard !record.ended else { return }
            let card = result.isError && !stopping.contains(id)
                ? DevCards.failed(result.text.isEmpty ? "Claude Code 出错（\(result.subtype ?? "原因不明")）。" : result.text, record: record)
                : stopping.contains(id) ? DevCards.stopped(record) : DevCards.roundDone(result, record: record)
            Task { await send(card, about: id, outcome: "开发做完一轮") }
        }
    }

    private func roundEnded(_ id: String, code: Int32, stderr: String) {
        rounds[id] = nil
        runningChanged()
        // Requests the round never got an answer to are moot now.
        settleRequests(of: id)
        guard !resulted.contains(id), let record = records.first(where: { $0.id == id }), !record.ended else { return }
        let card: FeishuCard
        if stopping.contains(id) {
            card = DevCards.stopped(record)
        } else {
            let reason = stderr.split(whereSeparator: \.isNewline).suffix(3).joined(separator: "\n")
            log.error("dev session \(AppLog.short(id)) ended with \(code) and no result")
            card = DevCards.failed(reason.isEmpty ? "Claude Code 异常退出（退出码 \(code)），没有输出原因。" : reason, record: record)
        }
        Task { await send(card, about: id, outcome: "开发这一轮异常结束") }
    }

    private func end(_ record: DevSessionRecord, atDesk: Bool) {
        if let round = rounds[record.id] {
            stopping.insert(record.id)
            round.stop()
            settleRequests(of: record.id)
        }
        update(record.id) { $0.ended = true }
        log.info("audit: dev session \(AppLog.short(record.id)) ended\(atDesk ? ", carried on at the desk" : "")")
        guard atDesk else { return }
        Task {
            // The round has to be gone before a terminal resumes the session.
            for _ in 0..<20 where rounds[record.id] != nil { try? await Task.sleep(for: .milliseconds(300)) }
            let opened = await openInTerminal?(record) ?? false
            if !opened { log.warning("dev session \(AppLog.short(record.id)): no terminal opened") }
        }
    }

    /// On quit: rounds still running are interrupted; their sessions resume later.
    func stopAll() {
        for (id, round) in rounds {
            stopping.insert(id)
            round.stop()
        }
    }

    // MARK: Keeping track

    /// Sessions that showed up in the list are hung on their task, once.
    func sessionsChanged(_ live: [String: Session]) {
        for record in records where !record.ended && !linked.contains(record.id) {
            guard let session = live[record.id], let taskID = record.taskID else { continue }
            linked.insert(record.id)
            linkTask?(session, taskID)
        }
    }

    /// Keeps the Mac from idling to sleep while a round runs: a sleeping Mac drops Feishu.
    private func runningChanged() {
        runningIDs = Set(rounds.keys)
        if !rounds.isEmpty, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled],
                                                             reason: "飞书里发起的开发正在进行")
        } else if rounds.isEmpty, let current = activity {
            ProcessInfo.processInfo.endActivity(current)
            activity = nil
        }
    }

    /// Sends a card to the session's admin and remembers it for replies. Returns its id.
    @discardableResult
    private func send(_ card: FeishuCard, about id: String, outcome: String) async -> String? {
        guard let channel, let record = records.first(where: { $0.id == id }) else { return nil }
        guard let cardID = await channel.send(card, to: .person(record.admin), outcome: outcome) else { return nil }
        update(id) { $0.cards = Array(($0.cards + [cardID]).suffix(50)) }
        return cardID
    }

    private func record(card: String) -> DevSessionRecord? {
        records.first { $0.cards.contains(card) }
    }

    private func update(_ id: String, _ change: (inout DevSessionRecord) -> Void) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        change(&records[index])
        save()
    }

    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(records), forKey: Key.sessions)
    }
}
