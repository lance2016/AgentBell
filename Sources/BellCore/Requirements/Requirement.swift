import Foundation

/// Something someone wants built, collected before it becomes development work. Apart from
/// a task on purpose: one requirement may become several tasks, or none. Every requirement
/// says where it came from (`sources`) and what happened to it (`events`).
public struct Requirement: Sendable, Equatable, Identifiable {
    public enum Status: String, Sendable, CaseIterable, Codable {
        /// Tidied up from a Feishu message, waiting for the person who asked to confirm.
        case draft
        /// In, waiting to be looked at.
        case new
        case accepted
        case done
        /// Looked at and not to be built; `rejectReason` says why.
        case rejected
        /// Taken back by the person who asked, or a draft never confirmed.
        case withdrawn

        public var title: String {
            switch self {
            case .draft: "草稿"
            case .new: "待评估"
            case .accepted: "已接受"
            case .done: "已完成"
            case .rejected: "不做"
            case .withdrawn: "已撤回"
            }
        }

        /// Still to be dealt with.
        public var isOpen: Bool { self == .new || self == .accepted }

        /// What the user may set by hand; a draft is made only in Feishu.
        public static let settable: [Status] = [.new, .accepted, .done, .rejected, .withdrawn]
    }

    /// What kind of ask it is, which decides the way it goes once taken on.
    public enum Kind: String, Sendable, CaseIterable, Codable {
        /// Something new: a technical plan first, then tasks.
        case feature
        /// More about a requirement already in: merged into it, or an issue on its task.
        case supplement
        /// Something broken: looked into first, a task only when code has to change.
        case bug

        public var title: String {
            switch self {
            case .feature: "新需求"
            case .supplement: "补充"
            case .bug: "Bug"
            }
        }
    }

    /// What became of the technical plan.
    public enum PlanDecision: String, Sendable, Codable {
        /// Read and agreed: tasks may be made from it.
        case approved
        /// Too small to need one: tasks made straight away.
        case skipped
    }

    public let id: UUID
    /// `R-0001` onwards, unique in the folder.
    public let number: Int
    public var title: String
    public var body: RequirementBody
    public var kind: Kind
    /// For a supplement: the requirement it adds to.
    public var parentID: UUID?
    /// Claude sessions started to write its plan or look into the bug, oldest first.
    public var sessions: [RequirementSession]
    public var planDecision: PlanDecision?
    public var status: Status
    public var priority: DevTask.Priority
    /// Who asked for it, when known.
    public var reporter: RequirementPerson?
    /// Where it came from, the first one where it started.
    public var sources: [RequirementSource]
    /// The development tasks made from it or linked to it.
    public var taskIDs: [UUID]
    public var events: [RequirementEvent]
    public var rejectReason: String
    /// Nobody tidied it into its fields yet: the model was off or failed, or it was
    /// imported as it stood.
    public var needsTidying: Bool
    /// Feishu cards sent about it, newest last: a reply to any of them is about it.
    public var cardMessageIDs: [String]
    /// When its reporter was reminded in a direct chat that the draft waits for them.
    public var remindedAt: Date?
    public let createdAt: Date
    public var updatedAt: Date
    /// Keys in `requirement.json` this version does not know, written back as they were.
    var extra: [String: JSONValue]

    public init(id: UUID = UUID(), number: Int, title: String, body: RequirementBody = RequirementBody(),
                kind: Kind = .feature, parentID: UUID? = nil, sessions: [RequirementSession] = [],
                planDecision: PlanDecision? = nil,
                status: Status = .new, priority: DevTask.Priority = .p2, reporter: RequirementPerson? = nil,
                sources: [RequirementSource] = [], taskIDs: [UUID] = [], events: [RequirementEvent] = [],
                rejectReason: String = "", needsTidying: Bool = false, cardMessageIDs: [String] = [],
                remindedAt: Date? = nil, createdAt: Date, updatedAt: Date? = nil) {
        self.id = id
        self.number = number
        self.title = title
        self.body = body
        self.kind = kind
        self.parentID = parentID
        self.sessions = sessions
        self.planDecision = planDecision
        self.status = status
        self.priority = priority
        self.reporter = reporter
        self.sources = sources
        self.taskIDs = taskIDs
        self.events = events
        self.rejectReason = rejectReason
        self.needsTidying = needsTidying
        self.cardMessageIDs = cardMessageIDs
        self.remindedAt = remindedAt
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
        self.extra = [:]
    }

