import BellSupport
import Foundation

/// The fixed commands a remote channel understands. Anything else is not a command: the
/// text is never run, never handed to a shell and never put in front of Claude.
public enum RemoteCommand: Equatable, Sendable {
    case help
    /// The sessions open now.
    case list
    /// Counts of sessions by state, and the tasks in progress.
    case status
    /// Open sessions and the most recently closed ones.
    case sessions
    /// One session; the argument is a prefix of its id. Nil means the session the replied
    /// card was about.
    case session(String?)
    /// A code review of the MR linked in the text: `/agent review <link>`, or any message
    /// with an MR link in it. Holds the text after `review`; only the link is used.
    case review(String)
    /// `提需求 …`: the text after the word, tidied into a requirement draft.
    case requirement(String)
    /// `我的需求`: what the sender asked for and how far it got.
    case myRequirements
    /// `问项目 …`: the text after the word, a question for Claude about a project's code.
    case question(String)
    /// `开发 …`: what an admin wants built; answered with a confirmation card.
    case develop(String)
    /// 「催审查」「帮我催一下」: the admin's MRs that still wait on reviewers, listed before
    /// each reviewer gets a reminder in Feishu.
    case chase
    /// 「今天的会」「明天的会」: the sender's own meetings of that day, 0 today, 1 tomorrow.
    case meetings(Int)
    /// 「早报」: the admin's morning card, the same one sent on workday mornings.
    case brief
    /// 「任务」: the background jobs that wait or run now, for an admin to stop.
    case jobs
    /// `/agent` followed by something it does not know.
    case unknown(String)
    /// Plain text, not addressed to `/agent`.
    case none

    public static func parse(_ text: String) -> RemoteCommand {
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard let first = words.first?.lowercased() else { return .none }
        if let rest = requirementText(text) { return .requirement(rest) }
        if let rest = Self.text(after: questionWord, in: text) { return .question(rest) }
        if let rest = developText(text) { return .develop(rest) }
        if text.trimmingCharacters(in: CharacterSet(charactersIn: "?？。.").union(.whitespacesAndNewlines)) == myRequirementsWord {
            return .myRequirements
        }
        if isChase(text) { return .chase }
        let plain = normalized(text)
        if let day = meetingWords.firstIndex(where: { $0.contains(plain) }) { return .meetings(day) }
        if briefWords.contains(plain) { return .brief }
        if jobsWords.contains(plain) { return .jobs }
        if ["help", "帮助", "/help"].contains(first), words.count == 1 { return .help }
        guard first == "/agent" else { return text.contains(Self.mergeRequestMarker) ? .review(text) : .none }
        guard words.count > 1 else { return .help }
        let verb = words[1].lowercased()
        let argument = words.count > 2 ? words[2] : nil
        switch verb {
        case "help": return .help
        case "list": return .list
        case "status": return .status
        case "sessions": return .sessions
        case "session": return .session(argument)
        case "review": return .review(words.dropFirst(2).joined(separator: " "))
        case "jobs": return .jobs
        default: return .unknown(words[1])
        }
    }

    /// In every GitLab MR link.
    static let mergeRequestMarker = "/-/merge_requests/"

    static let requirementWord = "提需求"
    static let myRequirementsWord = "我的需求"
    static let questionWord = "问项目"
    static let developWord = "开发"
    /// What asks for 催审查, once spaces, punctuation and case are dropped.
    static let chaseWords: Set<String> = ["催审查", "催审", "催一下", "催一下审查", "帮我催一下", "帮我催催", "帮我催一下审查",
                                          "催review", "催一下review", "帮我催一下review"]

    /// Asking for the day's meetings, today's first, then tomorrow's; the whole message,
    /// once normalized, so 「今天的会开得怎么样」 stays small talk.
    static let meetingWords: [Set<String>] = [
        ["今天的会", "今天的会议", "今天有什么会", "今天有哪些会", "我今天有什么会", "我今天有哪些会", "今日会议", "我的会"],
        ["明天的会", "明天的会议", "明天有什么会", "明天有哪些会", "我明天有什么会", "我明天有哪些会"],
    ]
    static let briefWords: Set<String> = ["早报", "今日早报", "看早报", "发早报", "今天的早报"]
    static let jobsWord = "任务"
    /// The whole message, so 「任务做完了吗」 stays small talk.
    static let jobsWords: Set<String> = [jobsWord, "后台任务", "看任务", "任务列表"]

