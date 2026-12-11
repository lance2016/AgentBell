import BellSupport
import Foundation

/// What LUMO's own `claude -p` runs share: code review, weekly report, task summary.
/// Each brings its prompt and material, the tools it allows and the folder it runs in;
/// this hands the input over as a file on stdin, keeps the folder's own settings, hooks
/// and MCP servers out, and returns the answer with the session, to resume in a terminal.
public enum BackgroundClaude {
    public struct Answer: Sendable {
        public let text: String
        /// Nil when the CLI did not report one.
        public let sessionID: String?
    }

    /// The folder Claude runs in may hold code that is not the user's: its `.claude/`
    /// settings, hooks and `.mcp.json` must not load. Used for the run and again when it
    /// is resumed in a terminal.
    public static let isolationArguments = [
        "--setting-sources", "user", "--strict-mcp-config", "--mcp-config", #"{"mcpServers":{}}"#,
    ]

    /// dontAsk refuses anything not allowed up front. An empty `tools` allows none.
    static func arguments(tools: [String], model: ClaudeModel) -> [String] {
        arguments(tools: tools, modelArguments: model.arguments)
    }

    /// `allowed` are the tools that would otherwise ask first, such as Bash: with nobody to
    /// ask, they run only when named here.
    static func arguments(tools: [String], allowed: [String] = [], modelArguments: [String]) -> [String] {
        var arguments = ["-p", "--output-format", "json", "--permission-mode", "dontAsk"] + isolationArguments
        arguments += ["--tools", tools.joined(separator: ","), "--disallowedTools", "mcp__*"]
        if !allowed.isEmpty { arguments += ["--allowedTools", allowed.joined(separator: ",")] }
        return arguments + modelArguments
    }

    private static let log = AppLog("claude")

    /// Writes `input` to `inputFile`, runs Claude in `directory` with it on stdin and
    /// removes the file again. Throws `UserFacingError` with `timeoutMessage` on a timeout.
    /// - Parameter purpose: what the run is for, in the log ("review", "summary").
    public static func run(
        purpose: String, claude: URL, input: Data, inputFile: URL, in directory: URL, tools: [String],
        model: ClaudeModel, timeout: TimeInterval = 900, timeoutMessage: String
    ) async throws -> Answer {
        try await run(purpose: purpose, claude: claude, input: input, inputFile: inputFile, in: directory, tools: tools,
                      modelArguments: model.arguments, modelName: model == .recommended ? "default" : model.rawValue,
                      timeout: timeout, timeoutMessage: timeoutMessage)
    }

    /// The same with a model id of the caller's own, such as one that may not be changed.
    public static func run(
        purpose: String, claude: URL, input: Data, inputFile: URL, in directory: URL, tools: [String],
        allowed: [String] = [], modelArguments: [String], modelName: String, timeout: TimeInterval = 900, timeoutMessage: String
    ) async throws -> Answer {
        let proxy = await ClaudeProxy.resolve()
        log.info("\(purpose) started: model=\(modelName) proxy=\(proxy.source?.rawValue ?? "none") input=\(input.count / 1024) KB")
        let started = Date()
        let elapsed = { "\(Int(Date().timeIntervalSince(started))) s" }
        do {
            let answer = try await runOnce(claude: claude, input: input, inputFile: inputFile, in: directory,
                                           tools: tools, allowed: allowed, modelArguments: modelArguments, proxy: proxy,
                                           timeout: timeout,
                                           timeoutMessage: timeoutMessage)
            log.info("\(purpose) finished after \(elapsed()): \(answer.text.count) characters")
            return answer
        } catch {
            log.error("\(purpose) failed after \(elapsed()): \(error.localizedDescription)")
            throw error
        }
    }