    public var code: String { Self.code(number) }

    /// Whether `messageID` is the last card sent about it: an older draft card still shows
    /// fields from before the reporter added to them.
    public func isNewestCard(_ messageID: String) -> Bool { cardMessageIDs.last == messageID }

    /// Taken on, and every task made from it or linked to it is over, at least one done:
    /// it waits for the user to call it finished. Not done by itself, since finishing tells
    /// the person who asked.
    public func waitsToBeClosed(given tasks: [DevTask]) -> Bool {
        status == .accepted && !tasks.isEmpty && tasks.allSatisfy(\.status.isClosed) && tasks.contains { $0.status == .done }
    }

    /// The requirement with a supplement written into its 补充, under the supplement's code
    /// and who asked, with a line in its history.
    public func mergingSupplement(_ supplement: Requirement, at date: Date = Date()) -> Requirement {
        let who = supplement.reporter.flatMap { $0.name.isEmpty ? nil : "，\($0.name)" } ?? ""
        let block = (["补充 \(supplement.code)\(who)：\(supplement.title)", supplement.body.labeledText])
            .filter { !$0.isEmpty }.joined(separator: "\n\n")
        var next = self
        next.body.notes = body.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? block : body.notes + "\n\n" + block
        return next.noting("并入补充 \(supplement.code)", by: "我", at: date)
    }

    public static func code(_ number: Int) -> String { String(format: "R-%04d", number) }

    /// `R-12`, `r-0012` or `12` back to 12.
    public static func number(in text: String) -> Int? {
        var text = text.trimmingCharacters(in: .whitespaces).uppercased()
        if text.hasPrefix("R-") { text.removeFirst(2) }
        return Int(text).flatMap { $0 > 0 ? $0 : nil }
    }

    /// The same requirement with one more line in its history.
    public func noting(_ text: String, by actor: String, at date: Date = Date()) -> Requirement {
        var next = self
        next.events.append(RequirementEvent(at: date, by: actor, text: text))
        next.updatedAt = date
        return next
    }
}

/// A Claude session started from a requirement, to write its plan or look into the bug.
public struct RequirementSession: Sendable, Equatable, Codable, Identifiable {
    public let id: String
    /// Where it was started, and resumes.
    public let directory: String
    public let startedAt: Date

    public init(id: String, directory: String, startedAt: Date) {
        self.id = id
        self.directory = directory
        self.startedAt = startedAt
    }
}

/// The parts of a requirement people write. Any of them may be empty.
public struct RequirementBody: Sendable, Equatable {
    /// 背景或现象: what happens now, or why it is wanted.
    public var background: String
    /// 期望: what should happen.
    public var expectation: String
    /// 验收标准: how to tell it is done.
    public var acceptance: String
    /// 补充: anything else, including sections an editor added that the app does not know.
    public var notes: String

    public init(background: String = "", expectation: String = "", acceptance: String = "", notes: String = "") {
        self.background = background
        self.expectation = expectation
        self.acceptance = acceptance
        self.notes = notes
    }

    public var isEmpty: Bool { background.isEmpty && expectation.isEmpty && acceptance.isEmpty && notes.isEmpty }

    /// The parts that have text, each after its name: `背景：……`, a blank line between.
    public var labeledText: String {
        Field.allCases.compactMap { field -> String? in
            let text = self[field].trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : "\(field.rawValue)：\(text)"
        }.joined(separator: "\n\n")
    }

    /// The fields the model looks at, by their Chinese names, which are also the headings
    /// of `requirement.md`.
    public enum Field: String, CaseIterable, Sendable {
        case background = "背景"
        case expectation = "期望"
        case acceptance = "验收标准"
        case notes = "补充"
    }

    public subscript(field: Field) -> String {
        get {
            switch field {
            case .background: background
            case .expectation: expectation
            case .acceptance: acceptance
            case .notes: notes
            }
        }
        set {
            switch field {
            case .background: background = newValue
            case .expectation: expectation = newValue
            case .acceptance: acceptance = newValue
            case .notes: notes = newValue
            }
        }
    }

