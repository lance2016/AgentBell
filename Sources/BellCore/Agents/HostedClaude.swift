import BellSupport
import Foundation

/// Claude Code run by AgentBell instead of a terminal, for work started from Feishu. One
/// process per round: stream-json in and out, and every permission prompt, question and
/// plan comes to AgentBell as a `can_use_tool` request (`--permission-prompt-tool stdio`)
/// for the user to answer. The user's own settings, hooks and MCP servers load as in a
/// terminal. See docs/feishu-dev-sessions.md.
public enum HostedClaude {
    /// Something Claude waits on the user for.
    public struct Request: Equatable, Sendable {
        public enum Kind: Equatable, Sendable {
            /// A tool that needs the user's yes.
            case permission
            /// `AskUserQuestion`.
            case questions([Question])
            /// `ExitPlanMode`: the plan to go ahead with.
            case plan(String)
        }

        public let id: String
        public let tool: String
        public let kind: Kind
        /// The tool's input, a JSON object, given back as it was when allowed.
        public let input: Data
        /// Rules Claude offers to remember the answer by, a JSON array; nil when none.
        public let suggestions: Data?
        /// Claude's own words for what the tool does, when it gave some.
        public let description: String?

        /// What the card shows of the input: the command, the file, or the input itself.
        public var detail: String {
            let object = (try? JSONSerialization.jsonObject(with: input)) as? [String: Any] ?? [:]
            if let command = object["command"] as? String { return command }
            if let path = object["file_path"] as? String ?? object["notebook_path"] as? String {
                let change = object["new_string"] as? String ?? object["content"] as? String ?? object["new_source"] as? String
                return change.map { "\(path)\n\n\($0)" } ?? path
            }
            if let url = object["url"] as? String { return url }
            if let pattern = object["pattern"] as? String { return pattern }
            return String(decoding: input, as: UTF8.self)
        }

        /// The path a file tool works on, for the card's heading.
        public var path: String? {
            let object = (try? JSONSerialization.jsonObject(with: input)) as? [String: Any] ?? [:]
            return object["file_path"] as? String ?? object["notebook_path"] as? String
        }
    }

    public struct Question: Equatable, Sendable {
        public let text: String
        public let header: String
        public let options: [String]
        public let multiSelect: Bool

        public init(text: String, header: String = "", options: [String], multiSelect: Bool = false) {
            self.text = text
            self.header = header
            self.options = options
            self.multiSelect = multiSelect
        }
    }

    /// The end of a round.
    public struct Result: Equatable, Sendable {
        public let text: String
        public let isError: Bool
        public let subtype: String?
        public let duration: TimeInterval
        public let cost: Double?
    }

    public enum Event: Equatable, Sendable {
        case started(sessionID: String)
        case text(String)
        case tool(String)
        case request(Request)
        case result(Result)
    }

    // MARK: Arguments

