import Foundation

/// What an admin asked to have built from Feishu, as the confirmation card holds it.
public struct DevBrief: Equatable, Sendable {
    public var title: String
    /// What Claude is asked to do: goal, scope, acceptance.
    public var task: String
    public var branch: String
    /// The project named, if any; the card's choice decides in the end.
    public var project: String?

    static let titleLimit = 40
    /// Feishu's input field takes at most 1000 characters.
    public static let taskLimit = 1000

    public init(title: String, task: String, branch: String, project: String? = nil) {
        self.title = title
        self.task = task
        self.branch = branch
        self.project = project
    }

    /// The text as it stood: the first line as the title, a branch named after the time.
    public static func untidied(_ text: String, now: Date = Date()) -> DevBrief {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let first = trimmed.split(whereSeparator: \.isNewline).first.map(String.init) ?? trimmed
        return DevBrief(title: String(first.prefix(titleLimit)), task: String(trimmed.prefix(taskLimit)),
                        branch: defaultBranch(now: now))
    }

    /// `feat/feishu-1210-2130`: unique enough for one person's work started from a phone.
    public static func defaultBranch(now: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MMdd-HHmm"
        return "feat/feishu-" + formatter.string(from: now)
    }

    /// The model's JSON answer, or the arguments of `start_development`; nil without a
    /// title or a task.
    public static func parse(_ answer: String) -> DevBrief? {
        guard let start = answer.firstIndex(of: "{"), let end = answer.lastIndex(of: "}"), start < end,
              let object = (try? JSONSerialization.jsonObject(with: Data(answer[start...end].utf8))) as? [String: Any]
        else { return nil }
        func field(_ key: String) -> String {
            ((object[key] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let title = String(field("title").prefix(titleLimit))
        let task = String(field("task").prefix(taskLimit))
        guard !title.isEmpty, !task.isEmpty else { return nil }
        let project = field("project")
        return DevBrief(title: title, task: task, branch: branchName(field("branch")) ?? defaultBranch(),
                        project: project.isEmpty ? nil : project)
    }

    /// The brief as JSON, for the model to merge an addition into.
    public var json: String {
        let object: [String: String] = ["title": title, "task": task, "branch": branch, "project": project ?? ""]
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// What the model is asked when the admin adds to a brief.
    public func mergeQuestion(_ addition: String, instruction: String) -> String {
        "已有说明：\n\(json)\n\n补充：\n\(addition)\n\n\(instruction)"
    }

    /// A branch name git takes and a person would write: lower case, `/`, `-`, `.`, `_`;
    /// nil when nothing is left of it. Git's own check still runs before use.
    public static func branchName(_ raw: String) -> String? {
        let mapped = raw.lowercased().map { character -> Character in
            character.isASCII && (character.isLetter || character.isNumber || "/._-".contains(character)) ? character : "-"
        }
        var name = String(mapped)
        while name.contains("--") { name = name.replacingOccurrences(of: "--", with: "-") }
        while name.contains("//") { name = name.replacingOccurrences(of: "//", with: "/") }
        name = name.trimmingCharacters(in: CharacterSet(charactersIn: "/-."))
        return name.isEmpty ? nil : name
    }
}

/// How the first round starts.
public enum DevStartMode: String, CaseIterable, Sendable, Codable {
    /// Claude gets on with it.
    case direct
    /// Claude only plans; the plan comes as a card to go ahead with.
    case plan

    public var title: String {
        switch self {
        case .direct: "直接开始"
        case .plan: "先出方案"
        }
    }
}

/// The models a card offers. Aliases, so a newer model of the family is picked up.
public enum DevModel {
    public static let options: [(value: String, title: String)] = [
        ("", "默认"), ("opus", "Opus"), ("sonnet", "Sonnet"), ("fable", "Fable"), ("haiku", "Haiku"),
    ]

    public static func title(_ value: String) -> String {
        options.first { $0.value == value }?.title ?? value
    }
}

/// A session started from Feishu: where it works and who it answers to. Kept across
/// restarts, so a reply to its card resumes it.
public struct DevSessionRecord: Codable, Equatable, Sendable, Identifiable {
    /// Claude's session id, given to it on the first round.
    public let id: String
    public var title: String
    /// What Claude was asked to do, sent again if the first round never got going.
    public let task: String
    public let mode: DevStartMode
    public let project: String
    public let directory: String
    public let branch: String
    public let model: String
    /// The admin it answers to, and the bot they use.
    public let admin: String
    public let bot: String
    public let createdAt: Date
    /// The development task it belongs to.
    public var taskID: UUID?
    /// Rounds finished.
    public var rounds: Int = 0
    /// Claude has made the session, so later rounds resume it.
    public var created = false
    /// The plan was accepted: rounds no longer start in plan mode.
    public var planApproved = false
    /// Cards that asked something, by message id: once answered or moot, a reply to one
    /// is not the next thing to say.
    public var requestCards: [String] = []
    public var ended = false
    /// Cards sent about it, by message id: a reply to any of them is for it.
    public var cards: [String] = []

    public init(id: String, title: String, task: String = "", mode: DevStartMode = .direct, project: String,
                directory: String, branch: String, model: String, admin: String, bot: String, createdAt: Date,
                taskID: UUID? = nil) {
        self.id = id
        self.title = title
        self.task = task
        self.mode = mode
        self.project = project
        self.directory = directory
        self.branch = branch
        self.model = model
        self.admin = admin
        self.bot = bot
        self.createdAt = createdAt
        self.taskID = taskID
    }

    /// What to type to carry on in a terminal.
    public var resumeCommand: String {
        "cd \(shellQuoted(directory)) && claude --resume \(id)"
    }

    private func shellQuoted(_ text: String) -> String {
        text.allSatisfy { $0.isLetter || $0.isNumber || "/._-~".contains($0) }
            ? text : "'" + text.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    /// Whether a round starts in plan mode.
    public var plans: Bool { mode == .plan && !planApproved }

    /// At most `limit`, the oldest ended ones dropped. One not ended is never dropped: its
    /// events would have nowhere to go.
    public static func trimmed(_ records: [DevSessionRecord], limit: Int = 30) -> [DevSessionRecord] {
        var kept = records
        while kept.count > limit, let index = kept.firstIndex(where: \.ended) {
            kept.remove(at: index)
        }
        return kept
    }
}

/// A click on a dev session's card. Buttons carry a value; form buttons only a name, and
/// are found by the card's message id.
public enum DevAction: Equatable, Sendable {
    /// A request answered: by its token.
    case allow(String)
    case always(String)
    case deny(String)
    /// One option of a single question.
    case pick(String, option: Int)
    case stop(session: String)
    case end(session: String)
    case desk(session: String)
    /// The confirmation form's buttons, and the answers form's.
    case start
    case cancel
    case answer

    public static let startName = "dev_start"
    public static let cancelName = "dev_cancel"
    public static let answerName = "dev_answer"

    public static func parse(_ value: [String: String], name: String) -> DevAction? {
        switch name {
        case startName: return .start
        case cancelName: return .cancel
        case answerName: return .answer
        default: break
        }
        guard value["action"] == "dev", let op = value["op"] else { return nil }
        let token = value["token"] ?? ""
        let session = value["session"] ?? ""
        switch op {
        case "allow": return .allow(token)
        case "always": return .always(token)
        case "deny": return .deny(token)
        case "pick": return Int(value["option"] ?? "").map { .pick(token, option: $0) }
        case "stop": return .stop(session: session)
        case "end": return .end(session: session)
        case "desk": return .desk(session: session)
        default: return nil
        }
    }

    var value: [String: String] {
        switch self {
        case .allow(let token): ["action": "dev", "op": "allow", "token": token]
        case .always(let token): ["action": "dev", "op": "always", "token": token]
        case .deny(let token): ["action": "dev", "op": "deny", "token": token]
        case .pick(let token, let option): ["action": "dev", "op": "pick", "token": token, "option": String(option)]
        case .stop(let session): ["action": "dev", "op": "stop", "session": session]
        case .end(let session): ["action": "dev", "op": "end", "session": session]
        case .desk(let session): ["action": "dev", "op": "desk", "session": session]
        case .start, .cancel, .answer: [:]
        }
    }
}
