import BellCore
import BellSupport
import Foundation
import Observation

/// Questions about a project's code asked in Feishu. Settings keeps the projects. Claude
/// answers on this Mac as a background job (`RemoteJobs`): the answer goes to the bot's
/// admins first, and only their click sends it to the asker. An admin asking in their own
/// direct chat gets it straight away.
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

    private(set) var projects: [QuestionProject]
    @ObservationIgnored weak var channel: FeishuChannel?
    /// The Claude Code executable, once LUMO has found it.
    @ObservationIgnored var claude: (() -> URL?)?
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
        guard let claude = claude?() else { return .refused("这台 Mac 上找不到 Claude Code") }
        let prompt = channel.chat.prompts.text(.projectAnalysis)
        let request = RemoteJobs.Request(
            title: "问项目 · \(project.name)", message: message,
            origin: await channel.origin(of: message, text: question.text, quoted: question.quoted), reviewed: true
        ) {
            let answer = try await ProjectQuestion.answer(question, about: project, prompt: prompt, claude: claude)
            return RemoteJobs.Output(text: answer.text, note: ProjectQuestion.source(project, commit: answer.commit))
        }
        if let reason = await channel.jobs.submit(request) { return .refused(reason) }
        return .accepted(project)
    }
}
