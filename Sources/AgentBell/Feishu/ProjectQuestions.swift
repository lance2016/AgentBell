import BellCore
import BellSupport
import Foundation
import Observation

/// Questions about a project's code asked in Feishu. Settings keeps the projects. Claude
/// answers one question at a time on this Mac, and the answer goes to the bot's admins
/// first: only their click sends it to the asker. An admin asking in their own direct chat
/// gets it straight away. Answers waiting for a click live in memory only.
@MainActor
@Observable
final class ProjectQuestions {
    enum Key {
        static let projects = "feishu.questions.projects"
    }

    enum Asked {
        case accepted(QuestionProject)
        /// Why not, for the model or the asker.
        case refused(String)
    }

    private struct Job {
        let id = UUID().uuidString
        let message: RemoteMessage
        let project: QuestionProject
        let origin: ProjectQuestion.Origin
        /// An admin asking in their own direct chat: there is no one else to check with.
        let direct: Bool
        /// The working mark on the asker's message.
        let mark: String?
    }

    private struct Waiting {
        let job: Job
        let answer: ProjectQuestion.Answer
    }

    private(set) var projects: [QuestionProject]
    @ObservationIgnored weak var channel: FeishuChannel?
    /// The Claude Code executable, once AgentBell has found it.
    @ObservationIgnored var claude: (() -> URL?)?
    /// The last question in line; each waits for the one before.
    @ObservationIgnored private var tail: Task<Void, Never>?
    @ObservationIgnored private var waiting: [String: Waiting] = [:]
    @ObservationIgnored private let log = AppLog("feishu")

    init() {
        projects = UserDefaults.standard.data(forKey: Key.projects)
            .flatMap { try? JSONDecoder().decode([QuestionProject].self, from: $0) } ?? []
    }

    func save(_ projects: [QuestionProject]) {
        self.projects = projects
        UserDefaults.standard.set(try? JSONEncoder().encode(projects), forKey: Key.projects)
        log.info("question projects saved: \(projects.map(\.name).joined(separator: ", "))")
    }

    /// Puts a question in line, or says why it cannot be asked. The asker's message gets
    /// the working mark; the answer comes when Claude is done.
    func ask(_ message: RemoteMessage, question: ProjectQuestion.Question, project name: String?) async -> Asked {
        guard let channel else { return .refused("飞书没有配置好") }
        guard !projects.isEmpty else { return .refused("还没有配置可以问的项目") }
        guard let project = ProjectQuestion.project(named: name, in: projects) else {
            return .refused(ProjectQuestion.unknownProject(name, in: projects))
        }
        let admins = channel.people(of: message.bot).filter(\.isAdmin).map(\.id)
        let direct = message.chatKind == .direct && admins.contains(message.senderID)
        guard direct || !admins.isEmpty else { return .refused("这个机器人还没有管理员，答案没人确认，暂时不能问项目") }
        let asker = channel.name(of: message.senderID).flatMap { $0.isEmpty ? nil : $0 } ?? "…\(message.senderID.suffix(6))"
        let place = message.chatKind == .group
            ? "群聊「\(await channel.groupName(message.chatID, via: message.bot) ?? "…\(message.chatID.suffix(6))")」"
            : "私聊"
        let origin = ProjectQuestion.Origin(asker: asker, place: place, inGroup: message.chatKind == .group, question: question)
        let mark = await channel.markWorking(message.messageID, via: message.bot)
        let job = Job(message: message, project: project, origin: origin, direct: direct, mark: mark)
        let previous = tail
        tail = Task { [weak self] in
            await previous?.value
            await self?.run(job)
        }
        log.info("audit: question \(AppLog.short(job.id)) about \(project.name) from \(message.senderID) in \(message.chatID)")
        return .accepted(project)
    }

    private func run(_ job: Job) async {
        guard let channel else { return }
        let answer: ProjectQuestion.Answer
        do {
            guard let claude = claude?() else { throw UserFacingError("这台 Mac 上找不到 Claude Code") }
            answer = try await ProjectQuestion.answer(job.origin.question, about: job.project,
                                                      prompt: channel.chat.prompts.text(.projectAnalysis), claude: claude)
        } catch {
            let reason = FeishuChannel.describe(error)
            log.error("question \(AppLog.short(job.id)) failed: \(reason)")
            await tellAdmins(ProjectQuestion.failedCard(reason, project: job.project, origin: job.origin), job: job,
                             outcome: "问项目没分析完")
            await channel.unmark(job.message.messageID, via: job.message.bot, mark: job.mark)
            return
        }
        log.info("question \(AppLog.short(job.id)) answered from \(job.project.name) @ \(answer.commit.prefix(8))")
        if job.direct {
            await send(answer, for: job)
            return
        }
        waiting[job.id] = Waiting(job: job, answer: answer)
        let card = ProjectQuestion.reviewCard(id: job.id, answer, project: job.project, origin: job.origin)
        guard await tellAdmins(card, job: job, outcome: "问项目答案待确认") else {
            waiting[job.id] = nil
            await channel.unmark(job.message.messageID, via: job.message.bot, mark: job.mark)
            return
        }
    }

    /// Sends a card to each admin of the bot the question came through, or to the asker
    /// when they are the admin. True when at least one got it.
    @discardableResult
    private func tellAdmins(_ card: FeishuCard, job: Job, outcome: String) async -> Bool {
        guard let channel else { return false }
        if job.direct {
            return await channel.reply(card, to: job.message, outcome: outcome) != nil
        }
        var sent = false
        for admin in channel.people(of: job.message.bot).filter(\.isAdmin) {
            if await channel.send(card, to: .person(admin.id), outcome: outcome) != nil { sent = true }
        }
        if !sent { log.error("question \(AppLog.short(job.id)): no admin could be told (\(outcome))") }
        return sent
    }

    private func send(_ answer: ProjectQuestion.Answer, for job: Job) async {
        guard let channel else { return }
        let sent = await channel.reply(ProjectQuestion.answerCard(answer, project: job.project), to: job.message,
                                       outcome: "问项目答案已回复") != nil
        await channel.settle(job.message.messageID, via: job.message.bot, mark: job.mark, ok: sent)
    }

    /// 发到群里 or 不发 on an admin's card. Nil when the click is not one of these.
    func handleCard(_ click: FeishuEvent.CardAction) -> Data? {
        guard let decision = ProjectQuestion.Decision.parse(click.value) else { return nil }
        guard channel?.people.first(where: { $0.id == click.operatorID })?.isAdmin == true else {
            log.info("audit: denied a question decision to \(click.operatorID)")
            return FeishuAPI.cardAnswer(toast: "只有管理员能处理", kind: .error, card: nil)
        }
        guard let item = waiting.removeValue(forKey: decision.id) else {
            return FeishuAPI.cardAnswer(toast: "已经处理过了，或者麦麦重启过", kind: .info, card: nil)
        }
        log.info("audit: question \(AppLog.short(decision.id)) \(decision.send ? "sent" : "kept back") by \(click.operatorID)")
        let job = item.job
        if decision.send {
            Task { await send(item.answer, for: job) }
        } else {
            Task { await channel?.unmark(job.message.messageID, via: job.message.bot, mark: job.mark) }
        }
        let card = ProjectQuestion.reviewCard(id: job.id, item.answer, project: job.project, origin: job.origin,
                                              decided: decision.send)
        return FeishuAPI.cardAnswer(toast: decision.send ? "已回复对方" : "不发了", kind: decision.send ? .success : .info, card: card)
    }
}
