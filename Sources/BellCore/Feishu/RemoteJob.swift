import Foundation

/// A click on a card of a background job: work Claude does on this Mac for someone in
/// Feishu, such as a project question or a custom tool.
public enum JobAction: Equatable, Sendable {
    /// An admin sends a checked answer on to the asker.
    case send(String)
    /// An admin keeps it back.
    case hold(String)
    /// The asker starts a tool that waited for their word.
    case run(String)
    /// The asker does not start it.
    case drop(String)
    /// An admin stops a job that waits or runs.
    case cancel(String)

    public var id: String {
        switch self {
        case .send(let id), .hold(let id), .run(let id), .drop(let id), .cancel(let id): id
        }
    }

    private var verb: String {
        switch self {
        case .send: "send"
        case .hold: "hold"
        case .run: "run"
        case .drop: "drop"
        case .cancel: "cancel"
        }
    }

    public var value: [String: String] { ["action": "job", "do": verb, "id": id] }

    /// The same click from the 任务 card, which is answered with the list again.
    var listValue: [String: String] { value.merging(["from": "list"]) { first, _ in first } }

    public static func isFromList(_ value: [String: String]) -> Bool { value["from"] == "list" }

    public static func parse(_ value: [String: String]) -> JobAction? {
        guard value["action"] == "job", let id = value["id"], !id.isEmpty else { return nil }
        switch value["do"] {
        case "send": return .send(id)
        case "hold": return .hold(id)
        case "run": return .run(id)
        case "drop": return .drop(id)
        case "cancel": return .cancel(id)
        default: return nil
        }
    }
}

/// Who asked for a job, where and in what words, as the admins' cards show it.
public struct JobOrigin: Equatable, Sendable {
    public let asker: String
    /// `群聊「…」` or `私聊`.
    public let place: String
    public let inGroup: Bool
    public let text: String
    public let quoted: String?

    public init(asker: String, place: String, inGroup: Bool, text: String, quoted: String? = nil) {
        self.asker = asker
        self.place = place
        self.inGroup = inGroup
        self.text = text
        self.quoted = quoted
    }
}

/// A job as the 任务 card lists it.
public struct JobLine: Equatable, Identifiable, Sendable {
    public enum State: Equatable, Sendable {
        case queued
        case running
        /// Done; its answer waits for an admin's click.
        case review
    }

    public let id: String
    /// What it is: 「问项目 · robot」, or a custom tool's name.
    public let title: String
    public let asker: String
    public let place: String
    public var state: State
    /// When it was asked for; once running, when it started.
    public var since: Date

    public init(id: String, title: String, asker: String, place: String, state: State, since: Date) {
        self.id = id
        self.title = title
        self.asker = asker
        self.place = place
        self.state = state
        self.since = since
    }
}

/// The cards every background job shares: the answer, the admins' check, a failure, and
/// the list of what runs now. Each job only brings its own title, text and footnote.
public enum JobCards {
    /// How many jobs the 任务 card lists with a button each.
    static let listLimit = 6

    /// The answer for the asker, under their message.
    public static func answer(_ text: String, title: String = "", note: String, limit: Int = 8000) -> FeishuCard {
        FeishuCard(title: title, tone: title.isEmpty ? .grey : .blue, blocks: [RemoteChat.cardText(text, limit: limit)], note: note)
    }

    /// The answer for an admin to check. `decided` is what they chose, once they have:
    /// the card then loses its buttons and says so.
    public static func review(id: String, title: String, origin: JobOrigin, answer: String, note: String, limit: Int = 8000,
                              decided: Bool? = nil) -> FeishuCard {
        let status: String = switch decided {
        case nil: "点「\(origin.inGroup ? "发到群里" : "回复对方")」才会回复对方；点「不发」对方会被告知这次没有结果"
        case true?: "已回复对方"
        case false?: "没有发出"
        }
        let buttons: [FeishuCard.Button] = decided == nil ? [
            FeishuCard.Button(origin.inGroup ? "发到群里" : "回复对方", style: .primary, value: JobAction.send(id).value),
            FeishuCard.Button("不发", value: JobAction.hold(id).value),
        ] : []
        return FeishuCard(title: "确认后发出 · \(title)", tone: decided == nil ? .blue : .grey,
                          blocks: [asked(origin), "**答案**\n" + RemoteChat.cardText(answer, limit: limit)],
                          note: note + "\n" + status, buttons: buttons)
    }

    /// No answer: what went wrong. `askerTold` is nil when the reader is the asker.
    public static func failed(_ reason: String, title: String, origin: JobOrigin, askerTold: Bool?) -> FeishuCard {
        FeishuCard(title: "没做完 · \(title)", tone: .red,
                   blocks: [asked(origin), "**原因**　\(RemoteReport.escape(reason))"],
                   note: askerTold.map { $0 ? "已经告诉对方这次没有结果，没说原因" : "对方没有收到任何回复" })
    }

