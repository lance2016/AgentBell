import BellCore
import BellSupport
import Foundation
import Observation

/// Background work Claude does on this Mac for someone in Feishu: project questions and
/// custom tools. Every job goes the same way. The asker's message gets the working mark;
/// jobs run one at a time; the answer goes to the asker, or first to the bot's admins when
/// it has to be checked; a failure is told to both sides. Admins can list what waits and
/// stop it. Jobs and answers waiting for a click live in memory only.
@MainActor
@Observable
final class RemoteJobs {
    /// What a job gives back: the answer, and the footnote saying what made it.
    struct Output: Sendable {
        let text: String
        let note: String
    }

    struct Request {
        /// As the 任务 card and the admins' cards name it.
        let title: String
        /// The header of the asker's answer card; empty for none.
        var cardTitle = ""
        let message: RemoteMessage
        let origin: JobOrigin
        /// The answer goes to the admins first, unless an admin asked in their own direct chat.
        let reviewed: Bool
        let work: @Sendable () async throws -> Output
    }

    private struct Job {
        let id: String
        let request: Request
        /// An admin asking in their own direct chat: there is no one else to tell.
        let direct: Bool
        /// The answer waits for an admin's click.
        let checked: Bool
        /// The working mark on the asker's message.
        let mark: String?

        var message: RemoteMessage { request.message }
    }

    private struct Waiting {
        let job: Job
        let output: Output
    }

    private struct Pending {
        let request: Request
        let card: (_ id: String, _ decided: Bool?) -> FeishuCard
        /// Asked again at the click: why it may no longer start, nil when it still may.
        let check: () -> String?
        let at: Date
    }

    /// How jobs reach Feishu: the channel in the app, a recorder in tests.
    struct Outlet {
        /// The open_ids of a bot's admins.
        var admins: (_ bot: String) -> [String]
        /// Puts the working mark on a message; the mark, for `settle`.
        var mark: (_ message: RemoteMessage) async -> String?
        /// Swaps the working mark for done or failed.
        var settle: (_ message: RemoteMessage, _ mark: String?, _ ok: Bool) async -> Void
        /// Replies under a message; false when it could not be sent.
        var reply: (_ card: FeishuCard, _ message: RemoteMessage, _ outcome: String) async -> Bool
        /// A new direct message to a person; false when it could not be sent.
        var send: (_ card: FeishuCard, _ openID: String, _ outcome: String) async -> Bool
    }

    /// What waits, runs or awaits a check, oldest first.
    private(set) var lines: [JobLine] = []
    @ObservationIgnored var outlet: Outlet?
    /// The last job in line; each waits for the one before.
    @ObservationIgnored private var tail: Task<Void, Never>?
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var jobs: [String: Job] = [:]
    @ObservationIgnored private var waiting: [String: Waiting] = [:]
    /// Tools waiting for their asker's 执行, in the order they were asked for.
    @ObservationIgnored private var pending: [String: Pending] = [:]
    @ObservationIgnored private var pendingOrder: [String] = []
    @ObservationIgnored private let log = AppLog("feishu")

    static let pendingLimit = 20
    /// A confirmation card not clicked for this long no longer starts anything.
    static let pendingLife: TimeInterval = 30 * 60

    /// The jobs that came through one bot: another bot's admins have no business with them.
    func lines(of bot: String) -> [JobLine] {
        lines.filter { jobs[$0.id]?.message.bot == bot }
    }

    // MARK: Taking a job

    /// Puts a job in line. Returns why it cannot be taken, nil when it was.
    func submit(_ request: Request) async -> String? {
        guard let outlet else { return "飞书没有配置好" }
        let message = request.message
        let admins = outlet.admins(message.bot)
        let direct = message.chatKind == .direct && admins.contains(message.senderID)
        let checked = request.reviewed && !direct
        guard !checked || !admins.isEmpty else { return "这个机器人还没有管理员，答案没人确认，暂时不能用" }
        let mark = await outlet.mark(message)
        let job = Job(id: UUID().uuidString, request: request, direct: direct, checked: checked, mark: mark)
        jobs[job.id] = job
        lines.append(JobLine(id: job.id, title: request.title, asker: request.origin.asker, place: request.origin.place,
                             state: .queued, since: Date()))
        let previous = tail
        let task = Task { [weak self] in
            await previous?.value
            await self?.run(job)
        }
        tail = task
        tasks[job.id] = task
        log.info("audit: job \(AppLog.short(job.id)) \(request.title) from \(message.senderID) in \(message.chatID)")
        return nil
    }