    /// The fields a requirement should have and lacks; 补充 is never missing.
    public var missing: [Field] {
        [Field.background, .expectation, .acceptance].filter { self[$0].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
}

/// Someone who asked for something: a name, and their Feishu id when it came through
/// Feishu.
public struct RequirementPerson: Sendable, Equatable, Codable {
    public var name: String
    public var feishuOpenID: String?

    public init(name: String, feishuOpenID: String? = nil) {
        self.name = name
        self.feishuOpenID = feishuOpenID
    }
}

/// One line of a requirement's history.
public struct RequirementEvent: Sendable, Equatable, Codable {
    public let at: Date
    /// 我, 机器人, or the name of the person in Feishu.
    public let by: String
    public let text: String

    public init(at: Date, by: String, text: String) {
        self.at = at
        self.by = by
        self.text = text
    }
}

/// Where a requirement came from: what kind of place, who, when, the link back and a copy
/// of the words as they were then.
///
/// `kind` is open: a later version may add kinds, and this one keeps them as they are and
/// shows them plainly. Details that belong to one kind go in `details`, so a new kind needs
/// no new fields.
public struct RequirementSource: Sendable, Equatable, Identifiable {
    public struct Kind: RawRepresentable, Hashable, Sendable, Codable {
        public let rawValue: String

        public init(rawValue: String) {
            self.rawValue = rawValue
        }

        /// Typed in by hand in LUMO.
        public static let manual = Kind(rawValue: "manual")
        /// Imported from a file; details hold its SHA-256.
        public static let file = Kind(rawValue: "file")
        /// Said in a Feishu chat; details hold the chat and message ids.
        public static let feishuMessage = Kind(rawValue: "feishu.message")
        /// Written in a Feishu document; details hold its revision and section.
        public static let feishuDoc = Kind(rawValue: "feishu.doc")
        /// Talked over in a Claude session; details hold its `sessionID` and `directory`.
        public static let claudeSession = Kind(rawValue: "claude.session")

        public static let known: [Kind] = [.manual, .file, .feishuMessage, .feishuDoc, .claudeSession]

        public var title: String {
            switch self {
            case .manual: "手工录入"
            case .file: "文件"
            case .feishuMessage: "飞书消息"
            case .feishuDoc: "飞书文档"
            case .claudeSession: "Claude 会话"
            default: rawValue
            }
        }

        public var symbol: String {
            switch self {
            case .manual: "pencil"
            case .file: "doc.text"
            case .feishuMessage: "bubble.left"
            case .feishuDoc: "doc.richtext"
            case .claudeSession: "terminal"
            default: "questionmark.square.dashed"
            }
        }
    }

    public let id: UUID
    public var kind: Kind
    public var capturedAt: Date
    /// 我 when the user entered it, 机器人 when the Feishu bot did.
    public var capturedBy: String
    public var reporter: RequirementPerson?
    /// A chat name, a document's title, a file's name.
    public var title: String?
    /// Where to go back to: a document or message link.
    public var link: String?
    /// Kind-specific facts, such as `chatID`, `messageIDs`, `revision`, `section`, `sha256`.
    public var details: [String: String]
    /// The copy of the original words, a file name in the requirement's `sources/`.
    public var snapshot: String?
    var extra: [String: JSONValue]

    public init(id: UUID = UUID(), kind: Kind, capturedAt: Date, capturedBy: String, reporter: RequirementPerson? = nil,
                title: String? = nil, link: String? = nil, details: [String: String] = [:], snapshot: String? = nil) {
        self.id = id
        self.kind = kind
        self.capturedAt = capturedAt
        self.capturedBy = capturedBy
        self.reporter = reporter
        self.title = title
        self.link = link
        self.details = details
        self.snapshot = snapshot
        self.extra = [:]
    }

    /// One line for lists: `飞书消息 · 客户端测试群`.
    public var summary: String {
        [kind.title, title].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " · ")
    }
}

/// Any JSON value, for keys a newer version wrote that this one only carries along.
public enum JSONValue: Sendable, Equatable, Codable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case object([String: JSONValue])
    case array([JSONValue])
    case null

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode([JSONValue].self) { self = .array(value) }
        else { self = .object(try container.decode([String: JSONValue].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }
}
