import Foundation

/// One line on the socket: what the hook program keeps of a Claude Code hook event.
/// Short lines only. Commands, code, tool output and full paths are never forwarded.
public struct HookEvent: Codable, Sendable, Equatable {
    public var event: String
    public var session: String
    /// When the hook ran, in milliseconds since 1970. Hooks run in the background and
    /// can arrive out of order, so events are placed by this, not by arrival.
    public var at: Double
    public var tool: String?
    /// The file a tool works on, or its step as Claude described it.
    public var detail: String?
    /// The first line of what the user asked (UserPromptSubmit).
    public var prompt: String?
    /// Claude Code woke the session because background work ended; not the user asking.
    public var woke: Bool?
    /// The first line of Claude's reply (Stop).
    public var reply: String?
    /// The turn ended with work still running in the background (Stop); watches such as
    /// monitors do not count (`isWatch`).
    public var background: Bool?
    /// What that work is, for the log (`backgroundShape`): field names and kind values,
    /// never a description, command or output.
    public var backgroundTasks: [String]?
    public var error: String?
    public var notification: String?
    /// Sent by a subagent of the session.
    public var subagent: Bool?

    public init(
        event: String, session: String, at: Double, tool: String? = nil, detail: String? = nil,
        prompt: String? = nil, woke: Bool? = nil, reply: String? = nil, background: Bool? = nil,
        error: String? = nil, notification: String? = nil, subagent: Bool? = nil,
        backgroundTasks: [String]? = nil
    ) {
        self.event = event
        self.session = session
        self.at = at
        self.tool = tool
        self.detail = detail
        self.prompt = prompt
        self.woke = woke
        self.reply = reply
        self.background = background
        self.backgroundTasks = backgroundTasks
        self.error = error
        self.notification = notification
        self.subagent = subagent
    }

    public var date: Date { Date(timeIntervalSince1970: at / 1000) }

    static let maxLine = 8192
    static let maxNameChars = 64
    static let fileTools: Set = ["Edit", "Write", "Read", "MultiEdit", "NotebookEdit"]
    static let describedTools: Set = ["Bash", "Agent", "Task"]
    /// What Claude Code puts in front of a prompt it submits itself: background work that
    /// ended, or a subagent handing its report back.
    static let wakeUpPrefixes = ["<task-notification>", "<agent-message "]

    /// Builds the line from the JSON Claude Code passes a hook on stdin. Nil for an
    /// event AgentBell does not follow or input it cannot read.
    public static func from(hookInput data: Data, now: Date) -> HookEvent? {
        guard let input = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let name = input["hook_event_name"] as? String,
              HookSettings.events.contains(name),
              let session = input["session_id"] as? String,
              isSafeID(session)
        else { return nil }

        var event = HookEvent(event: name, session: session, at: (now.timeIntervalSince1970 * 1000).rounded())
        let tool = input["tool_name"] as? String
        event.tool = tool.map { cut($0, maxNameChars) }
        if name == "PreToolUse" || name == "PermissionRequest", let tool,
           let toolInput = input["tool_input"] as? [String: Any] {
            event.detail = detail(tool: tool, input: toolInput)
        }
        if name == "UserPromptSubmit", let prompt = input["prompt"] as? String {
            let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            let woke = wakeUpPrefixes.contains { trimmed.hasPrefix($0) }
            event.woke = woke ? true : nil
            event.prompt = woke ? nil : ConversationText.firstLine(prompt, limit: ConversationText.maxTitleChars)
        }
        if name == "Stop" {
            event.reply = (input["last_assistant_message"] as? String)
                .flatMap(ConversationText.replyLine)
            if let tasks = input["background_tasks"] as? [Any], !tasks.isEmpty {
                event.background = tasks.contains(where: { !isWatch($0) }) ? true : nil
                event.backgroundTasks = tasks.prefix(maxBackgroundTasks).map(backgroundShape)
            }
        }
        if let error = input["error"] as? String {
            event.error = cut(error, maxNameChars)
        } else if let error = input["error"] as? [String: Any], let kind = error["type"] as? String {
            event.error = cut(kind, maxNameChars)
        }
        event.notification = (input["notification_type"] as? String).map { cut($0, maxNameChars) }
        event.subagent = input["agent_id"] != nil ? true : nil
        return event
    }

    /// One encoded line, or nil when it would be too long to be one of ours.
    public func line() -> Data? {
        guard var data = try? JSONEncoder().encode(self), data.count < Self.maxLine else { return nil }
        data.append(0x0A)
        return data
    }

    /// Reads a line from the socket. Anything malformed or oversized is dropped.
    public static func decode(line: Data) -> HookEvent? {
        guard line.count < maxLine,
              let event = try? JSONDecoder().decode(HookEvent.self, from: line),
              HookSettings.events.contains(event.event),
              isSafeID(event.session),
              event.at > 0
        else { return nil }
        return event
    }

    static let maxBackgroundTasks = 5
    /// The fields that say what kind of work a background task is.
    static let backgroundKindKeys = ["type", "kind", "task_type", "status", "source"]

    /// Kinds of background task that only wait to be told something, such as an artifact
    /// subscription. They never end on their own, so a turn left with only these is done.
    static let watchKinds: Set<String> = ["monitor"]

    /// Anything without a kind it can be told by counts as work still running.
    static func isWatch(_ task: Any) -> Bool {
        ((task as? [String: Any])?["type"] as? String).map(watchKinds.contains) ?? false
    }

    /// A background task as the log keeps it: the kind fields whose values look like
    /// identifiers (anything else shows as …), then all its field names.
    static func backgroundShape(_ task: Any) -> String {
        guard let fields = task as? [String: Any] else { return "(not an object)" }
        let kinds = backgroundKindKeys.compactMap { key -> String? in
            guard let value = fields[key] as? String else { return nil }
            let plain = !value.isEmpty && value.count <= 40
                && value.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) && $0.isASCII || "_-.:".unicodeScalars.contains($0) }
            return "\(key)=\(plain ? value : "…")"
        }
        return cut((kinds + ["keys: " + fields.keys.sorted().joined(separator: ",")]).joined(separator: " "), 200)
    }

    /// The file name a tool works on, or its step in Claude's words. Never the command.
    static func detail(tool: String, input: [String: Any]) -> String? {
        if fileTools.contains(tool) {
            guard let path = (input["file_path"] ?? input["notebook_path"]) as? String else { return nil }
            let name = (path as NSString).lastPathComponent
            return name.isEmpty ? nil : cut(name, maxNameChars)
        }
        if describedTools.contains(tool), let description = input["description"] as? String {
            return ConversationText.firstLine(description, limit: maxNameChars)
        }
        return nil
    }

    public static func isSafeID(_ id: String) -> Bool {
        (1...64).contains(id.count) && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }

    static func cut(_ text: String, _ limit: Int) -> String {
        text.count > limit ? String(text.prefix(limit)) : text
    }
}