    /// Asks the asker first, with `card`; the job is taken when they click 执行, if `check`
    /// still has nothing against it then. False when the card could not be sent.
    func confirm(_ request: Request, check: @escaping () -> String? = { nil },
                 card: @escaping (_ id: String, _ decided: Bool?) -> FeishuCard) async -> Bool {
        guard let outlet else { return false }
        let id = UUID().uuidString
        // Kept before the card goes out: the click may arrive before the send returns.
        pending[id] = Pending(request: request, card: card, check: check, at: Date())
        pendingOrder.append(id)
        if pendingOrder.count > Self.pendingLimit { pending[pendingOrder.removeFirst()] = nil }
        guard await outlet.reply(card(id, nil), request.message, "已发执行确认卡片") else {
            pending[id] = nil
            pendingOrder.removeAll { $0 == id }
            return false
        }
        return true
    }

    // MARK: Running

    private func run(_ job: Job) async {
        // Stopped while it waited in line.
        guard jobs[job.id] != nil else { return }
        update(job.id) { $0.state = .running; $0.since = Date() }
        let output: Output
        do {
            output = try await job.request.work()
        } catch {
            // Stopped while it ran: whoever stopped it has told everyone.
            guard jobs[job.id] != nil else { return }
            await failed(job, reason: FeishuChannel.describe(error))
            return
        }
        guard jobs[job.id] != nil, let outlet else { return }
        log.info("job \(AppLog.short(job.id)) answered: \(output.text.count) characters")
        guard job.checked else {
            await send(output, for: job)
            return
        }
        waiting[job.id] = Waiting(job: job, output: output)
        update(job.id) { $0.state = .review }
        let card = JobCards.review(id: job.id, title: job.request.title, origin: job.request.origin, answer: output.text,
                                   note: output.note)
        var sent = false
        for admin in outlet.admins(job.message.bot) {
            if await outlet.send(card, admin, "答案待确认：\(job.request.title)") { sent = true }
        }
        guard !sent else { return }
        log.error("job \(AppLog.short(job.id)): no admin could be asked to check the answer")
        waiting[job.id] = nil
        await close(job, telling: JobCards.failedNote, outcome: "没有管理员能确认，已告诉对方没有结果")
    }

    /// Nothing came of it. An admin in their own chat reads why; anyone else is only told
    /// there is no answer, and the admins get the reason.
    private func failed(_ job: Job, reason: String) async {
        guard let outlet else { return }
        log.error("job \(AppLog.short(job.id)) failed: \(reason)")
        if job.direct {
            let card = JobCards.failed(reason, title: job.request.title, origin: job.request.origin, askerTold: nil)
            await close(job, telling: card, outcome: "没做完：\(job.request.title)")
            return
        }
        let card = JobCards.failed(reason, title: job.request.title, origin: job.request.origin, askerTold: true)
        for admin in outlet.admins(job.message.bot) {
            _ = await outlet.send(card, admin, "没做完：\(job.request.title)")
        }
        await close(job, telling: JobCards.failedNote, outcome: "没做完，已告诉对方没有结果")
    }

    private func send(_ output: Output, for job: Job) async {
        forget(job.id)
        guard let outlet else { return }
        let card = JobCards.answer(output.text, title: job.request.cardTitle, note: output.note)
        let sent = await outlet.reply(card, job.message, "已回复：\(job.request.title)")
        await outlet.settle(job.message, job.mark, sent)
    }

    /// Ends a job without an answer: the asker gets `card` and the failed mark.
    private func close(_ job: Job, telling card: FeishuCard, outcome: String) async {
        forget(job.id)
        guard let outlet else { return }
        _ = await outlet.reply(card, job.message, outcome)
        await outlet.settle(job.message, job.mark, false)
    }

    private func forget(_ id: String) {
        jobs[id] = nil
        tasks[id] = nil
        waiting[id] = nil
        lines.removeAll { $0.id == id }
    }

    private func update(_ id: String, _ change: (inout JobLine) -> Void) {
        guard let index = lines.firstIndex(where: { $0.id == id }) else { return }
        change(&lines[index])
    }

    // MARK: Clicks