    /// Only the whole message: 「催一下张三」 or 「帮我催一下进度」 stay small talk.
    static func isChase(_ text: String) -> Bool {
        chaseWords.contains(normalized(text))
    }

    /// Lowercased, without spaces and punctuation.
    private static func normalized(_ text: String) -> String {
        let kept = text.lowercased().unicodeScalars.filter {
            !CharacterSet.whitespacesAndNewlines.contains($0) && !CharacterSet.punctuationCharacters.contains($0)
        }
        return String(String.UnicodeScalarView(kept))
    }

    /// The text after `开发` when a space or a colon follows it, so 「开发那边说…」 stays
    /// small talk.
    static func developText(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix(developWord) else { return nil }
        let rest = trimmed.dropFirst(developWord.count)
        guard let next = rest.first, next.isWhitespace || ":：".contains(next) else { return nil }
        return self.text(after: developWord, in: trimmed)
    }

    /// The text after `提需求` and any punctuation after it; nil when the text does not
    /// start with the word. Other ways of asking go to small talk, whose model decides.
    static func requirementText(_ text: String) -> String? {
        self.text(after: requirementWord, in: text)
    }

    private static func text(after word: String, in text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix(word) else { return nil }
        return String(trimmed.dropFirst(word.count))
            .trimmingCharacters(in: CharacterSet(charactersIn: ":：,，。.").union(.whitespacesAndNewlines))
    }

    /// The permission it needs; nil for help and what is not a command, which everyone known gets.
    public var capability: RemoteCapability? {
        switch self {
        case .list, .status, .sessions, .session, .develop, .jobs: .sessions
        case .review: .review
        case .requirement, .myRequirements: .requirements
        case .question: .projectQuestions
        case .meetings: .calendar
        // Admins only, checked where it is answered: they read GitLab as the Mac's user.
        case .help, .unknown, .none, .chase, .brief: nil
        }
    }
}

/// A button on the help card: a command without typing it.
public enum MenuCommand: String, CaseIterable, Sendable {
    case list
    case status
    /// A blank requirement form.
    case requirement
    case myRequirements
    /// 催审查, for admins.
    case chase
    /// Today's meetings.
    case meetings
    /// The morning card, for admins.
    case brief
    /// Background jobs that wait or run, for admins.
    case jobs

    public var title: String {
        switch self {
        case .list: "现在的会话"
        case .status: "状态"
        case .requirement: "提需求"
        case .myRequirements: "我的需求"
        case .chase: "催审查"
        case .meetings: "今天的会"
        case .brief: "早报"
        case .jobs: "后台任务"
        }
    }

    /// Sessions mean admins: only they have it.
    public var capability: RemoteCapability {
        switch self {
        case .list, .status, .chase, .brief, .jobs: .sessions
        case .requirement, .myRequirements: .requirements
        case .meetings: .calendar
        }
    }

    var value: [String: String] { ["action": "menu", "command": rawValue] }

    public static func parse(_ value: [String: String]) -> MenuCommand? {
        guard value["action"] == "menu" else { return nil }
        return value["command"].flatMap(MenuCommand.init(rawValue:))
    }
}

/// Builds the cards a remote channel sends: command answers and session notices. Session
/// titles, prompts, replies and task names are the user's own writing; they appear only
/// with `showContent`, since a card leaves this Mac for Feishu's servers.
public struct RemoteReport: Sendable {
    public let live: [Session]
    public let recent: [Session]
    public let tasks: [DevTask]
    public let showContent: Bool
    public let now: Date

    public init(live: [Session], recent: [Session], tasks: [DevTask], showContent: Bool, now: Date = Date()) {
        self.live = live
        self.recent = recent
        self.tasks = tasks
        self.showContent = showContent
        self.now = now
    }

    /// How many sessions a list shows before saying how many more there are.
    static let listLimit = 10

    public static let helpText = helpText(for: Set(RemoteCapability.allCases))