    private static func runOnce(
        claude: URL, input: Data, inputFile: URL, in directory: URL, tools: [String], allowed: [String],
        modelArguments: [String], proxy: ClaudeProxy.Resolved, timeout: TimeInterval, timeoutMessage: String
    ) async throws -> Answer {
        try input.write(to: inputFile)
        defer { try? FileManager.default.removeItem(at: inputFile) }
        let output: ProcessOutput
        do {
            output = try await ProcessRunner.run(
                claude, arguments: arguments(tools: tools, allowed: allowed, modelArguments: modelArguments),
                environment: ClaudeProxy.environment(for: claude, proxy: proxy), timeout: timeout,
                currentDirectory: directory, inputFile: inputFile
            )
        } catch ProcessRunnerError.timedOut {
            throw UserFacingError(timeoutMessage)
        }
        if output.exitCode != 0 {
            let stderr = output.standardError.split(whereSeparator: \.isNewline).suffix(5).joined(separator: " | ")
            log.error("claude exited with \(output.exitCode); stderr: \(stderr.isEmpty ? "(empty)" : stderr)")
        }
        return try answer(from: output)
    }

    /// The answer, or a failure that says what Claude Code reported. A failed run still
    /// prints its JSON, with a non-zero exit, so the JSON is read first.
    static func answer(from output: ProcessOutput) throws -> Answer {
        guard let response = try? JSONDecoder().decode(Result.self, from: output.standardOutput) else {
            let reason = output.standardError.split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }.last { !$0.isEmpty }
            if let reason { throw failure(reporting: reason) }
            if output.exitCode != 0 { throw UserFacingError("Claude Code 异常退出（退出码 \(output.exitCode)），没有输出原因。") }
            throw UserFacingError("读不懂 Claude Code 的输出。请检查 CLI 版本。")
        }
        let text = response.result?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if response.is_error {
            if !text.isEmpty { throw failure(reporting: text) }
            if response.subtype == "error_max_turns" { throw UserFacingError("Claude Code 达到最大轮数，还没写完。") }
            throw UserFacingError("Claude Code 出错（\(response.subtype ?? "原因不明")）。")
        }
        guard !text.isEmpty else { throw UserFacingError("Claude Code 跑完了，但没有写出结果。可以重试一次。") }
        return Answer(text: text, sessionID: response.session_id)
    }

    /// What Claude Code reported, in Chinese when the request was refused by region.
    static func failure(reporting reason: some StringProtocol) -> UserFacingError {
        ClaudeProxy.isRegionBlocked(reason)
            ? UserFacingError(ClaudeProxy.blockedMessage)
            : UserFacingError("Claude Code 出错：\(reason.prefix(300))")
    }

    /// Runs that stay out of the session list: their folders are LUMO's own and they are
    /// never resumed. Reviews, weekly reports and summaries are left in, to be resumed.
    public static var unlistedRoots: [URL] { [ProjectQuestion.checkoutsRoot, RequirementIntake.workRoot, CustomTool.workRoot] }

    /// Whether a session in `cwd` is one of those runs. Asked on every poll, so only the
    /// paths are compared: the support folder holds no links.
    public static func isUnlisted(cwd: String, roots: [URL] = unlistedRoots) -> Bool {
        let path = URL(fileURLWithPath: cwd).standardizedFileURL.path
        return roots.contains { path.hasPrefix($0.standardizedFileURL.path + "/") }
    }

    /// A folder of its own under `root`, only the user can enter.
    public static func makeWorkspace(in root: URL) throws -> URL {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let workspace = root.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        return workspace
    }

    /// Removes a folder `makeWorkspace` made under `root`; nothing else is touched.
    public static func discardWorkspace(_ workspace: URL, root: URL) {
        guard workspace.deletingLastPathComponent().resolvingSymlinksInPath() == root.resolvingSymlinksInPath()
        else { return }
        try? FileManager.default.removeItem(at: workspace)
    }

    private struct Result: Decodable {
        let result: String?
        let is_error: Bool
        let subtype: String?
        let session_id: String?
    }
}
