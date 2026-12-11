import BellCore
import BellSupport
import Foundation

/// Code reviews asked for from Feishu, and Feishu cards for reviews that end. One asked
/// for in a message is answered under that message, in the chat it came from; one started
/// in the window goes to 发到 under the push rule, like a session notice.
@MainActor
final class RemoteReviews {
    private struct Origin {
        let messageID: String
        /// The bot it came through, which answers it.
        let bot: String
        /// The 开始审查 reply: the review's end is sent after it, never before. It also
        /// puts the working mark on the message, returned for the end to swap.
        let started: Task<String?, Never>
    }

    private let channel: FeishuChannel
    private let reviews: ReviewStore
    /// The repositories a review may use, as the review window offers them.
    private let candidates: () -> [URL]
    /// The message each review was asked in, by job id. Only in memory: after a restart
    /// the review is gone too.
    private var origins: [String: Origin] = [:]
    private let log = AppLog("feishu")

    init(channel: FeishuChannel, reviews: ReviewStore, candidates: @escaping () -> [URL]) {
        self.channel = channel
        self.reviews = reviews
        self.candidates = candidates
    }

    func handle(_ message: RemoteMessage, text: String) {
        Task { await start(message, text: text) }
    }

    private func start(_ message: RemoteMessage, text: String) async {
        let refuse = { (reason: String) in
            _ = await self.channel.reply(RemoteReview.refused(reason), to: message, outcome: "没开始审查")
        }
        let request: ReviewRequest
        switch RemoteReview.request(from: text) {
        case .success(let value): request = value
        case .failure(let failure): return await refuse(failure.message)
        }
        let choice: ReviewRunner.RepositoryChoice
        do {
            let preferred = UserDefaults.standard.string(forKey: ReviewPreference.repository)
                .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
            choice = try await ReviewRunner.chooseRepository(for: request, preferred: preferred, candidates: candidates())
        } catch {
            return await refuse(error.localizedDescription)
        }
        switch choice {
        case .choose(let found) where found.isEmpty:
            await refuse("这台 Mac 上没有这个项目的仓库。clone 下来后，在审查窗口里选一次这个仓库，以后就能认出来。")
        case .choose(let found):
            await refuse("这台 Mac 上有 \(found.count) 个仓库对得上这个项目，请到审查窗口里选一个开始。")
        case .use(let directory):
            // Checked after the last wait, so two quick messages cannot both start one.
            if reviews.jobs.contains(where: { $0.request == request && $0.running }) {
                await channel.reply(RemoteReview.running(request), to: message, outcome: "已经在审查")
                return
            }
            let model = ClaudeModel(rawValue: UserDefaults.standard.string(forKey: ReviewPreference.model) ?? "") ?? .recommended
            let id = reviews.start(request, message: text, directory: directory, model: model, focus: "", unlessReviewed: true)
            log.info("review \(AppLog.short(id)) started for message \(message.messageID)")
            let started = Task { () -> String? in
                _ = await channel.reply(RemoteReview.started(request), to: message, outcome: "开始审查")
                return await channel.markWorking(message.messageID, via: message.bot)
            }
            origins[id] = Origin(messageID: message.messageID, bot: message.bot, started: started)
        }
    }

    func ended(_ job: ReviewStore.Job, _ ending: ReviewStore.Ending) {
        let card: FeishuCard
        let outcome: String
        var ok = true
        switch ending {
        case .reviewed(let record, let report):
            card = RemoteReview.finished(record, report: report)
            outcome = "审查完成"
        case .alreadyReviewed(let record):
            card = RemoteReview.alreadyReviewed(record, report: reviews.archive.report(record) ?? "")
            outcome = "已经审过"
        case .failed(let message):
            card = RemoteReview.failed(job.request, repository: job.repositoryName, message: message)
            outcome = "审查没做完"
            ok = false
        }
        guard let origin = origins.removeValue(forKey: job.id) else {
            Task { await channel.pushReview(card) }
            return
        }
        Task {
            let mark = await origin.started.value
            await channel.reply(card, to: origin.messageID, via: origin.bot, outcome: outcome)
            await channel.settle(origin.messageID, via: origin.bot, mark: mark, ok: ok)
        }
    }
}