    /// The arguments of one round. The first round names the session, later ones resume it.
    public static func arguments(session: String, resume: Bool, model: String, planMode: Bool, name: String?) -> [String] {
        var arguments = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                         "--permission-prompt-tool", "stdio"]
        arguments += resume ? ["--resume", session] : ["--session-id", session]
        if !model.isEmpty { arguments += ["--model", model] }
        if planMode { arguments += ["--permission-mode", "plan"] }
        if !resume, let name, !name.isEmpty { arguments += ["--name", name] }
        return arguments
    }

    /// The login shell's environment, as a terminal would give Claude, with the proxy
    /// AgentBell resolved for its own runs and Claude's folder first on PATH.
    public static func environment(for claude: URL) async -> [String: String] {
        let proxy = await ClaudeProxy.resolve()
        var environment = await LoginShell.environment()
            .filter { !ClaudeProxy.names.contains($0.key) }
            .merging(proxy.variables) { $1 }
        environment["PATH"] = claude.deletingLastPathComponent().path + ":" + (environment["PATH"] ?? "/usr/bin:/bin")
        return environment
    }

    // MARK: Reading

    /// One line of Claude's output; nil for what AgentBell does not act on.
    public static func parse(_ line: Data) -> Event? {
        guard let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              let type = object["type"] as? String else { return nil }
        switch type {
        case "system":
            guard object["subtype"] as? String == "init", let id = object["session_id"] as? String else { return nil }
            return .started(sessionID: id)
        case "assistant":
            let content = (object["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
            for block in content {
                if block["type"] as? String == "tool_use", let name = block["name"] as? String { return .tool(name) }
            }
            let text = content.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined()
            return text.isEmpty ? nil : .text(text)
        case "control_request":
            return request(object).map(Event.request)
        case "result":
            return .result(Result(text: (object["result"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                                  isError: object["is_error"] as? Bool ?? false,
                                  subtype: object["subtype"] as? String,
                                  duration: (object["duration_ms"] as? Double ?? 0) / 1000,
                                  cost: object["total_cost_usd"] as? Double))
        default:
            return nil
        }
    }

    private static func request(_ object: [String: Any]) -> Request? {
        guard let id = object["request_id"] as? String, let body = object["request"] as? [String: Any],
              body["subtype"] as? String == "can_use_tool", let tool = body["tool_name"] as? String else { return nil }
        let input = body["input"] as? [String: Any] ?? [:]
        let suggestions = (body["permission_suggestions"] as? [Any]).flatMap { $0.isEmpty ? nil : $0 }
        let kind: Request.Kind
        switch tool {
        case "AskUserQuestion":
            let questions = (input["questions"] as? [[String: Any]] ?? []).compactMap { question -> Question? in
                guard let text = question["question"] as? String else { return nil }
                let options = (question["options"] as? [[String: Any]] ?? []).compactMap { $0["label"] as? String }
                return Question(text: text, header: question["header"] as? String ?? "", options: options,
                                multiSelect: question["multiSelect"] as? Bool ?? false)
            }
            kind = questions.isEmpty ? .permission : .questions(questions)
        case "ExitPlanMode":
            kind = .plan(input["plan"] as? String ?? "")
        default:
            kind = .permission
        }
        return Request(id: id, tool: tool, kind: kind,
                       input: (try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys])) ?? Data("{}".utf8),
                       suggestions: suggestions.flatMap { try? JSONSerialization.data(withJSONObject: $0) },
                       description: (body["description"] as? String).flatMap { $0.isEmpty ? nil : $0 })
    }

    // MARK: Writing

    /// What the user says, as a line for stdin.
    public static func userMessage(_ text: String) -> Data {
        line(["type": "user", "message": ["role": "user", "content": text]])
    }

    /// Go ahead. `answers`, by question text, answer `AskUserQuestion`; `remember` keeps
    /// Claude's suggested rules, as 不再询问 does in a terminal.
    public static func allow(_ request: Request, answers: [String: String]? = nil, remember: Bool = false) -> Data {
        var input = (try? JSONSerialization.jsonObject(with: request.input)) as? [String: Any] ?? [:]
        if let answers { input["answers"] = answers }
        var response: [String: Any] = ["behavior": "allow", "updatedInput": input]
        if remember, let suggestions = request.suggestions,
           let rules = try? JSONSerialization.jsonObject(with: suggestions) {
            response["updatedPermissions"] = rules
        }
        return answer(request, response)
    }

    /// No, with what Claude is told instead.
    public static func deny(_ request: Request, message: String) -> Data {
        answer(request, ["behavior": "deny", "message": message])
    }

    private static func answer(_ request: Request, _ response: [String: Any]) -> Data {
        line(["type": "control_response",
              "response": ["subtype": "success", "request_id": request.id, "response": response] as [String: Any]])
    }

    private static func line(_ object: [String: Any]) -> Data {
        var data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
        data.append(0x0A)
        return data
    }
}

// MARK: - A round

extension HostedClaude {
    /// One round: the process, what it prints as events, and the user's answers on its
    /// stdin. Stdin closes once the round's result is in, so the process ends by itself.
    @MainActor
    public final class Round {
        public let session: String
        private let process = Process()
        private let input = Pipe()
        private let output = Pipe()
        private let errors = Pipe()
        private var outputEnded = false
        private var errorsEnded = false
        private var inputClosed = false
        /// Stopped before it ever ran: `start` then refuses.
        private var cancelled = false
        private var exitCode: Int32?
        private var stderrTail = Data()
        private var finished = false
        private var onEvent: (Event) -> Void = { _ in }
        private var onExit: (_ code: Int32, _ stderr: String) -> Void = { _, _ in }
        private static let log = AppLog("claude")

        public init(session: String) {
            self.session = session
        }

        public var isRunning: Bool { process.isRunning }

        /// Whether an answer can still reach Claude.
        public var canAnswer: Bool { process.isRunning && !inputClosed }

        /// Starts Claude in `directory` and sends `message`. Events and the exit come on the
        /// main actor, in order; the exit always comes last.
        public func start(claude: URL, arguments: [String], environment: [String: String], in directory: URL,
                          message: String, onEvent: @escaping (Event) -> Void,
                          onExit: @escaping (_ code: Int32, _ stderr: String) -> Void) throws {
            guard !cancelled else { throw CancellationError() }
            self.onEvent = onEvent
            self.onExit = onExit
            process.executableURL = claude
            process.arguments = arguments
            process.environment = environment
            process.currentDirectoryURL = directory
            process.standardInput = input
            process.standardOutput = output
            process.standardError = errors
            let lines = LineSplitter()
            output.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let chunk = handle.availableData
                if chunk.isEmpty {
                    handle.readabilityHandler = nil
                    for line in lines.finish() { Self.deliver(line, to: self) }
                    DispatchQueue.main.async { MainActor.assumeIsolated { self?.outputDidEnd() } }
                    return
                }
                for line in lines.append(chunk) { Self.deliver(line, to: self) }
            }
            errors.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let chunk = handle.availableData
                if chunk.isEmpty {
                    handle.readabilityHandler = nil
                    DispatchQueue.main.async { MainActor.assumeIsolated { self?.errorsDidEnd() } }
                    return
                }
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.noteError(chunk) } }
            }
            process.terminationHandler = { [weak self] process in
                let code = process.terminationStatus
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.processDidExit(code) } }
            }
            // A write after Claude has gone must fail, not raise SIGPIPE and end AgentBell.
            _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            try process.run()
            Self.log.info("hosted round started for session \(AppLog.short(session)), pid \(process.processIdentifier)")
            send(HostedClaude.userMessage(message))
        }

        private nonisolated static func deliver(_ line: Data, to round: Round?) {
            guard let event = HostedClaude.parse(line) else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { round?.handle(event) } }
        }

        private func handle(_ event: Event) {
            guard !finished else { return }
            if case .result = event { closeInput() }
            onEvent(event)
        }

        private func closeInput() {
            guard !inputClosed else { return }
            inputClosed = true
            try? input.fileHandleForWriting.close()
        }

        /// An answer or a message for the process; dropped once it has gone.
        public func send(_ line: Data) {
            guard canAnswer else { return }
            do {
                try input.fileHandleForWriting.write(contentsOf: line)
            } catch {
                Self.log.warning("hosted session \(AppLog.short(session)): stdin closed")
            }
        }

        /// Interrupts the round as Esc would; ends it if it does not stop within 5 seconds.
        public func stop() {
            guard process.isRunning else {
                cancelled = true
                return
            }
            process.interrupt()
            closeInput()
            let process = process
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { if process.isRunning { process.terminate() } }
        }

        private func noteError(_ chunk: Data) {
            stderrTail.append(chunk)
            if stderrTail.count > 4096 { stderrTail = stderrTail.suffix(4096) }
        }

        private func outputDidEnd() {
            outputEnded = true
            finishIfDone()
        }

        private func errorsDidEnd() {
            errorsEnded = true
            finishIfDone()
        }

        /// A child Claude started, such as an MCP server, may hold the pipes open after it
        /// has gone: the round ends anyway, shortly after the exit.
        private func processDidExit(_ code: Int32) {
            exitCode = code
            finishIfDone()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, !self.finished else { return }
                    Self.log.warning("hosted session \(AppLog.short(self.session)): output still open after exit")
                    self.outputEnded = true
                    self.errorsEnded = true
                    self.finishIfDone()
                }
            }
        }

        private func finishIfDone() {
            guard outputEnded, errorsEnded, let exitCode, !finished else { return }
            finished = true
            let stderr = String(decoding: stderrTail, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            Self.log.info("hosted round of session \(AppLog.short(session)) ended with \(exitCode)")
            onExit(exitCode, stderr)
        }
    }
}

/// Cuts a stream into lines. Only ever used from one file handle's handler, which runs
/// one call at a time.
final class LineSplitter: @unchecked Sendable {
    private var buffer = Data()

    /// The lines completed by `chunk`, without their newlines; empty lines are dropped.
    func append(_ chunk: Data) -> [Data] {
        buffer.append(chunk)
        var lines: [Data] = []
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = Data(buffer[buffer.startIndex..<newline])
            buffer = Data(buffer[(newline + 1)...])
            if !line.isEmpty { lines.append(line) }
        }
        return lines
    }

    /// What is left once the stream has ended.
    func finish() -> [Data] {
        defer { buffer = Data() }
        return buffer.isEmpty ? [] : [buffer]
    }
}