    /// The lines for what this person may do, in the order of `RemoteCapability`.
    public static func helpText(for capabilities: Set<RemoteCapability>) -> String {
        capabilities.sorted().map { capability in
            switch capability {
            case .sessions:
                """
                **/agent list**　现在开着的会话
                **/agent status**　各状态的会话数和进行中的任务
                **/agent sessions**　开着的会话和最近关掉的
                **/agent session <ID>**　一个会话的详情，ID 写前几位就行；回复会话通知卡片时可以不写
                **开发 <要做的事>**　让 Claude Code 在这台 Mac 上开发：先回确认卡片，点「开始开发」才开工；要先在 LUMO 设置里打开「飞书里开发」
                **催审查**　列出你提的 MR 里还没审的人，确认后私聊每人一张卡片；群里 @ 机器人说「帮我催一下」也行
                **早报**　今天的会、待你审查的 MR、你的 MR 卡在谁、会话和需求，一张卡片私聊给你；工作日上班时也会自动发
                **任务**　正在跑和排队的后台任务（问项目、自定义工具），可以在卡片上取消
                """
            case .review:
                "**发一个 GitLab MR 链接**　在这台 Mac 上审查代码，做完回复在原消息下面；也可以写 `/agent review <链接>`"
            case .chat:
                "**直接说话**　闲聊，由模型回答"
            case .chatHistory:
                "**问这里聊过的事**　比如「总结今天的讨论」，模型先读这个聊天的消息再回答"
            case .documents:
                "**发飞书文档链接**　让模型读了总结、回答，或从中整理需求；机器人没权限的文档，第一次会私聊你授权"
            case .calendar:
                "**今天的会 / 明天的会**　看你自己飞书日历上的会；闲聊时也可以直接问，比如「下周一下午有会吗」。第一次会私聊你授权，只查得到你自己的"
            case .projectQuestions:
                "**问项目代码相关的事**　引用一条消息再 @ 机器人问，或发「问项目 <问题>」；机器人读代码分析，确认后回复在原消息下面，要等几分钟"
            case .requirements:
                "**提需求 <内容>**　整理成需求草稿卡片，直接在卡片上改好点「提交」；回复卡片说的话会让机器人补充进去。闲聊时直接说要提需求也行，也可以点下面的「提需求」按钮直接填表\n**我的需求**　看你提过的需求做到哪了：接受了没有、开发任务的进度和提测上线的日子；状态有变化也会私聊告诉你"
            }
        }.joined(separator: "\n")
    }

    /// One line per custom tool: how to ask for it and what it is for. A tool without a
    /// keyword is left out when the person cannot reach the model.
    static func helpText(for tools: [CustomTool], canChat: Bool) -> String {
        tools.compactMap { tool in
            let what = "\(escape(tool.title))：\(escape(tool.trigger))"
            if !tool.keyword.isEmpty {
                return "**\(escape(tool.keyword)) <要做的事>**　\(what)" + (canChat ? "；闲聊时直接说也行" : "")
            }
            return canChat ? "**直接说**　\(what)" : nil
        }.joined(separator: "\n")
    }

    /// The help card for one person: only what they may use. In a group the sessions are
    /// left out, since everyone there reads the card; an admin is told where to look.
    /// `tools` are the custom tools this person may use here; `chatOn` says whether plain
    /// words reach the model, which is the only way to a tool without a keyword.
    public static func helpCard(for granted: Set<RemoteCapability>, unknownWord: String? = nil,
                                inGroup: Bool = false, tools: [CustomTool] = [], chatOn: Bool = true) -> FeishuCard {
        let capabilities = inGroup ? granted.subtracting([.sessions]) : granted
        let note: String? = if inGroup, granted.contains(.sessions) {
            "会话只在私聊里看：私聊机器人发 /agent help"
        } else if capabilities.contains(.sessions) {
            "终端里开的会话只能查看；在飞书里发起的开发，可以在它的卡片上回答和操作"
        } else {
            nil
        }
        let text = [helpText(for: capabilities), helpText(for: tools, canChat: chatOn && granted.contains(.chat))]
            .filter { !$0.isEmpty }.joined(separator: "\n")
        var blocks = unknownWord.map { ["没有 `\(escape($0))` 这条指令。"] } ?? []
        blocks.append(text.isEmpty ? "你还没有可以用的功能，找机器人的管理员开通。" : text)
        let menu = MenuCommand.allCases.filter { capabilities.contains($0.capability) }
        return FeishuCard(title: unknownWord == nil ? "LUMO 能做什么" : "不认识这条指令",
                          tone: unknownWord == nil ? .blue : .grey, blocks: blocks,
                          note: note,
                          buttons: menu.enumerated().map { index, command in
                              .init(command.title, style: index == 0 ? .primary : .default, value: command.value)
                          })
    }