    /// What an asker who is not an admin hears when their job gave no answer. The reason
    /// stays with the admins: it may name paths and errors of this Mac.
    public static let failedNote = FeishuCard(title: "", tone: .grey, blocks: ["这次没能处理完。过一会儿可以再试一次，一直不行就找机器人的管理员。"])
    public static let heldNote = FeishuCard(title: "", tone: .grey, blocks: ["这次没有可以回复的结果。需要的话换个问法再问一次，或者直接找管理员。"])
    public static let cancelledNote = FeishuCard(title: "", tone: .grey, blocks: ["这次请求被管理员取消了。"])

    /// 任务: what runs and waits now, each with a button that stops it; then the answers
    /// still waiting for an admin, each with a button that drops it.
    public static func list(_ all: [JobLine], now: Date = Date()) -> FeishuCard {
        // What can still be stopped comes first, so a pile of unchecked answers never hides it.
        let jobs = all.filter { $0.state == .running } + all.filter { $0.state == .queued } + all.filter { $0.state == .review }
        guard !jobs.isEmpty else {
            return FeishuCard(title: "后台任务", tone: .grey, blocks: ["现在没有在跑或排队的后台任务。"],
                              note: "这里只列问项目和自定义工具；开发会话发 /agent list 看")
        }
        let shown = jobs.prefix(listLimit)
        let lines = shown.enumerated().map { index, job in
            "**\(index + 1). \(RemoteReport.escape(job.title))**　\(state(job, now: now))\n"
                + "<font color='grey'>\(RemoteReport.escape(job.asker)) · \(RemoteReport.escape(job.place))</font>"
        }
        let more = jobs.count > shown.count ? ["还有 \(jobs.count - shown.count) 个没列出来。"] : []
        let buttons = shown.enumerated().map { index, job in
            job.state == .review
                ? FeishuCard.Button("不发 \(index + 1)", value: JobAction.hold(job.id).listValue)
                : FeishuCard.Button("取消 \(index + 1)", style: .danger, value: JobAction.cancel(job.id).value)
        }
        return FeishuCard(title: "后台任务", tone: .blue, blocks: lines + more,
                          note: "一次只跑一个，其余的排队。这里只列问项目和自定义工具；开发会话发 /agent list 看", buttons: buttons)
    }

    static func state(_ job: JobLine, now: Date) -> String {
        let minutes = max(0, Int(now.timeIntervalSince(job.since) / 60))
        let waited = minutes == 0 ? "不到 1 分钟" : "\(minutes) 分钟"
        switch job.state {
        case .queued: return "排队中，等了 \(waited)"
        case .running: return "进行中，跑了 \(waited)"
        case .review: return "已做完，等管理员确认"
        }
    }

    private static func asked(_ origin: JobOrigin) -> String {
        var lines = ["**\(RemoteReport.escape(origin.asker))** 在\(RemoteReport.escape(origin.place))问："]
        if let quoted = origin.quoted { lines.append(quote("引用：" + quoted)) }
        if !origin.text.isEmpty { lines.append(quote(origin.text)) }
        return lines.joined(separator: "\n")
    }

    /// The text as a quote block, cut to a few lines' worth.
    public static func quote(_ text: String) -> String {
        RemoteReport.clip(RemoteReport.escape(text), 600).split(separator: "\n").map { "> " + $0 }.joined(separator: "\n")
    }

    /// The whole text as a quote block, line by line: for what someone has to read in
    /// full before agreeing to it.
    public static func quoteAll(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).map { "> " + RemoteReport.escape(String($0)) }.joined(separator: "\n")
    }
}

/// What the bot says about a message it will not act on, so nobody is left wondering
/// whether it is broken. Each kind is said at most once in a while to each sender.
public struct GateNotices: Sendable {
    /// A message redelivered later than this is not worth an answer any more.
    static let staleLimit: TimeInterval = 3600
    static let quiet: TimeInterval = 300

    private var told: [String: Date] = [:]

    public init() {}

    /// The sentence for this verdict; nil when nothing should be said. `maxAge` is the
    /// gate's: a message older than that was redelivered, and only a late text is worth a word.
    public mutating func text(for verdict: RemoteGate.Verdict, message: RemoteMessage, maxAge: TimeInterval = 120,
                              now: Date = Date()) -> String? {
        let text: String
        switch verdict {
        case .unsupported:
            guard now.timeIntervalSince(message.sentAt) <= maxAge else { return nil }
            // A text message with no words is someone who only @-ed the bot.
            text = ["text", "post"].contains(message.type)
                ? "没看到要做的事。@ 我之后写上要说的话，或者发「帮助」看我能做什么。"
                : "我现在只看得懂文字消息，图片、文件和语音还处理不了。把要说的打成文字发给我。"
        case .stale:
            guard now.timeIntervalSince(message.sentAt) <= Self.staleLimit else { return nil }
            text = "这条消息送到我这里时已经晚了几分钟（这台 Mac 可能刚睡醒或断过网），我没有处理。还需要的话再发一次。"
        case .rateLimited:
            text = "你发得太快了，我先歇一会儿。过一分钟再发。"
        case .accept, .duplicate, .notAllowed, .notMentioned:
            return nil
        }
        let key = "\(message.senderID)|\(verdict.rawValue)"
        if let last = told[key], now.timeIntervalSince(last) < Self.quiet { return nil }
        told = told.filter { now.timeIntervalSince($0.value) < Self.quiet }
        told[key] = now
        return text
    }
}
