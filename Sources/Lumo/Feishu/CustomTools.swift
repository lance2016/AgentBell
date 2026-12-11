import BellCore
import BellSupport
import Foundation
import Observation

/// The tools the Mac's owner added to their bot (`CustomTool`): kept in Settings, asked
/// for with a keyword or picked by the small-talk model, and run as background jobs with
/// the owner's own Claude Code and skills. Nothing of it leaves this Mac but the answers.
@MainActor
@Observable
final class CustomTools {
    enum Key {
        /// As JSON `[CustomTool]`.
        static let tools = "feishu.customTools"
    }

    enum Asked {
        /// Taken; what to tell the asker.
        case accepted(String)
        /// A confirmation card went out; nothing runs until its button.
        case confirming(String)
        /// Why not, for the model or the asker.
        case refused(String)
    }

    private(set) var tools: [CustomTool]
    @ObservationIgnored weak var channel: FeishuChannel?
    /// The Claude Code executable, once LUMO has found it.
    @ObservationIgnored var claude: (() -> URL?)?
    @ObservationIgnored private let log = AppLog("feishu")

    init() {
        tools = UserDefaults.standard.data(forKey: Key.tools).flatMap { try? JSONDecoder().decode([CustomTool].self, from: $0) } ?? []
    }

    /// Adds the tool, or replaces the one with its id.
    func save(_ tool: CustomTool) {
        let tool = tool.tidied
        if let index = tools.firstIndex(where: { $0.id == tool.id }) {
            tools[index] = tool
        } else {
            tools.append(tool)
        }
        store()
        // Kept to admins now: ticks from before would come back to life if it were opened again.
        if tool.effectiveAudience == .admins { channel?.untick(tool: tool.id) }
        log.info("custom tool saved: \(tool.function) \(tool.access.rawValue) \(tool.effectiveAudience.rawValue)"
            + (tool.isEnabled ? "" : " (off)"))
    }

    func remove(_ id: String) {
        tools.removeAll { $0.id == id }
        store()
        channel?.untick(tool: id)
        log.info("custom tool removed: \(id)")
    }

    private func store() {
        UserDefaults.standard.set(try? JSONEncoder().encode(tools), forKey: Key.tools)
    }

    /// The tools this person may ask for in this kind of chat.
    func offered(to openID: String, in kind: RemoteMessage.ChatKind) -> [CustomTool] {
        guard let channel else { return [] }
        let person = channel.people.first { $0.id == openID }
        return tools.filter { $0.refusal(isAdmin: person?.isAdmin ?? false, ticked: person?.tools ?? [], chatKind: kind) == nil }
    }

    /// Hands a request to a tool. `confirmed` is true when the asker named the tool with
    /// its keyword; when the model picked a tool that runs commands, the asker is asked first.
    func ask(_ tool: CustomTool, request: String, quoted: String?, message: RemoteMessage, confirmed: Bool) async -> Asked {
        guard let channel else { return .refused("飞书没有配置好") }
        let person = channel.people.first { $0.id == message.senderID }
        if let reason = tool.refusal(isAdmin: person?.isAdmin ?? false, ticked: person?.tools ?? [], chatKind: message.chatKind) {
            log.info("audit: denied tool \(tool.function) to \(message.senderID) in \(message.chatID)")
            return .refused(reason)
        }
        guard let claude = claude?() else { return .refused("这台 Mac 上找不到 Claude Code") }
        var project: QuestionProject?
        if !tool.project.isEmpty {
            project = channel.questions.projects.first { $0.name == tool.project }
            guard project != nil else { return .refused("「\(tool.title)」配置的项目「\(tool.project)」已经不在项目列表里，请管理员在设置里改一下") }
        }
        // Cut once, here: the confirmation card and Claude get the same text.
        let quoted = quoted.map { $0.count > CustomTool.requestLimit ? String($0.prefix(CustomTool.requestLimit)) + "…" : $0 }
        let origin = await channel.origin(of: message, text: request, quoted: quoted)
        let input = tool.input(request: request, quoted: quoted, asker: origin.asker, place: origin.place)
        let job = RemoteJobs.Request(title: tool.title, cardTitle: tool.cardTitle, message: message, origin: origin,
                                     reviewed: tool.reviewed) { [project] in
            RemoteJobs.Output(text: try await tool.answer(input: input, project: project, claude: claude), note: tool.source)
        }
        log.info("audit: tool \(tool.function) asked by \(message.senderID) in \(message.chatID)"
            + (confirmed ? ", by keyword" : ", picked by the model"))
        if tool.access == .commands, !confirmed {
            let sent = await channel.jobs.confirm(job, check: { [weak self] in self?.stillAllowed(tool, for: message) }) { id, decided in
                tool.confirmCard(id: id, request: request, quoted: quoted, decided: decided)
            }
            return sent ? .confirming("「\(tool.title)」会在这台 Mac 上执行命令，确认卡片发给你了，点「执行」才开始。")
                : .refused("确认卡片没发出去")
        }
        if let reason = await channel.jobs.submit(job) { return .refused(reason) }
        return .accepted(tool.takenNote)
    }

    /// Asked when a confirmation card is clicked: the tool as it was confirmed must still be
    /// there unchanged, and the person must still be allowed to use it.
    private func stillAllowed(_ tool: CustomTool, for message: RemoteMessage) -> String? {
        guard let current = tools.first(where: { $0.id == tool.id }) else { return "「\(tool.title)」已经被删掉了" }
        guard current == tool else { return "「\(tool.title)」改过了，再说一次要做的事" }
        let person = channel?.people.first { $0.id == message.senderID }
        return current.refusal(isAdmin: person?.isAdmin ?? false, ticked: person?.tools ?? [], chatKind: message.chatKind)
    }

    /// The skills in the user's own Claude folder, to start a tool from.
    static func localSkills() -> [LocalSkill] {
        LocalSkill.all(in: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/skills", isDirectory: true))
    }
}