    /// A person asked for something they have no permission for. What can be granted is
    /// asked for with one click; sessions belong to admins and cannot be.
    public static func deniedCard(_ capability: RemoteCapability) -> FeishuCard {
        guard RemoteCapability.grantable.contains(capability) else {
            return FeishuCard(title: "没有权限", tone: .grey,
                              blocks: ["「\(capability.title)」只有机器人的管理员能用。", "发 `/agent help` 看你能用什么。"])
        }
        return FeishuCard(title: "没有权限", tone: .grey,
                          blocks: ["你还没有「\(capability.title)」的权限。点下面的按钮，管理员同意后就能用。",
                                   "发 `/agent help` 看你能用什么。"],
                          buttons: [.init("申请开通", style: .primary, value: AccessAction.want(capability).value)])
    }

    public func answer(_ command: RemoteCommand, about replied: String? = nil) -> FeishuCard {
        switch command {
        // Reviews, requirements and questions are answered by their own flows; asked here, they get the list.
        case .help, .none, .review, .requirement, .myRequirements, .question, .develop, .chase, .meetings, .brief, .jobs:
            return FeishuCard(title: "LUMO 能做什么", tone: .blue, blocks: [Self.helpText],
                              note: "只读：可以查看，不能操作会话")
        case .unknown(let word):
            return FeishuCard(title: "不认识这条指令", tone: .grey,
                              blocks: ["没有 `\(Self.escape(word))` 这条指令。", Self.helpText])
        case .list:
            return list("开着的会话", sessions: ordered(live), empty: "现在没有开着的会话")
        case .sessions:
            let closed = recent.filter(\.isEnded).sorted { ($0.endedAt ?? .distantPast) > ($1.endedAt ?? .distantPast) }
            return list("会话", sessions: ordered(live) + closed.prefix(5), empty: "没有会话")
        case .status:
            return status()
        case .session(let prefix):
            guard let prefix = prefix ?? replied else {
                return FeishuCard(title: "要看哪个会话", tone: .grey,
                                  blocks: ["写上会话 ID 的前几位，比如 `/agent session 1a2b3c4d`。用 `/agent list` 看 ID。"])
            }
            let matches = (live + recent).filter { $0.id.hasPrefix(prefix) }
            let unique = Dictionary(matches.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }).values
            switch unique.count {
            case 0:
                return FeishuCard(title: "找不到这个会话", tone: .grey,
                                  blocks: ["没有 ID 以 `\(Self.escape(prefix))` 开头的会话。用 `/agent sessions` 看看。"])
            case 1:
                return detail(unique.first!)
            default:
                return list("有 \(unique.count) 个会话的 ID 以 \(prefix) 开头", sessions: ordered(Array(unique)), empty: "")
            }
        }
    }

    /// A session needs the user, failed, or finished a long round.
    public func notice(_ notice: Notice, session: Session) -> FeishuCard {
        let tone: FeishuCard.Tone = switch notice.kind {
        case .waiting: .orange
        case .failed: .red
        default: .green
        }
        var blocks = [facts(session)]
        if showContent {
            blocks.append("**\(Self.escape(session.title))**")
            if let body = notice.body, !body.isEmpty { blocks.append(Self.escape(Self.clip(body, 300))) }
        }
        // The privacy title is written to be safe anywhere: project, state, round length.
        return FeishuCard(title: notice.privacyTitle, tone: tone, blocks: blocks,
                          note: "回复这张卡片发 /agent session 看详情 · ID \(AppLog.short(session.id))")
    }

    // MARK: Pieces

    private func list(_ title: String, sessions: [Session], empty: String) -> FeishuCard {
        guard !sessions.isEmpty else { return FeishuCard(title: title, tone: .grey, blocks: [empty]) }
        let shown = sessions.prefix(Self.listLimit).map(line)
        let more = sessions.count > Self.listLimit ? ["还有 \(sessions.count - Self.listLimit) 个没列出"] : []
        return FeishuCard(title: title, tone: tone(for: sessions), blocks: [(shown + more).joined(separator: "\n")],
                          note: "/agent session <ID> 看详情")
    }

    private func line(_ session: Session) -> String {
        var parts = ["\(Self.dot(session)) **\(Self.escape(session.project.name))**"]
        if let branch = session.workBranch ?? session.project.branch { parts.append("`\(Self.escape(branch))`") }
        parts.append("\(Copy.statusWord(session)) \(Copy.elapsed(now.timeIntervalSince(Copy.since(session))))")
        if showContent { parts.append(Self.escape(Self.clip(session.title, 40))) }
        parts.append("`\(AppLog.short(session.id))`")
        return parts.joined(separator: " · ")
    }

    private func detail(_ session: Session) -> FeishuCard {
        var blocks = [facts(session)]
        if showContent {
            blocks.append("**\(Self.escape(session.title))**")
            for summary in Copy.summaryLines(session) {
                blocks.append((summary.asked ? "你：" : "") + Self.escape(Self.clip(summary.text, 300)))
            }
        }
        return FeishuCard(title: "\(Copy.statusWord(session))：\(session.project.name)", tone: tone(for: [session]),
                          blocks: blocks, note: "ID \(session.id)")
    }

    private func facts(_ session: Session) -> String {
        var lines = ["项目：\(Self.escape(session.project.name))"]
        if let branch = session.workBranch ?? session.project.branch { lines.append("分支：`\(Self.escape(branch))`") }
        lines.append("状态：\(Copy.statusWord(session))，\(Copy.elapsed(now.timeIntervalSince(Copy.since(session))))")
        return lines.joined(separator: "\n")
    }

    private func status() -> FeishuCard {
        let order: [RoundState] = [.waiting, .failed, .working, .background, .completed, .interrupted, .idle]
        let counts = order.compactMap { state -> String? in
            let count = live.filter { $0.state == state }.count
            guard count > 0, let sample = live.first(where: { $0.state == state }) else { return nil }
            return "\(Self.dot(sample)) \(Copy.statusWord(sample)) \(count)"
        }
        var blocks = [counts.isEmpty ? "现在没有开着的会话" : "会话：" + counts.joined(separator: "　")]
        let active = tasks.filter { $0.status.isActive }
        if active.isEmpty {
            blocks.append("没有进行中的开发任务")
        } else if showContent {
            blocks.append("开发任务：\n" + active.prefix(Self.listLimit).map { "· \(Self.escape($0.title))　\($0.stage.title)" }
                .joined(separator: "\n"))
        } else {
            let stages = Dictionary(grouping: active, by: \.stage.title).map { "\($0.key) \($0.value.count)" }.sorted()
            blocks.append("开发任务：" + stages.joined(separator: "　"))
        }
        return FeishuCard(title: "LUMO 状态", tone: tone(for: live), blocks: blocks)
    }

    private func ordered(_ sessions: [Session]) -> [Session] {
        let rank: [RoundState: Int] = [.waiting: 0, .failed: 1, .working: 2, .background: 3, .completed: 4, .interrupted: 5, .idle: 6]
        return sessions.sorted {
            if $0.isEnded != $1.isEnded { return !$0.isEnded }
            let left = rank[$0.state] ?? 9, right = rank[$1.state] ?? 9
            return left != right ? left < right : Copy.since($0) > Copy.since($1)
        }
    }

    private func tone(for sessions: [Session]) -> FeishuCard.Tone {
        let open = sessions.filter { !$0.isEnded }
        if open.contains(where: { $0.state == .waiting }) { return .orange }
        if open.contains(where: { $0.state == .failed }) { return .red }
        return .blue
    }

    /// The lamps in text: Feishu's cards have no shapes of their own.
    static func dot(_ session: Session) -> String {
        if session.isEnded { return "⚪" }
        switch session.state {
        case .waiting: return "🟠"
        case .failed: return "🔴"
        case .completed: return "🟢"
        case .working, .background: return "🔵"
        case .interrupted, .idle: return "⚪"
        }
    }

    /// lark_md reads `*`, `_`, `~`, backticks, links and `<at>`; the user's text must not.
    static func escape(_ text: String) -> String {
        var out = ""
        for character in text {
            if "\\*_~`[]<>".contains(character) { out.append("\\") }
            out.append(character)
        }
        return out
    }

    public static func clip(_ text: String, _ limit: Int) -> String {
        let line = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        return line.count > limit ? String(line.prefix(limit)) + "…" : line
    }
}
