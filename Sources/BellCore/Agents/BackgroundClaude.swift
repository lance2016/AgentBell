import Foundation

/// What AgentBell's own `claude -p` runs share: code review, weekly report, task summary.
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
    static func arguments(tools: [String], model: ReviewModel) -> [String] {
        ["-p", "--output-format", "json", "--permission-mode", "dontAsk"] + isolationArguments
            + ["--tools", tools.joined(separator: ","), "--disallowedTools", "mcp__*"] + model.arguments
    }

    /// Writes `input` to `inputFile`, runs Claude in `directory` with it on stdin and
    /// removes the file again. Throws `ReviewFailure` with `timeoutMessage` on a timeout.
    public static func run(
        claude: URL, input: Data, inputFile: URL, in directory: URL, tools: [String], model: ReviewModel,
        timeout: TimeInterval = 900, timeoutMessage: String
    ) async throws -> Answer {
        try input.write(to: inputFile)
        defer { try? FileManager.default.removeItem(at: inputFile) }
        let output: ProcessOutput
        do {
            output = try await ProcessRunner.run(
                claude, arguments: arguments(tools: tools, model: model),
                environment: ClaudeCLI.environment(for: claude), timeout: timeout,
                currentDirectory: directory, inputFile: inputFile
            )
        } catch ProcessRunnerError.timedOut {
            throw ReviewFailure(timeoutMessage)
        }
        guard output.exitCode == 0,
              let response = try? JSONDecoder().decode(Result.self, from: output.standardOutput),
              !response.is_error, let text = response.result?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else {
            throw ReviewFailure("Claude Code 未返回有效结果。请检查登录、模型配置及 CLI 版本。")
        }
        return Answer(text: text, sessionID: response.session_id)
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
        let session_id: String?
    }
}