    /// A button on a job's card. Nil when the click is not one of these.
    func handleCard(_ click: FeishuEvent.CardAction) -> Data? {
        guard let action = JobAction.parse(click.value) else { return nil }
        switch action {
        case .run(let id), .drop(let id):
            return start(id, run: action == .run(id), click)
        case .send, .hold, .cancel:
            guard let job = jobs[action.id] else {
                return FeishuAPI.cardAnswer(toast: "已经处理过了，或者 LUMO 重启过", kind: .info, card: nil)
            }
            // The admins of the bot the job came through, and through that bot's own cards.
            guard outlet?.admins(job.message.bot).contains(click.operatorID) == true,
                  click.bot.isEmpty || click.bot == job.message.bot else {
                log.info("audit: denied a job decision to \(click.operatorID)")
                return FeishuAPI.cardAnswer(toast: "只有管理员能处理", kind: .error, card: nil)
            }
            if case .cancel(let id) = action { return cancel(id, click) }
            return decide(action.id, send: action == .send(action.id), click)
        }
    }

    private func start(_ id: String, run: Bool, _ click: FeishuEvent.CardAction) -> Data {
        guard let item = pending[id] else {
            return FeishuAPI.cardAnswer(toast: "已经处理过了，或者 LUMO 重启过", kind: .info, card: nil)
        }
        guard item.request.message.senderID == click.operatorID else {
            return FeishuAPI.cardAnswer(toast: "只有提出的人能决定", kind: .error, card: nil)
        }
        pending[id] = nil
        pendingOrder.removeAll { $0 == id }
        if run {
            // The tool, the person's rights or the place may have changed since the card went out.
            let stale = Date().timeIntervalSince(item.at) > Self.pendingLife ? "这张卡片放太久了，再说一次要做的事" : nil
            if let reason = stale ?? item.check() {
                log.info("audit: tool \(item.request.title) not started for \(click.operatorID): \(reason)")
                return FeishuAPI.cardAnswer(toast: reason, kind: .error, card: item.card(id, false))
            }
        }
        log.info("audit: tool \(item.request.title) \(run ? "started" : "dropped") by \(click.operatorID)")
        if run {
            Task {
                guard let reason = await submit(item.request) else { return }
                _ = await outlet?.reply(FeishuCard(title: "", tone: .grey, blocks: ["没能开始：\(reason)"]), item.request.message,
                                        "确认后没能开始")
            }
        }
        return FeishuAPI.cardAnswer(toast: run ? "开始执行，好了回复你" : "不执行了", kind: run ? .success : .info, card: item.card(id, run))
    }

    private func decide(_ id: String, send: Bool, _ click: FeishuEvent.CardAction) -> Data {
        guard let item = waiting.removeValue(forKey: id) else {
            return FeishuAPI.cardAnswer(toast: "已经处理过了，或者 LUMO 重启过", kind: .info, card: nil)
        }
        log.info("audit: job \(AppLog.short(id)) \(send ? "sent" : "kept back") by \(click.operatorID)")
        let job = item.job
        forget(id)
        Task {
            if send {
                await self.send(item.output, for: job)
            } else {
                await close(job, telling: JobCards.heldNote, outcome: "管理员没有发出答案，已告诉对方")
            }
        }
        // Clicked on the 任务 card, the list comes back; on the answer's own card, that card.
        let card = JobAction.isFromList(click.value)
            ? JobCards.list(lines(of: job.message.bot))
            : JobCards.review(id: id, title: job.request.title, origin: job.request.origin, answer: item.output.text,
                              note: item.output.note, decided: send)
        return FeishuAPI.cardAnswer(toast: send ? "已回复对方" : "不发了", kind: send ? .success : .info, card: card)
    }

    private func cancel(_ id: String, _ click: FeishuEvent.CardAction) -> Data {
        guard let job = jobs[id], waiting[id] == nil else {
            return FeishuAPI.cardAnswer(toast: "它已经结束了", kind: .info, card: JobCards.list(lines(of: click.bot)))
        }
        log.info("audit: job \(AppLog.short(id)) cancelled by \(click.operatorID)")
        tasks[id]?.cancel()
        forget(id)
        Task {
            guard let outlet else { return }
            // Whoever cancelled their own job saw it happen on the card.
            if job.message.senderID != click.operatorID {
                _ = await outlet.reply(JobCards.cancelledNote, job.message, "任务被管理员取消")
            }
            await outlet.settle(job.message, job.mark, false)
        }
        return FeishuAPI.cardAnswer(toast: "已取消", kind: .success, card: JobCards.list(lines(of: job.message.bot)))
    }
}
